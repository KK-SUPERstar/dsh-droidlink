import test from 'node:test'
import assert from 'node:assert/strict'
import { buildSessionStats, readSessionStats, SESSION_STATS_KEYS } from '../lib/session-stats.js'

const RAW_VALUES = {
  sessionStats: {
    turns: 21, steps: 425, llmMs: 2196000, toolMs: 3458000,
    ttftMs: 1020, ttftSteps: 425, decodeMs: 1199000, decodeTokens: 205862,
  },
  tokenUsage: {
    uncachedInputTokens: 1563346, outputTokens: 205862,
    cacheReadTokens: 87240192, cacheWriteTokens: 0,
  },
  contextPressure: { pressureTokens: 341000, projectedTokens: 342000, contextWindow: 1000000 },
  contextBreakdown: { systemTokens: 5900, toolsTokens: 14800, messageTokens: 354000 },
}

test('整理四个官方投影：口径与桌面 StatsPills / ContextMeter 一致', () => {
  assert.deepEqual(buildSessionStats(RAW_VALUES), {
    stats: RAW_VALUES.sessionStats,
    usage: RAW_VALUES.tokenUsage,
    context: { used: 342000, window: 1000000 },
    breakdown: RAW_VALUES.contextBreakdown,
  })
})

test('上下文优先 projectedTokens，没有才用 pressureTokens；缺窗口或窗口非法就 null', () => {
  assert.deepEqual(
    buildSessionStats({ contextPressure: { projectedTokens: 0, pressureTokens: 99, contextWindow: 4096 } }).context,
    { used: 0, window: 4096 },
  )
  assert.deepEqual(
    buildSessionStats({ contextPressure: { pressureTokens: 123, contextWindow: 4096 } }).context,
    { used: 123, window: 4096 },
  )
  assert.equal(buildSessionStats({ contextPressure: { pressureTokens: 123 } }).context, null)
  assert.equal(buildSessionStats({ contextPressure: { pressureTokens: 123, contextWindow: 0 } }).context, null)
  assert.equal(buildSessionStats(null).stats, null)
})

test('活会话：只用四个 key 读 getProjections，不走完整观察', async () => {
  const live = { id: 's1' }
  const calls = []
  let observed = false
  const result = await readSessionStats({
    projections: {
      getProjections(session, keys) {
        calls.push({ session, keys })
        return { values: RAW_VALUES }
      },
    },
    sessions: { get: (id) => (id === 's1' ? live : undefined) },
    query: { observeSession: async () => { observed = true } },
    sessionId: 's1',
  })
  assert.equal(result.ok, true)
  assert.equal(result.sessionId, 's1')
  assert.equal(result.context.used, 342000)
  assert.equal(result.usage.cacheReadTokens, 87240192)
  assert.equal(observed, false)
  assert.deepEqual(calls, [{ session: live, keys: SESSION_STATS_KEYS }])
})

test('旧会话：走 observeSession 并释放租约；读不到回空四块不报错', async () => {
  let disposed = 0
  const result = await readSessionStats({
    projections: { getProjections: () => ({ values: {} }) },
    sessions: { get: () => undefined },
    query: {
      observeSession: async (id, options) => {
        assert.equal(id, 'old-1')
        assert.deepEqual(options, { projectionMode: 'all' })
        return { projections: { values: RAW_VALUES }, dispose: () => { disposed += 1 } }
      },
    },
    sessionId: 'old-1',
  })
  assert.equal(result.ok, true)
  assert.equal(result.stats.steps, 425)
  assert.equal(disposed, 1)

  const empty = await readSessionStats({
    projections: { getProjections: () => ({ values: {} }) },
    sessions: { get: () => undefined },
    query: {
      observeSession: async () => {
        throw new Error('not found')
      },
    },
    sessionId: 'missing',
  })
  assert.deepEqual(empty, {
    ok: true, sessionId: 'missing', stats: null, usage: null, context: null, breakdown: null,
  })
})

test('服务不在如实 unavailable；空 sessionId 是 bad-request', async () => {
  assert.deepEqual(await readSessionStats({ sessionId: 's1' }), { ok: false, reason: 'unavailable' })
  assert.deepEqual(await readSessionStats({ projections: {}, sessionId: '  ' }), { ok: false, reason: 'bad-request' })
})