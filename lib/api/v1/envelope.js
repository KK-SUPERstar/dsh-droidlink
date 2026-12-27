/**
 * `/api/v1` 的响应信封与错误码。
 *
 * 为什么要有一层信封：手机端要**按 code 分支**，不能去匹配中文文案——文案会改，
 * code 不改。旧接口是一堆 `{ error: '…' }` 各写各的，客户端只能把中文字符串
 * 抄进代码里做判断，改一个字就静默失效。
 */

/** 第一批错误码。只增不改：改名等于让老客户端的分支全部走空。 */
export const CODES = {
  UNAUTHORIZED: 'UNAUTHORIZED',
  DEVICE_REVOKED: 'DEVICE_REVOKED',
  NO_BOUND_SESSION: 'NO_BOUND_SESSION',
  SESSION_GONE: 'SESSION_GONE',
  SESSION_BUSY: 'SESSION_BUSY',
  EVENT_GAP: 'EVENT_GAP',
  IDEMPOTENT_REPLAY: 'IDEMPOTENT_REPLAY',
  RATE_LIMITED: 'RATE_LIMITED',
  UPLOAD_TOO_LARGE: 'UPLOAD_TOO_LARGE',
  UNAVAILABLE: 'UNAVAILABLE',
  E2EE_REQUIRED: 'E2EE_REQUIRED',
  BAD_REQUEST: 'BAD_REQUEST',
  NOT_FOUND: 'NOT_FOUND',
  INTERNAL: 'INTERNAL'
}

/** 错误码 → 默认的 HTTP 状态。handler 可以覆盖。 */
const DEFAULT_STATUS = {
  UNAUTHORIZED: 401,
  DEVICE_REVOKED: 401,
  NO_BOUND_SESSION: 409,
  SESSION_GONE: 404,
  SESSION_BUSY: 409,
  EVENT_GAP: 409,
  IDEMPOTENT_REPLAY: 200,
  RATE_LIMITED: 429,
  UPLOAD_TOO_LARGE: 413,
  UNAVAILABLE: 503,
  E2EE_REQUIRED: 428,
  BAD_REQUEST: 400,
  NOT_FOUND: 404,
  INTERNAL: 500
}

export function sendJson(res, status, payload, headers) {
  if (res.headersSent) return
  const body = JSON.stringify(payload)
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
    'Content-Length': Buffer.byteLength(body),
    ...(headers || {})
  })
  res.end(body)
}

/** 成功信封。`server` 那一段每条都带，客户端据此发现"服务端换了"。 */
export function ok(res, data, meta) {
  sendJson(res, 200, {
    ok: true,
    data: data ?? null,
    ...(meta ? { meta } : {})
  })
}

/**
 * 失败信封。
 * @param {object} res
 * @param {string} code CODES 里的一个
 * @param {string} message 给人看的一句话
 * @param {object} [extra] `{ hint, retryable, status, data }`
 */
export function fail(res, code, message, extra = {}) {
  const status = extra.status || DEFAULT_STATUS[code] || 500
  sendJson(res, status, {
    ok: false,
    error: {
      code,
      message: message || code,
      ...(extra.hint ? { hint: extra.hint } : {}),
      retryable: extra.retryable === true
    },
    ...(extra.data !== undefined ? { data: extra.data } : {})
  })
}

/**
 * 读 JSON body，带体积上限。
 * 超限就**断开连接**而不是先读完再拒绝——不这么做，一个 200MB 的 body 会把
 * 内存吃穿。上限和旧接口的 `MAX_BODY` 同一个口径（64KB）。
 */
export function readJson(req, { limit = 64 * 1024 } = {}) {
  return new Promise((resolve, reject) => {
    let size = 0
    const chunks = []
    let done = false
    const finish = (err, value) => {
      if (done) return
      done = true
      if (err) reject(err)
      else resolve(value)
    }
    req.on('data', (chunk) => {
      if (done) return
      size += chunk.length
      if (size > limit) {
        finish(Object.assign(new Error('body 太大'), { code: 'UPLOAD_TOO_LARGE' }))
        return
      }
      chunks.push(chunk)
    })
    req.on('end', () => {
      if (done) return
      const raw = Buffer.concat(chunks).toString('utf8').trim()
      if (!raw) return finish(null, {})
      try {
        finish(null, JSON.parse(raw))
      } catch {
        finish(Object.assign(new Error('body 不是合法 JSON'), { code: 'BAD_REQUEST' }))
      }
    })
    req.on('error', (err) => finish(err))
  })
}
