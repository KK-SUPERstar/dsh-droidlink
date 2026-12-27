/**
 * 对着**真机身**跑一遍 `/api/v1`：不是桩，不是假 server——就是这台电脑上正在跑的那个插件。
 *
 * 它自己走一遍「本机取配对码 → 换设备凭据」，然后用那枚凭据把 v1 的每一条入口都敲一次。
 * 这样验的是「真 DSH + 真名册 + 真 store」，而不是测试里那几个替身。
 */

const BASE = process.env.DSH_BASE || 'http://127.0.0.1:3090'

async function json(path, { method = 'GET', credential, body } = {}) {
  const headers = { Accept: 'application/json' }
  if (credential) {
    headers.Authorization = `Bearer ${credential}`
    headers['x-mini-device'] = credential
  }
  if (body !== undefined) headers['Content-Type'] = 'application/json'
  const res = await fetch(BASE + path, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body)
  })
  const text = await res.text()
  let data = null
  try {
    data = JSON.parse(text)
  } catch {
    data = text
  }
  return { status: res.status, data }
}

const results = []
function check(name, ok, detail) {
  results.push({ name, ok, detail })
}

const cli = await json('/mini/api/pair-cli')
const grant = typeof cli.data?.picked?.url === 'string'
  ? new URL(cli.data.picked.url.replace(/#.*$/, '')).searchParams.get('grant')
  : null
if (!grant) {
  console.error('取不到配对码：', cli.status, cli.data)
  process.exit(1)
}

const paired = await json('/mini/api/native-pair', {
  method: 'POST',
  body: { grant, name: 'smoke-live' }
})
const credential = paired.data?.deviceId ? `${paired.data.deviceId}.${paired.data.deviceSecret}` : null
check('配对换凭据', Boolean(credential), `HTTP ${paired.status}`)
if (!credential) {
  console.error(paired.data)
  process.exit(1)
}

const hello = await json('/api/v1/hello')
check('hello 免鉴权', hello.status === 200 && hello.data?.ok === true, `api=${hello.data?.data?.server?.api}`)

const noAuth = await json('/api/v1/snapshot')
check('无凭据 401', noAuth.status === 401 && noAuth.data?.error?.code === 'UNAUTHORIZED', noAuth.data?.error?.code)

const snapshot = await json('/api/v1/snapshot', { credential })
check(
  'snapshot 转发老实现',
  snapshot.status === 200 && Array.isArray(snapshot.data?.data?.sessions),
  `会话 ${snapshot.data?.data?.sessions?.length ?? '?'} 条`
)

const models = await json('/api/v1/models', { credential })
const groups = models.data?.data?.groups
check(
  'models 转发（真目录）',
  models.status === 200 && Array.isArray(groups),
  groups ? `${groups.length} 组 / ${groups.reduce((n, g) => n + (g.models?.length ?? 0), 0)} 个模型` : models.data?.error?.code
)

const version = await json('/api/v1/version', { credential })
check(
  'version 转发',
  version.status === 200 && typeof version.data?.data?.build === 'string',
  `build=${version.data?.data?.build} dsh=${version.data?.data?.dshVersion}`
)

const pending = await json('/api/v1/pending', { credential })
check(
  'pending 转发',
  pending.status === 200 && Array.isArray(pending.data?.data?.questions),
  `questions=${pending.data?.data?.questions?.length ?? '?'}`
)

const stop = await json('/api/v1/stop', { method: 'POST', credential, body: {} })
check(
  'stop 不再是“没实现”',
  stop.data?.error?.code !== 'NOT_FOUND' && stop.data?.error?.code !== 'UNAVAILABLE',
  `${stop.status} ${stop.data?.error?.code ?? 'ok'}`
)

const unknown = await json('/api/v1/nope', { credential })
check('未知路径 404', unknown.data?.error?.code === 'NOT_FOUND', unknown.data?.error?.hint?.slice(0, 30))

// SSE：只要拿到头和第一帧就够，不在这里读一整条流
const ctrl = new AbortController()
const timer = setTimeout(() => ctrl.abort(), 4000)
let sseOk = false
try {
  const res = await fetch(`${BASE}/api/v1/events`, {
    headers: { Authorization: `Bearer ${credential}`, Accept: 'text/event-stream' },
    signal: ctrl.signal
  })
  const reader = res.body.getReader()
  const { value } = await reader.read()
  const head = new TextDecoder().decode(value ?? new Uint8Array())
  sseOk = res.status === 200 && head.includes('retry: 3000') && head.includes('connected')
  ctrl.abort()
} catch {
  sseOk = false
} finally {
  clearTimeout(timer)
}
check('events 流能开', sseOk, sseOk ? 'retry + connected' : '没读到首帧')

let failed = 0
for (const r of results) {
  if (!r.ok) failed += 1
  console.log(`${r.ok ? 'ok  ' : 'FAIL'} ${r.name} — ${r.detail ?? ''}`)
}
console.log(`\n${results.length - failed}/${results.length} ok`)
process.exit(failed ? 1 : 0)
