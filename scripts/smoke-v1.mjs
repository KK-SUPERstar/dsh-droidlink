/**
 * `/api/v1` 的**网络层**冒烟：真的起一个 http server，真的走 TCP，真的读 SSE 帧。
 *
 * 单测盯的是函数行为，这里盯的是"线上会发生的事"：头对不对、`id:` 在不在、
 * 断线带 `Last-Event-ID` 重连能不能补上、同一个 `Idempotency-Key` 会不会让
 * agent 跑两遍。跑法：`node scripts/smoke-v1.mjs`
 */
import { createServer } from 'node:http'
import { createV1 } from '../lib/api/v1/index.js'

const TOKEN = 'smoke-token'
const PORT = Number(process.env.SMOKE_PORT || 3199)
let injected = 0

const v1 = createV1({
  store: { snapshot: () => ({ boundSessionId: 'session-smoke' }) },
  token: TOKEN,
  devices: { verify: (c) => (c === 'device-token' ? { id: 'dev-smoke' } : null) },
  onInstruction: async (text) => {
    injected += 1
    // 模拟一轮：先进账本，再回执（顺序和真实链路一致）
    v1.publish('message.user', { text })
    v1.publish('assistant.delta', { text: 'ok' })
    return { ok: true, messageId: `smoke-${injected}` }
  },
  authorize: (req) => {
    const h = String(req.headers.authorization || '')
    if (!h.startsWith('Bearer ')) return null
    const cred = h.slice(7)
    if (cred === 'device-token') return { kind: 'device', id: 'dev-smoke' }
    if (cred === TOKEN) return { kind: 'token', id: 'token' }
    return null
  },
  log: { info() {}, error: console.error }
})

const server = createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host}`)
  await v1.handle(req, res, url, url.pathname)
})

function assert(cond, msg) {
  if (!cond) {
    console.error('FAIL ' + msg)
    process.exitCode = 1
  } else {
    console.log('ok   ' + msg)
  }
}

function fetchJson(path, opts) {
  return fetch(`http://127.0.0.1:${PORT}${path}`, opts).then(async (r) => ({ status: r.status, body: await r.json() }))
}

/** 连一条 SSE，读够 n 个 `data:` 帧或超时就断开。 */
function readSse(path, headers = {}, want = 2, timeoutMs = 1500) {
  return new Promise((resolve) => {
    const frames = []
    const ctrl = new AbortController()
    const timer = setTimeout(() => {
      ctrl.abort()
      resolve(frames)
    }, timeoutMs)
    fetch(`http://127.0.0.1:${PORT}${path}`, { headers, signal: ctrl.signal })
      .then(async (r) => {
        if (r.status !== 200) {
          clearTimeout(timer)
          ctrl.abort()
          return resolve({ status: r.status, frames })
        }
        const reader = r.body.getReader()
        const dec = new TextDecoder()
        let buf = ''
        while (true) {
          const { value, done } = await reader.read()
          if (done) break
          buf += dec.decode(value, { stream: true })
          let idx
          while ((idx = buf.indexOf('\n\n')) >= 0) {
            const block = buf.slice(0, idx)
            buf = buf.slice(idx + 2)
            if (block.includes('data:')) frames.push(block)
            if (frames.length >= want) {
              clearTimeout(timer)
              ctrl.abort()
              return resolve({ status: r.status, frames })
            }
          }
        }
        clearTimeout(timer)
        resolve({ status: r.status, frames })
      })
      .catch(() => {
        clearTimeout(timer)
        resolve({ status: 0, frames })
      })
  })
}

server.listen(PORT, '127.0.0.1', async () => {
  console.log(`--- /api/v1 smoke on 127.0.0.1:${PORT} ---`)

  const hello = await fetchJson('/api/v1/hello')
  assert(hello.status === 200 && hello.body.ok === true, 'hello 200 且 ok:true')
  assert(hello.body.data.limits.eventBuffer > 0, `eventBuffer=${hello.body.data?.limits?.eventBuffer}`)
  assert(Array.isArray(hello.body.data.auth.schemes) && hello.body.data.auth.schemes[0] === 'bearer', '只声明 bearer')

  const noAuth = await fetchJson('/api/v1/state')
  assert(noAuth.status === 401 && noAuth.body.error.code === 'UNAUTHORIZED', '无凭据 401 + UNAUTHORIZED')

  const badAuth = await fetchJson('/api/v1/state', { headers: { authorization: 'Bearer nope' } })
  assert(badAuth.status === 401, '错令牌 401')

  const state = await fetchJson('/api/v1/state', { headers: { authorization: 'Bearer device-token' } })
  assert(state.status === 200 && state.body.data.boundSessionId === 'session-smoke', '设备凭据能读到绑定会话')
  assert(state.body.data.who.id === 'dev-smoke', 'who 是设备身份')

  const m1 = await fetchJson('/api/v1/messages', {
    method: 'POST',
    headers: { authorization: 'Bearer device-token', 'content-type': 'application/json', 'idempotency-key': 'k-1' },
    body: JSON.stringify({ text: '你好' })
  })
  assert(m1.status === 200 && m1.body.data.messageId === 'smoke-1', '第一条消息注入成功')

  const m2 = await fetchJson('/api/v1/messages', {
    method: 'POST',
    headers: { authorization: 'Bearer device-token', 'content-type': 'application/json', 'idempotency-key': 'k-1' },
    body: JSON.stringify({ text: '你好' })
  })
  assert(m2.status === 200 && m2.body.meta?.idempotentReplay === true, '同一个 key 重放被识别')
  assert(injected === 1, `onInstruction 只跑了一次（实际 ${injected}）`)

  const sseAll = await readSse('/api/v1/events', { authorization: 'Bearer device-token' }, 0, 800)
  const headText = sseAll.frames.length ? '' : 'no-data'
  assert(headText === 'no-data', '新连接不补发历史（没有 data 帧）')

  const sseSince = await readSse('/api/v1/events?since=1', { authorization: 'Bearer device-token' }, 1, 1500)
  assert(sseSince.frames.length >= 1, `since=1 能补到后续帧（收到 ${sseSince.frames.length} 条）`)
  assert(/id:\s*\d+/.test(sseSince.frames[0] || ''), '补发的帧带 id:（可续传）')

  const sseLastId = await readSse('/api/v1/events', {
    authorization: 'Bearer device-token',
    'last-event-id': '1'
  }, 1, 1500)
  assert(sseLastId.frames.length >= 1, 'Last-Event-ID 头同样能补发')

  const sseNoAuth = await readSse('/api/v1/events', {}, 1, 800)
  assert(sseNoAuth.status === 401, 'events 没有凭据直接 401')

  console.log(`--- done, injected=${injected}, head=${v1.stats().seq} ---`)
  server.close()
})
