/**
 * `/api/v1` —— 给**原生客户端**吃的那一套。
 *
 * ## 为什么另起一条前缀，而不是把 `/mini/api/*` 改干净
 *
 * 手机页面（服务端下发的 `page.html` + 20 个 `page-*.js`）现在就吃 `/mini/api/*`，
 * 它跑在用户的手机上，**更新不了**。原地改语义，等于把那批页面同时打断。
 * 所以：`/api/v1` 是新契约，`/mini/api/*` 逐步改成转调这里的同一套 handler——
 * 一套实现两个出口，不允许两套并行（两套的下场是"网页能做的手机做不了"，
 * 而且没人知道差在哪一条）。
 *
 * ## 三条底线
 *
 * 1. **只认 Bearer**，不吃 cookie、不吃 query 令牌——令牌落到 URL 上就会进
 *    代理日志、浏览器历史和 Referer。
 * 2. **信封固定** `{ ok, data }` / `{ ok, error:{ code, message, hint, retryable } }`，
 *    客户端按 `code` 分支，不匹配中文文案。
 * 3. **事件带 `id`（= seq）**，能续传；补不上就明说 `stream.gap`，不许装作补上了。
 */

import { CODES, fail, ok, readJson } from './envelope.js'
import { EventHub } from './hub.js'
import { randomBytes } from 'node:crypto'

/** 客户端最低版本。抬这个数只有一种理由：老客户端会**写坏**数据。 */
const MIN_CLIENT = 3

/**
 * 这些能力**不在 v1 里重写**，转发给老实现（`/mini/api/*`），由 `forward` 收口。
 *
 * 判据只有一条：老实现里这段逻辑跟「网页」没关系、只跟「机身上的对象」有关
 * （会话绑定、模型选择、待审批、上传、工作区……）。反过来说，凡是跟页面渲染
 * 耦合的（SSE 的帧形状、HTML），就不能转发，得在 v1 自己写。
 */
const LEGACY_ROUTES = {
  'GET /api/v1/models': '/mini/api/models',
  'POST /api/v1/models': '/mini/api/set-model',
  // 模型长度（上下文窗口 / 最大输出 token 数）：GET 读、POST 改，值传 null 恢复默认。
  'GET /api/v1/model-limits': '/mini/api/model-limits',
  'POST /api/v1/model-limits': '/mini/api/model-limits',
  // 全机按模型汇总的 token 用量（设置页「各模型用量」）。
  'GET /api/v1/model-usage': '/mini/api/model-usage',
  // 单个会话的官方运行数据（底栏数据行 + 详情小窗）。
  'GET /api/v1/session-stats': '/mini/api/session-stats',
  'POST /api/v1/bind': '/mini/api/bind',
  'POST /api/v1/stop': '/mini/api/stop',
  'GET /api/v1/pending': '/mini/api/pending',
  'POST /api/v1/answer': '/mini/api/answer',
  'POST /api/v1/approval': '/mini/api/approval',
  'GET /api/v1/trajectory': '/mini/api/trajectory',
  'GET /api/v1/version': '/mini/api/version',
  'POST /api/v1/session/rename': '/mini/api/session/rename',
  'POST /api/v1/session/fork': '/mini/api/session/fork',
  'POST /api/v1/session/pin': '/mini/api/session/pin',
  'POST /api/v1/session/archive': '/mini/api/session/archive',
  'POST /api/v1/upload': '/mini/api/upload',
  'POST /api/v1/heartbeat': '/mini/api/heartbeat',
  'POST /api/v1/presence': '/mini/api/presence',
  'GET /api/v1/workspaces': '/mini/api/workspaces',
  // 登记一个新工作区（新建会话时「换个文件夹」）：POST 同一个路径，body 是 { path }。
  'POST /api/v1/workspaces': '/mini/api/workspaces',
  // 挑工作区用的目录浏览：只列文件夹，不读文件内容。
  'GET /api/v1/browse/roots': '/mini/api/browse/roots',
  'GET /api/v1/browse': '/mini/api/browse',
  'POST /api/v1/browse/mkdir': '/mini/api/browse/mkdir',
  'GET /api/v1/commands': '/mini/api/commands',
  'GET /api/v1/permissions': '/mini/api/permissions',
  // 权限档位也能改：GET 是「有哪些档」，POST 是「切到哪一档」（老接口同一个路径）。
  'POST /api/v1/permissions': '/mini/api/permissions',
  'GET /api/v1/subagents': '/mini/api/subagents',
  // ---- 下面是客户端真正用起来还需要的那几条（2026-12-26 补齐）----
  'POST /api/v1/command': '/mini/api/command',        // 执行斜杠指令（/compact 等）
  'POST /api/v1/unqueue': '/mini/api/unqueue',        // 撤掉排队里的那条
  'POST /api/v1/session/unarchive': '/mini/api/session/unarchive',
  'GET /api/v1/todos': '/mini/api/todos',
  'GET /api/v1/agent-presets': '/mini/api/agent-presets',
  'POST /api/v1/subagent/stop': '/mini/api/subagent/stop',
  'POST /api/v1/subagent/ask': '/mini/api/subagent/ask',
  'GET /api/v1/plugins': '/mini/api/plugins',
  'GET /api/v1/busy-enter': '/mini/api/busy-enter',
  'POST /api/v1/busy-enter': '/mini/api/busy-enter'
}

