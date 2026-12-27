import test from 'node:test'
import assert from 'node:assert/strict'
import { createV1 } from '../lib/api/v1/index.js'

function fakeReq({ method = 'GET', headers = {}, body = null } = {}) {
  const listeners = {}
  const req = {
    method,
    headers,
    on(event, fn) {
      ;(listeners[event] ||= []).push(fn)
      return req
    }
  }
  queueMicrotask(() => {
    if (body !== null) {
      const chunk = Buffer.from(typeof body === 'string' ? body : JSON.stringify(body))
      for (const fn of listeners.data || []) fn(chunk)
    }
    for (const fn of listeners.end || []) fn()
  })
  return req
}

function fakeRes() {
  const chunks = []
  const res = {
    headersSent: false,
    status: 0,
    chunks,
    writeHead(status, headers) {
      this.status = status
      this.headers = headers
      this.headersSent = true
      return this
    },
    write(s) {
      chunks.push(String(s))
      return true
    },
    end(s) {
      if (s) chunks.push(String(s))
    },
    on() {},
    get text() {
      return chunks.join('')
    },
    get json() {
      return JSON.parse(chunks.join(''))
    }
  }
  return res
}

function urlOf(q = '') {
  return new URL(`http://127.0.0.1/api/v1/x${q}`)
}

function build(overrides = {}) {
  const sent = []
  const v1 = createV1({
    store: { snapshot: () => ({ boundSessionId: 'session-1' }) },
    token: 'T0KEN',
    devices: { verify: (c) => (c === 'DEV1' ? { id: 'dev-1' } : null) },
    onInstruction: async (text, ids) => {
      sent.push({ text, ids })
      return { ok: true, messageId: `m-${sent.length}` }
    },
    authorize: (req) => {
      const h = String(req.headers.authorization || '')
      if (!h.startsWith('Bearer ')) return null
      const cred = h.slice(7)
      if (cred === 'DEV1') return { kind: 'device', id: 'dev-1' }
      if (cred === 'T0KEN') return { kind: 'token', id: 'token' }
      return null
    },
    log: { info() {}, error() {} },
    ...overrides
  })
  return { v1, sent }
}

test('hello 不需要凭据，且给出能力与上限', async () => {
  const { v1 } = build()
  const res = fakeRes()
  await v1.handle(fakeReq(), res, urlOf(), '/api/v1/hello')
  assert.equal(res.status, 200)
  assert.equal(res.json.ok, true)
  assert.equal(res.json.data.minClient >= 1, true)
  assert.equal(res.json.data.limits.eventBuffer > 0, true)
  assert.deepEqual(res.json.data.auth.schemes, ['bearer'])
})

test('没有 Bearer 一律 401', async () => {
  const { v1 } = build()
  const res = fakeRes()
  await v1.handle(fakeReq(), res, urlOf(), '/api/v1/state')
  assert.equal(res.status, 401)
  assert.equal(res.json.error.code, 'UNAUTHORIZED')
})

test('state 回绑定的会话与事件头', async () => {
  const { v1 } = build()
  const res = fakeRes()
  await v1.handle(
    fakeReq({ headers: { authorization: 'Bearer DEV1' } }),
    res,
    urlOf(),
    '/api/v1/state'
  )
  assert.equal(res.status, 200)
  assert.equal(res.json.data.boundSessionId, 'session-1')
  assert.equal(res.json.data.who.id, 'dev-1')
})

test('messages：同一个 Idempotency-Key 只注入一次', async () => {
  const { v1, sent } = build()
  const one = fakeRes()
  await v1.handle(
    fakeReq({
      method: 'POST',
      headers: { authorization: 'Bearer DEV1', 'idempotency-key': 'k1' },
      body: { text: '你好' }
    }),
    one,
    urlOf(),
    '/api/v1/messages'
  )
  assert.equal(one.status, 200)
  assert.equal(sent.length, 1)

  const two = fakeRes()
  await v1.handle(
    fakeReq({
      method: 'POST',
      headers: { authorization: 'Bearer DEV1', 'idempotency-key': 'k1' },
      body: { text: '你好' }
    }),
    two,
    urlOf(),
    '/api/v1/messages'
  )
  assert.equal(two.status, 200)
  assert.equal(sent.length, 1, '重放不能再注入一次')
  assert.equal(two.json.meta.idempotentReplay, true)
})

test('messages：空指令 400，不调 onInstruction', async () => {
  const { v1, sent } = build()
  const res = fakeRes()
  await v1.handle(
    fakeReq({ method: 'POST', headers: { authorization: 'Bearer DEV1' }, body: { text: '   ' } }),
    res,
    urlOf(),
    '/api/v1/messages'
  )
  assert.equal(res.status, 400)
  assert.equal(res.json.error.code, 'BAD_REQUEST')
  assert.equal(sent.length, 0)
})

