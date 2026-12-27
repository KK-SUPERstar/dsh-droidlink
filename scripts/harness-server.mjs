/**
 * 把 `createMiniServer()` 真的拉起来（不带 DSH 宿主），验证 `/api/v1` 这条线在
 * **真实 server 实例**里是通的：路由前置拦截、Bearer 鉴权、事件账本挂进
 * `broadcast`、SSE 补发。
 *
 * 它不是 DSH 的替身：`store` 是桩，`onInstruction` 是桩。它要回答的问题只有一个——
 * "我们往 server.js 里插的那几处，语法对、顺序对、能跑通吗"。
 *
 * 跑法：`node scripts/harness-server.mjs`（起在 3198，跑完自己退）
 */
import { createMiniServer } from '../lib/server.js'

const PORT = Number(process.env.HARNESS_PORT || 3198)
const TOKEN = 'harness-token'

/** 桩 store：只实现 server 在启动期真会碰到的那几个入口。 */
function makeStore() {
  const snap = { boundSessionId: 'session-harness' }
  const store = {
    snapshot: () => snap,
    subscribe: () => () => {},
    on: () => {},
    off: () => {},
    emit: () => {},
    get: () => undefined,
    set: () => {},
    list: () => [],
    ingest: () => {},
    reset: () => {}
  }
  return new Proxy(store, {
    get(target, key) {
      if (key in target) return target[key]
      // 没见过的入口一律给个空函数：桩的意义是"别因为缺方法就起不来"。
      return () => undefined
    }
  })
}

const log = {
  info: (...a) => console.log('[info]', ...a),
  warn: (...a) => console.log('[warn]', ...a),
  error: (...a) => console.log('[error]', ...a),
  debug: () => {}
}

let server = null
try {
  server = await createMiniServer({
    store: makeStore(),
    config: { port: PORT, bindAddress: '127.0.0.1' },
    token: TOKEN,
    bindAddresses: ['127.0.0.1'],
    onInstruction: async (text) => {
      console.log('[harness] onInstruction:', text)
      return { ok: true, messageId: 'harness-1' }
    },
    titleOf: () => 'harness',
    log
  })
} catch (err) {
  console.error('createMiniServer 起不来：', err?.message)
  console.error(err?.stack?.split('\n').slice(0, 6).join('\n'))
  process.exit(2)
}

const actualPort = server?.port || server?.address?.()?.port || PORT
const base = `http://127.0.0.1:${actualPort}`
console.log('listening:', base)

function assert(cond, msg) {
  if (!cond) {
    console.error('FAIL ' + msg)
    process.exitCode = 1
  } else {
    console.log('ok   ' + msg)
  }
}

const hello = await fetch(`${base}/api/v1/hello`)
const helloBody = await hello.json()
assert(hello.status === 200 && helloBody.ok === true, `/api/v1/hello → ${hello.status}`)
assert(helloBody.data?.server?.api === '1', 'hello 带 api:1')

const noAuth = await fetch(`${base}/api/v1/state`)
assert(noAuth.status === 401, `/api/v1/state 无凭据 → ${noAuth.status}`)

const auth = await fetch(`${base}/api/v1/state`, { headers: { authorization: `Bearer ${TOKEN}` } })
const authBody = await auth.json()
assert(auth.status === 200 && authBody.data?.boundSessionId === 'session-harness', 'Bearer 令牌能进 state')

const msg = await fetch(`${base}/api/v1/messages`, {
  method: 'POST',
  headers: { authorization: `Bearer ${TOKEN}`, 'content-type': 'application/json', 'idempotency-key': 'h-1' },
  body: JSON.stringify({ text: 'harness ping' })
})
const msgBody = await msg.json()
assert(msg.status === 200 && msgBody.ok === true, `/api/v1/messages → ${msg.status}`)

// SSE：连上去看有没有 connected 注释行（说明账本这条挂在真 server 上）
const ctrl = new AbortController()
const timer = setTimeout(() => ctrl.abort(), 1200)
let sseText = ''
try {
  const r = await fetch(`${base}/api/v1/events?since=0`, {
    headers: { authorization: `Bearer ${TOKEN}` },
    signal: ctrl.signal
  })
  const reader = r.body.getReader()
  const dec = new TextDecoder()
  while (true) {
    const { value, done } = await reader.read()
    if (done) break
    sseText += dec.decode(value, { stream: true })
    if (sseText.includes(': connected')) break
  }
} catch {
  /* abort 是预期的 */
}
clearTimeout(timer)
assert(sseText.includes(': connected'), 'SSE 挂上了（收到 : connected）')

// 老接口没被碰坏：/mini 至少得回一个非 500
const legacy = await fetch(`${base}/mini/api/version`, { headers: { cookie: `dsh_mini_token=${TOKEN}` } })
assert(legacy.status < 500, `/mini/api/version 老路仍可用 → ${legacy.status}`)

console.log('--- harness done ---')
try { server?.close?.() } catch { /* 关不掉就随进程退 */ }
process.exit(process.exitCode || 0)