/** 带路径参数的路由：`/api/v1/workspaces/:id/sessions` → 老接口同一个形状。 */
const LEGACY_PATTERNS = [
  [/^\/api\/v1\/workspaces\/[^/]+\/sessions$/, (p) => p.replace(/^\/api\/v1\//, '/mini/api/')]
]

export function createV1({
  store,
  token,
  devices,
  onInstruction,
  authorize,
  forward,
  log,
  version = '0.2.x',
  hub: injectedHub,
  onSessionOpened,
  nav,
  shareLinks
} = {}) {
  const hub = injectedHub || new EventHub()
  /** 幂等表：`deviceId + key` → 上一次的结果。10 分钟内重放直接回原件。 */
  const idempotent = new Map()
  const IDEMPOTENT_TTL_MS = 10 * 60 * 1000
  /** 在途请求合并（审计第 7 条）：同一 `deviceId + key` 的并发请求只发一次。 */
  const inflight = new Map()

  function sweepIdempotent(now) {
    for (const [key, rec] of idempotent) {
      const ttl = rec.ttl ?? IDEMPOTENT_TTL_MS
      if (now - rec.at > ttl) idempotent.delete(key)
    }
  }

  function ident(req, url) {
    try {
      return authorize ? authorize(req, url) : null
    } catch {
      return null
    }
  }

  function requireIdent(req, res, url) {
    const who = ident(req, url)
    if (!who) {
      fail(res, CODES.UNAUTHORIZED, '没有凭据，或者凭据已经失效。', {
        hint: '用配对拿到的设备令牌，放在 Authorization: Bearer 里。'
      })
      return null
    }
    return who
  }

  function features() {
    // 有就有、没有就没有——客户端据此决定**整块显示还是整块不显示**，
    // 不再靠"打一发看是不是 503"来探测。
    return {
      e2ee: true,
      files: true,
      mirror: true,
      bridge: true,
      tts: typeof store?.snapshot === 'function',
      asr: true
    }
  }

  async function handle(req, res, url, path) {
    const method = String(req.method || 'GET').toUpperCase()

    // ---- 能力协商（不需要凭据：客户端要在登录前就知道该不该升级） ----
    if (path === '/api/v1/hello' || path === '/api/v1/hello/') {
      if (method !== 'GET') return fail(res, CODES.BAD_REQUEST, 'hello 只接 GET。')
      const snapshot = safeSnapshot()
      return ok(res, {
        server: { plugin: version, api: '1', build: process.env.DSH_BUILD || null },
        minClient: MIN_CLIENT,
        features: features(),
        limits: {
          uploadMaxBytes: 50 * 1024 * 1024,
          historyMax: null,
          eventBuffer: hub.size
        },
        auth: { schemes: ['bearer'], deviceCredentials: Boolean(devices) },
        session: snapshot ? { boundSessionId: snapshot.boundSessionId ?? null } : null
      })
    }

    // ---- 事件流 ----
    if (path === '/api/v1/events' || path === '/api/v1/events/') {
      if (method !== 'GET') return fail(res, CODES.BAD_REQUEST, 'events 只接 GET。')
      const who = requireIdent(req, res, url)
      if (!who) return
      const lastId = req.headers['last-event-id']
      const rawSince = lastId ?? url.searchParams.get('since') ?? ''
      const since = rawSince === '' ? null : Number(rawSince)
      const topics = String(url.searchParams.get('topics') || '')
        .split(',')
        .map((t) => t.trim())
        .filter(Boolean)
      const opened = hub.open(res, {
        since: Number.isFinite(since) ? since : null,
        topics,
        clientId: String(url.searchParams.get('clientId') || ''),
        deviceId: who.id,
        onOpen: (info) => log?.info?.('[api/v1] events open', info)
      })
      log?.info?.('[api/v1] events', { since: opened.info.since, gap: Boolean(opened.info.gap), topics })
      return
    }

    // ---- 现状（客户端冷启动第一屏用） ----
    if (path === '/api/v1/state' || path === '/api/v1/state/') {
      if (method !== 'GET') return fail(res, CODES.BAD_REQUEST, 'state 只接 GET。')
      const who = requireIdent(req, res, url)
      if (!who) return
      const snapshot = safeSnapshot()
      return ok(res, {
        boundSessionId: snapshot?.boundSessionId ?? null,
        head: hub.head,
        epoch: hub.epoch,
        events: hub.stats(),
        who: { kind: who.kind, id: who.id }
      })
    }

    // ---- 快照（v1 原生，不再转老实现）----
    // 快照里**不再带完整历史**：它是每条广播都发整份的，长会话下每帧几百 KB。
    // 现在只带最近一段（条数 + 字节双上限，见 store 的 capHistoryForSnapshot），
    // 加一个 historyRev 指纹；客户端本地落库后只在 rev 变化时走 /history 增量拉。
    if (path === '/api/v1/snapshot' || path === '/api/v1/snapshot/') {
      if (method !== 'GET') return fail(res, CODES.BAD_REQUEST, 'snapshot 只接 GET。')
      const who = requireIdent(req, res, url)
      if (!who) return
      const snapshot = safeSnapshot()
      if (snapshot?.boundSessionId && typeof onSessionOpened === 'function') {
        try { onSessionOpened(snapshot.boundSessionId) } catch { /* 读历史失败不挡快照 */ }
      }
      return ok(res, snapshot)
    }

    // ---- 增量历史：完整历史在这里按时间戳拉 ----
    // ?sessionId=&sinceTs=<ms>&limit=<1..1000>：只回 timestamp > sinceTs 的那几条。
    // 客户端每会话记一个 rev（长度:末条时间戳），rev 没变就不必调；变了就 sinceTs
    // 从本地最早缺的那条往前拉，truncated=true 时继续退着拉。
    if (path === '/api/v1/history' || path === '/api/v1/history/') {
      if (method !== 'GET') return fail(res, CODES.BAD_REQUEST, 'history 只接 GET。')
      const who = requireIdent(req, res, url)
      if (!who) return
      if (typeof store?.historyDeltaOf !== 'function') {
        return fail(res, CODES.UNAVAILABLE, '这台电脑上的插件还没接上增量历史。', {
          hint: '插件版本较旧，快照里仍带完整历史；升级电脑端插件后可走增量。'
        })
      }
      const snapshot = safeSnapshot()
      const asked = String(url.searchParams.get('sessionId') || '')
      const sessionId = asked || snapshot?.boundSessionId || null
      if (sessionId && typeof onSessionOpened === 'function') {
        try { onSessionOpened(sessionId) } catch { /* 同上 */ }
      }
      const sinceRaw = url.searchParams.get('sinceTs')
      const sinceTs = sinceRaw != null && Number.isFinite(Number(sinceRaw)) ? Number(sinceRaw) : 0
      const limitRaw = url.searchParams.get('limit')
      const limit = limitRaw != null && Number.isFinite(Number(limitRaw)) ? Number(limitRaw) : 400
      const beforeRaw = url.searchParams.get('beforeTs')
      const beforeTs = beforeRaw != null && beforeRaw !== '' && Number.isFinite(Number(beforeRaw))
        ? Number(beforeRaw)
        : null
      return ok(res, store.historyDeltaOf(sessionId, { sinceTs, beforeTs, limit }))
    }

    // ---- 已安排（dsh-schedule 服务）----
    // list/create/run/edit 直通 nav.schedule；服务没加载就如实说没有。
    if (path === '/api/v1/schedule' || path === '/api/v1/schedule/') {
      if (method !== 'GET' && method !== 'POST') return fail(res, CODES.BAD_REQUEST, 'schedule 只接 GET / POST。')
      const who = requireIdent(req, res, url)
      if (!who) return
      if (!nav?.schedule) return fail(res, CODES.UNAVAILABLE, '这台电脑上的 DSH 没加载「已安排」服务。', {
        hint: '需要 dsh-web-app 组合（默认已加载）；服务没注入时这里如实说没有。'
      })
      let body = {}
      if (method === 'POST') {
        try { body = await readJson(req) } catch { return fail(res, CODES.BAD_REQUEST, 'body 读不出来。') }
      }
      try {
        if (method === 'GET') return ok(res, await nav.schedule.list({}))
        return ok(res, await nav.schedule.create(body))
      } catch (err) {
        return fail(res, CODES.BAD_REQUEST, String(err?.message ?? err))
      }
    }
    if (path === '/api/v1/schedule/run' && method === 'POST') {
      const who = requireIdent(req, res, url)
      if (!who) return
      if (!nav?.schedule) return fail(res, CODES.UNAVAILABLE, '这台电脑上的 DSH 没加载「已安排」服务。')
      try {
        const body = await readJson(req)
        return ok(res, await nav.schedule.run(body))
      } catch (err) {
        return fail(res, CODES.BAD_REQUEST, String(err?.message ?? err))
      }
    }
    if (path === '/api/v1/schedule/edit' && method === 'POST') {
      const who = requireIdent(req, res, url)
      if (!who) return
      if (!nav?.schedule) return fail(res, CODES.UNAVAILABLE, '这台电脑上的 DSH 没加载「已安排」服务。')
      try {
        const body = await readJson(req)
        return ok(res, await nav.schedule.edit(body))
      } catch (err) {
        return fail(res, CODES.BAD_REQUEST, String(err?.message ?? err))
      }
    }

    // ---- 分享（自建限时只读链接）----
    if (path === '/api/v1/share/create' && method === 'POST') {
      const who = requireIdent(req, res, url)
      if (!who) return
      const body = await readJson(req)
      const sessionId = String(body.sessionId ?? '')
      if (!sessionId) return fail(res, CODES.BAD_REQUEST, '要分享哪条会话？')
      // 高熵 token + 限时（默认 1 小时，上限 24 小时）；只存内存。
      const token = randomBytes(24).toString('hex')
      const ttlMin = Math.max(1, Math.min(1440, Number(body.ttlMinutes) || 60))
      shareLinks.set(token, { sessionId, expiresAt: Date.now() + ttlMin * 60_000 })
      return ok(res, { token, ttlMinutes: ttlMin })
    }
    if (path === '/api/v1/share/revoke' && method === 'POST') {
      const who = requireIdent(req, res, url)
      if (!who) return
      const body = await readJson(req)
      const token = String(body.token ?? '')
      if (token && shareLinks.delete(token)) return ok(res, { revoked: true })
      return ok(res, { revoked: false })
    }

    // ---- 发一句话 ----
    if (path === '/api/v1/messages' && method === 'POST') {
      const who = requireIdent(req, res, url)
      if (!who) return
      let body
      try {
        body = await readJson(req)
      } catch (err) {
        const code = err?.code === 'UPLOAD_TOO_LARGE' ? CODES.UPLOAD_TOO_LARGE : CODES.BAD_REQUEST
        return fail(res, code, err?.message || 'body 读不出来。')
      }
      const text = typeof body.text === 'string' ? body.text.trim() : ''
      const uploadIds = Array.isArray(body.uploadIds) ? body.uploadIds : []
      if (!text && !uploadIds.length) {
        return fail(res, CODES.BAD_REQUEST, '指令为空。', { hint: '至少给一句话，或者一个附件。' })
      }
      if (typeof onInstruction !== 'function') {
        return fail(res, CODES.UNAVAILABLE, '这台电脑上的插件没接上发送这条线。')
      }

      // 幂等：移动网络一定会重试，重试**不能**让 agent 跑两遍。
      const key = String(req.headers['idempotency-key'] || body.clientMsgId || '').trim()
      const now = Date.now()
      const idemKey = key ? `${who.id}:${key}` : ''
      if (key) {
        sweepIdempotent(now)
        const hit = idempotent.get(idemKey)
        if (hit) {
          return ok(res, hit.result, { idempotentReplay: true, code: CODES.IDEMPOTENT_REPLAY })
        }
        // 在途合并：同一个 key 的并发请求只发一次（审计第 7 条）；先来的那次
        // 成功后，这里直接回放缓存结果，不再重复注入。
        const pending = inflight.get(idemKey)
        if (pending) {
          const result = await pending
          if (result?.ok) {
            return ok(res, result, { idempotentReplay: true, code: CODES.IDEMPOTENT_REPLAY })
          }
          // 在途那次失败了：照常往下走（各自报各自的错），不拿失败当缓存。
        }
      }

      try {
        const task = onInstruction(text, uploadIds)
        if (idemKey) inflight.set(idemKey, task)
        try {
          const result = await task
          if (result?.ok) {
            // **只缓存成功结果**（审计第 7 条）：失败不该被同一 key 重试 10 分钟锁死。
            if (idemKey) idempotent.set(idemKey, { at: now, result })
            return ok(res, result, key ? { idempotencyKey: key } : undefined)
          }
          if (idemKey) {
            // 失败短缓存 3 秒：挡住「立刻重发」的重复注入，但一分钟后再试是允许的。
            idempotent.set(idemKey, { at: now, result, ttl: 3_000 })
          }
          return fail(res, CODES.SESSION_BUSY, result?.error || '这条指令没被收下。', {
            data: result ?? null,
            retryable: true,
          })
        } finally {
          if (idemKey) inflight.delete(idemKey)
        }
      } catch (err) {
        log?.error?.('[api/v1] messages 失败', err)
        return fail(res, CODES.INTERNAL, '发送时出错了。')
      }
    }

    // ---- 转发给老实现的那一批（一套实现，两个出口）----
    const bare = path.replace(/\/$/, '')
    let legacy = LEGACY_ROUTES[`${method} ${bare}`]
    if (!legacy) {
      for (const [re, toLegacy] of LEGACY_PATTERNS) {
        if (re.test(bare)) {
          legacy = toLegacy(bare)
          break
        }
      }
    }
    if (legacy) {
      const who = requireIdent(req, res, url)
      if (!who) return
      if (typeof forward !== 'function') {
        return fail(res, CODES.UNAVAILABLE, `${path} 没接上老实现。`, {
          hint: '插件版本不对，或者 createMiniServer 里没传 forward。'
        })
      }
      const { status, data } = await forward(req, res, legacy + (url.search || ''))
      const body = data && typeof data === 'object' ? data : { value: data }
      if (status >= 400) {
        const code =
          status === 401 || status === 403
            ? CODES.UNAUTHORIZED
            : status === 404
              ? CODES.NOT_FOUND
              : status === 429
                ? CODES.RATE_LIMITED
                : status >= 500
                  ? CODES.UNAVAILABLE
                  : CODES.BAD_REQUEST
        return fail(res, code, String(body.error || `老接口回了 HTTP ${status}`), { data: body })
      }
      // 老接口自己带 `ok: true`，进信封之后这一层是重复的，摘掉。
      const { ok: _legacyOk, ...rest } = body
      return ok(res, rest)
    }

    return fail(res, CODES.NOT_FOUND, `没有这条路：${method} ${path}`, {
      hint: '可用：hello / state / snapshot / history / events / messages / stop / models / bind / pending / answer / approval / trajectory / upload / version / session/* / workspaces / browse。'
    })
  }

  function safeSnapshot() {
    try {
      return store?.snapshot?.() ?? null
    } catch {
      return null
    }
  }

  return {
    handle,
    hub,
    publish: (event, data) => hub.publish(event, data),
    dropDevice: (deviceId) => hub.dropDevice(deviceId),
    stats: () => hub.stats(),
    MIN_CLIENT
  }
}