test('events：连上就带 retry 与 connected 注释行，且能按 since 补发', async () => {
  const { v1 } = build()
  v1.publish('assistant.delta', { text: 'a' })
  v1.publish('assistant.delta', { text: 'b' })
  const res = fakeRes()
  await v1.handle(
    fakeReq({ headers: { authorization: 'Bearer DEV1', 'last-event-id': '1' } }),
    res,
    new URL('http://127.0.0.1/api/v1/events?since=1'),
    '/api/v1/events'
  )
  assert.equal(res.status, 200)
  assert.equal(res.headers['Content-Type'], 'text/event-stream; charset=utf-8')
  assert.ok(res.text.includes('retry: 3000'))
  assert.ok(res.text.includes('id: 2'))
  assert.ok(!res.text.includes('id: 1\n'))
})

test('未知路径 404 且带可用路径提示', async () => {
  const { v1 } = build()
  const res = fakeRes()
  await v1.handle(fakeReq({ headers: { authorization: 'Bearer DEV1' } }), res, urlOf(), '/api/v1/nope')
  assert.equal(res.status, 404)
  assert.equal(res.json.error.code, 'NOT_FOUND')
  assert.ok(res.json.error.hint.includes('hello'))
  assert.ok(res.json.error.hint.includes('models'))
})

test('转发：v1 的 stop 交给老实现，路径和查询串都带过去', async () => {
  const seen = []
  const { v1 } = build({
    forward: async (req, res, legacyPath) => {
      seen.push(legacyPath)
      return { status: 200, data: { ok: true, stopped: true } }
    }
  })
  const res = fakeRes()
  await v1.handle(
    fakeReq({ method: 'POST', headers: { authorization: 'Bearer DEV1' }, body: {} }),
    res,
    urlOf('?sessionId=s-1'),
    '/api/v1/stop'
  )
  assert.equal(res.status, 200)
  assert.equal(res.json.ok, true)
  assert.equal(res.json.data.stopped, true)
  // 老接口里那一层 `ok` 摘掉了，信封里只留一份
  assert.equal(res.json.data.ok, undefined)
  assert.deepEqual(seen, ['/mini/api/stop?sessionId=s-1'])
})

test('转发：老实现报错要如实变成 v1 错误码，不吞成 200', async () => {
  const { v1 } = build({
    forward: async () => ({ status: 503, data: { error: '这台电脑上的 DSH 没提供模型目录。' } })
  })
  const res = fakeRes()
  await v1.handle(
    fakeReq({ headers: { authorization: 'Bearer DEV1' } }),
    res,
    urlOf(),
    '/api/v1/models'
  )
  assert.equal(res.json.error.code, 'UNAVAILABLE')
  assert.equal(res.json.error.message, '这台电脑上的 DSH 没提供模型目录。')
})

test('转发：没接上老实现时说清楚，而不是报 404', async () => {
  const { v1 } = build()
  const res = fakeRes()
  await v1.handle(
    fakeReq({ headers: { authorization: 'Bearer DEV1' } }),
    res,
    urlOf(),
    '/api/v1/models'
  )
  assert.equal(res.json.error.code, 'UNAVAILABLE')
  assert.ok(res.json.error.message.includes('没接上老实现'))
})

test('转发路由一样要鉴权', async () => {
  const { v1 } = build({ forward: async () => ({ status: 200, data: {} }) })
  const res = fakeRes()
  await v1.handle(fakeReq({ headers: {} }), res, urlOf(), '/api/v1/pending')
  assert.equal(res.json.error.code, 'UNAUTHORIZED')
})

test('转发：工作区登记与挑目录（browse）都转给老实现，POST 体不丢路径', async () => {
  const seen = []
  const { v1 } = build({
    forward: async (req, res, legacyPath) => {
      seen.push(legacyPath)
      if (legacyPath.startsWith('/mini/api/workspaces') && req.method === 'POST') {
        return { status: 200, data: { ok: true, created: true, workspace: { id: 'w-new', title: '新目录', path: 'C:\\proj' }, workspaces: [] } }
      }
      if (legacyPath.startsWith('/mini/api/browse/roots')) {
        return { status: 200, data: { ok: true, home: 'C:\\Users\\u', drives: ['C:\\', 'D:\\'], recent: [] } }
      }
      if (legacyPath.startsWith('/mini/api/browse?')) {
        return { status: 200, data: { ok: true, path: 'C:\\proj', ancestors: [], dirs: [{ name: 'src', path: 'C:\\proj\\src' }], total: 1, truncated: false } }
      }
      return { status: 200, data: { ok: true, path: 'C:\\proj\\newdir' } }
    }
  })
  const cases = [
    ['POST', '/api/v1/workspaces', '', {}],
    ['GET', '/api/v1/browse/roots', '', {}],
    ['GET', '/api/v1/browse', '?path=C%3A%5Cproj', {}],
    ['POST', '/api/v1/browse/mkdir', '', { path: 'C:\\proj', name: 'newdir' }]
  ]
  for (const [method, path, qs, body] of cases) {
    const res = fakeRes()
    await v1.handle(
      fakeReq({ method, headers: { authorization: 'Bearer DEV1' }, body }),
      res,
      urlOf(qs),
      path
    )
    assert.equal(res.status, 200, path)
    assert.equal(res.json.ok, true, path)
  }
  assert.deepEqual(seen, [
    '/mini/api/workspaces',
    '/mini/api/browse/roots',
    '/mini/api/browse?path=C%3A%5Cproj',
    '/mini/api/browse/mkdir'
  ])
  // 老实现的 ok 只留信封那一层
  assert.ok(!seen.some((p) => p.includes('/api/v1/')))
})


