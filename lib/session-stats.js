/**
 * 会话运行数据：把 DSH 官方的四个投影整理成手机底栏 / 详情小窗要的那一份。
 *
 * 数据全部来自 DSH 自己的投影（`sessionStats` / `tokenUsage` / `contextPressure` /
 * `contextBreakdown`），插件不自己拿事件累加——口径必须和电脑端桌面那一栏一致。
 *
 * 读法分两路：
 *   · 活会话：`sessions.get(id)` 拿到 Session，直接 `sessionProjections.getProjections`
 *     只算这四个 key，是内存里的 O(1) 读取；
 *   · 不在内存里的旧会话：`sessionQuery.observeSession(id, { projectionMode: 'all' })`
 *     读一次完整观察（自带缓存），从 `observation.projections.values` 取；
 * 两者都拿不到就返回 null 字段，不编 0、不拿别的数凑。
 */

/** 只向 DSH 要这四个投影，避免活会话把全部投影都算一遍。 */
export const SESSION_STATS_KEYS = [
  'sessionStats',
  'tokenUsage',
  'contextPressure',
  'contextBreakdown',
]

function num(value, { min = 0, strict = false } = {}) {
  if (typeof value !== 'number' || !Number.isFinite(value)) return null
  if (strict && value <= min) return null
  if (!strict && value < min) return null
  return value
}

function int(value) {
  const n = num(value)
  return n === null ? null : Math.trunc(n)
}

function pickStats(raw) {
  if (!raw || typeof raw !== 'object') return null
  return {
    turns: int(raw.turns),
    steps: int(raw.steps),
    llmMs: num(raw.llmMs),
    toolMs: num(raw.toolMs),
    ttftMs: num(raw.ttftMs),
    ttftSteps: int(raw.ttftSteps),
    decodeMs: num(raw.decodeMs),
    decodeTokens: int(raw.decodeTokens),
  }
}

function pickUsage(raw) {
  if (!raw || typeof raw !== 'object') return null
  return {
    uncachedInputTokens: int(raw.uncachedInputTokens),
    outputTokens: int(raw.outputTokens),
    cacheReadTokens: int(raw.cacheReadTokens),
    cacheWriteTokens: int(raw.cacheWriteTokens),
  }
}

/**
 * 上下文占用：和官方 `ContextMeter` / `context-occupancy.ts` 一个口径——
 * 优先用推算到「下一次请求」的 `projectedTokens`，没有才用 provider 报的
 * `pressureTokens`；分母是最近一次记录的 `contextWindow`。缺任一半返回 null。
 */
function pickContext(raw) {
  if (!raw || typeof raw !== 'object') return null
  const used = num(raw.projectedTokens) ?? num(raw.pressureTokens)
  const window = num(raw.contextWindow, { min: 0, strict: true })
  if (used === null || window === null) return null
  return { used, window }
}

function pickBreakdown(raw) {
  if (!raw || typeof raw !== 'object') return null
  return {
    systemTokens: int(raw.systemTokens),
    toolsTokens: int(raw.toolsTokens),
    messageTokens: int(raw.messageTokens),
  }
}

/** 把四个投影原始值整理成接口响应里的四块；缺哪块就是 null。 */
export function buildSessionStats(values) {
  const v = values && typeof values === 'object' ? values : {}
  return {
    stats: pickStats(v.sessionStats),
    usage: pickUsage(v.tokenUsage),
    context: pickContext(v.contextPressure),
    breakdown: pickBreakdown(v.contextBreakdown),
  }
}

function emptySessionStats() {
  return { stats: null, usage: null, context: null, breakdown: null }
}

/**
 * 读取某个会话的官方投影并整理。服务不可用时如实返回 `{ ok:false, reason:'unavailable' }`；
 * 服务在但这条会话此刻读不到（刚建还没落盘、不在内存里、日志损坏）就返回空四块，
 * 让客户端显示「暂无会话统计」并在下一个事件到来时再试，不把客户端打成永久不支持。
 */
export async function readSessionStats({ projections, sessions, query, sessionId } = {}) {
  const id = typeof sessionId === 'string' ? sessionId.trim() : ''
  if (!id) return { ok: false, reason: 'bad-request' }

  const canLive = typeof projections?.getProjections === 'function'
    || typeof projections?.snapshot === 'function'
  const canObserve = typeof query?.observeSession === 'function'
  if (!canLive && !canObserve) return { ok: false, reason: 'unavailable' }

  let values = null

  // 活会话：优先只算这四个投影。
  const live = sessions?.get?.(id)
  if (live !== undefined && live !== null && canLive) {
    try {
      const read = typeof projections.getProjections === 'function'
        ? projections.getProjections(live, SESSION_STATS_KEYS)
        : projections.snapshot(live, SESSION_STATS_KEYS)
      values = read?.values ?? null
    } catch {
      values = null
    }
  }

  // 旧会话或活会话没读到：走一次完整观察（带缓存；用完就释放租约）。
  if ((!values || Object.keys(values).length === 0) && canObserve) {
    let observation = null
    try {
      observation = await query.observeSession(id, { projectionMode: 'all' })
      values = observation?.projections?.values ?? null
      const result = buildSessionStats(values)
      return { ok: true, sessionId: id, ...result }
    } catch {
      // 读不到就空着，不报错——手机上少一行数字，好过弹一个错误。
    } finally {
      try {
        observation?.dispose?.()
      } catch {
        // 释放租约失败不影响这次响应。
      }
    }
  }

  if (!values || Object.keys(values).length === 0) {
    return { ok: true, sessionId: id, ...emptySessionStats() }
  }
  return { ok: true, sessionId: id, ...buildSessionStats(values) }
}