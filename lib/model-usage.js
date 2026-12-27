/**
 * 按模型汇总 token 用量。
 *
 * 数据来自 DSH 会话日志里两种一手事件（和上下文用量那条路同源，不另记账）：
 *   · `assistant/message` 的 `data.usage`：输入 / 输出 / 缓存读 / 缓存写；
 *     模型写在 `data.message.source.{provider,model}`（每一步请求自己带的，
 *     中途切过模型也不会算到旧模型头上）；
 *   · `request/header`：`data.header.config.{provider,model}`，仅当某条消息的
 *     source 缺字段时兜底（例如老日志）。
 *
 * 计数口径和 lib/index.js 的 usageInputTokens 一致：inputTokens 只是没走缓存的那部分，
 * 缓存读、缓存写各算各的，四块相加才是这条消息真正的 token 总量。reasoning token
 * 已经包含在 outputTokens 里，不另加，免得重复计算。
 */

function n(v) {
  return typeof v === 'number' && Number.isFinite(v) && v > 0 ? v : 0
}

function modelKey(provider, model) {
  return `${provider}\u0000${model}`
}

export function emptyUsageRow(provider, model) {
  return {
    provider,
    model,
    calls: 0,
    inputTokens: 0,
    outputTokens: 0,
    cacheReadTokens: 0,
    cacheWriteTokens: 0,
    totalTokens: 0,
    firstUsedAt: null,
    lastUsedAt: null,
  }
}

/** 从一个会话的原始事件里汇总各模型用量；返回数组（未排序）。 */
export function summarizeUsageEvents(events) {
  const rows = new Map()
  if (!Array.isArray(events)) return []
  let lastHeader = null
  const touch = (provider, model) => {
    if (!provider || !model) return null
    const key = modelKey(provider, model)
    let row = rows.get(key)
    if (!row) {
      row = emptyUsageRow(provider, model)
      rows.set(key, row)
    }
    return row
  }
  for (const e of events) {
    if (!e || typeof e !== 'object') continue
    if (e.type === 'request/header') {
      const cfg = e.data?.header?.config
      if (cfg && typeof cfg.provider === 'string' && typeof cfg.model === 'string' && cfg.provider && cfg.model) {
        lastHeader = { provider: cfg.provider, model: cfg.model }
      }
      continue
    }
    if (e.type !== 'assistant/message') continue
    const usage = e.data?.usage
    if (!usage || typeof usage !== 'object') continue
    const src = e.data?.message?.source
    const provider = (typeof src?.provider === 'string' && src.provider) ? src.provider : (lastHeader?.provider ?? '')
    const model = (typeof src?.model === 'string' && src.model) ? src.model : (lastHeader?.model ?? '')
    const row = touch(provider, model)
    if (!row) continue
    const input = n(usage.inputTokens)
    const output = n(usage.outputTokens)
    const cacheRead = n(usage.cacheReadTokens)
    const cacheWrite = n(usage.cacheWriteTokens)
    let total = input + output + cacheRead + cacheWrite
    if (total === 0) total = n(usage.totalTokens)
    row.calls += 1
    row.inputTokens += input
    row.outputTokens += output
    row.cacheReadTokens += cacheRead
    row.cacheWriteTokens += cacheWrite
    row.totalTokens += total
    const t = typeof e.time === 'number' && Number.isFinite(e.time) && e.time > 0 ? e.time : null
    if (t != null) {
      if (row.firstUsedAt == null || t < row.firstUsedAt) row.firstUsedAt = t
      if (row.lastUsedAt == null || t > row.lastUsedAt) row.lastUsedAt = t
    }
  }
  return [...rows.values()]
}

/** 把若干会话的汇总并进同一个 Map（键 provider+model）。 */
export function mergeUsageInto(target, rows) {
  for (const r of rows ?? []) {
    if (!r || !r.provider || !r.model) continue
    const key = modelKey(r.provider, r.model)
    let t = target.get(key)
    if (!t) {
      t = emptyUsageRow(r.provider, r.model)
      target.set(key, t)
    }
    t.calls += r.calls ?? 0
    t.inputTokens += r.inputTokens ?? 0
    t.outputTokens += r.outputTokens ?? 0
    t.cacheReadTokens += r.cacheReadTokens ?? 0
    t.cacheWriteTokens += r.cacheWriteTokens ?? 0
    t.totalTokens += r.totalTokens ?? 0
    if (r.firstUsedAt != null) {
      if (t.firstUsedAt == null || r.firstUsedAt < t.firstUsedAt) t.firstUsedAt = r.firstUsedAt
    }
    if (r.lastUsedAt != null) {
      if (t.lastUsedAt == null || r.lastUsedAt > t.lastUsedAt) t.lastUsedAt = r.lastUsedAt
    }
  }
  return target
}

/** 按总 token 从多到少排；一样多时最近用过的排前面。 */
export function sortUsageRows(rows) {
  return [...rows].sort((a, b) => {
    if (b.totalTokens !== a.totalTokens) return b.totalTokens - a.totalTokens
    if (b.calls !== a.calls) return b.calls - a.calls
    return (b.lastUsedAt ?? 0) - (a.lastUsedAt ?? 0)
  })
}