test('转发：模型长度读写（model-limits）GET 带查询串、POST 带体，都转给老实现', async () => {
  const seen = []
  const { v1 } = build({
    forward: async (req, res, legacyPath) => {
      seen.push({ method: req.method, legacyPath })
      if (req.method === 'GET') {
        return {
          status: 200,
          data: {
            ok: true, provider: 'teleai', model: 'xing4.1-preview', editable: true,
            contextWindow: 128000, maxTokens: null, defaultContextWindow: 1000000, defaultMaxTokens: 128000
          }
        }
      }
      return {
        status: 200,
        data: {
          ok: true, provider: 'teleai', model: 'xing4.1-preview', editable: true,
          contextWindow: 256000, maxTokens: 64000
        }
      }
    }
  })
  const getRes = fakeRes()
  await v1.handle(
    fakeReq({ method: 'GET', headers: { authorization: 'Bearer DEV1' } }),
    getRes,
    urlOf('?provider=teleai&model=xing4.1-preview'),
    '/api/v1/model-limits'
  )
  assert.equal(getRes.status, 200)
  assert.equal(getRes.json.ok, true)
  assert.equal(getRes.json.data.contextWindow, 128000)

  const postRes = fakeRes()
  await v1.handle(
    fakeReq({
      method: 'POST', headers: { authorization: 'Bearer DEV1' },
      body: { provider: 'teleai', model: 'xing4.1-preview', contextWindow: 256000, maxTokens: 64000 }
    }),
    postRes,
    urlOf(''),
    '/api/v1/model-limits'
  )
  assert.equal(postRes.status, 200)
  assert.equal(postRes.json.ok, true)
  assert.equal(postRes.json.data.maxTokens, 64000)
  assert.deepEqual(seen, [
    { method: 'GET', legacyPath: '/mini/api/model-limits?provider=teleai&model=xing4.1-preview' },
    { method: 'POST', legacyPath: '/mini/api/model-limits' }
  ])
})


test('转发：模型用量 GET /api/v1/model-usage 转给 /mini/api/model-usage，refresh 查询串保留', async () => {
  const seen = []
  const { v1 } = build({
    forward: async (req, res, legacyPath) => {
      seen.push({ method: req.method, legacyPath })
      return {
        status: 200,
        data: {
          ok: true, generatedAt: 1798286000000, sessionCount: 2, scannedSessions: 2, failedSessions: 0,
          models: [{ provider: 'teleai', model: 'xing4.1-preview', calls: 3, totalTokens: 570 }],
        }
      }
    }
  })
  const res = fakeRes()
  await v1.handle(
    fakeReq({ method: 'GET', headers: { authorization: 'Bearer DEV1' } }),
    res,
    urlOf('?refresh=1'),
    '/api/v1/model-usage'
  )
  assert.equal(res.status, 200)
  assert.equal(res.json.ok, true)
  assert.equal(res.json.data.models[0].totalTokens, 570)
  assert.deepEqual(seen, [{ method: 'GET', legacyPath: '/mini/api/model-usage?refresh=1' }])
})

test('转发：会话统计 GET /api/v1/session-stats 转给 /mini/api/session-stats，session 查询串保留', async () => {
  const seen = []
  const { v1 } = build({
    forward: async (req, res, legacyPath) => {
      seen.push({ method: req.method, legacyPath })
      return {
        status: 200,
        data: {
          ok: true, sessionId: 'session-9',
          stats: { turns: 21, steps: 425 },
          usage: { uncachedInputTokens: 1, outputTokens: 2, cacheReadTokens: 3, cacheWriteTokens: 0 },
          context: { used: 342000, window: 1000000 },
          breakdown: { systemTokens: 1, toolsTokens: 2, messageTokens: 3 },
        }
      }
    }
  })
  const res = fakeRes()
  await v1.handle(
    fakeReq({ method: 'GET', headers: { authorization: 'Bearer DEV1' } }),
    res,
    urlOf('?session=session-9'),
    '/api/v1/session-stats'
  )
  assert.equal(res.status, 200)
  assert.equal(res.json.ok, true)
  assert.equal(res.json.data.sessionId, 'session-9')
  assert.equal(res.json.data.context.window, 1000000)
  assert.equal('ok' in res.json.data, false, '老接口的 ok 已由信封摘掉')
  assert.deepEqual(seen, [{ method: 'GET', legacyPath: '/mini/api/session-stats?session=session-9' }])
})
