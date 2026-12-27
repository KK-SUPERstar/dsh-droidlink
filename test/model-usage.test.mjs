import test from 'node:test'
import assert from 'node:assert/strict'
import { summarizeUsageEvents, mergeUsageInto, sortUsageRows, emptyUsageRow } from '../lib/model-usage.js'

test('按 assistant/message 的 source 归因：中途切模型分开算，缓存与输出全计入总量', () => {
  const events = [
    { type: 'request/header', time: 100, data: { header: { config: { provider: 'teleai', model: 'xing4.1-preview' } } } },
    {
      type: 'assistant/message', time: 200,
      data: {
        message: { source: { provider: 'teleai', model: 'xing4.1-preview' } },
        usage: { inputTokens: 60, outputTokens: 154, totalTokens: 470, cacheReadTokens: 256, cacheWriteTokens: 0 },
      },
    },
    {
      type: 'assistant/message', time: 300,
      data: {
        message: { source: { provider: 'deepseek-account', model: 'deepseek-v4-pro' } },
        usage: { inputTokens: 1000, outputTokens: 200, cacheReadTokens: 4000, cacheWriteTokens: 100 },
      },
    },
    // reasoning 已包含在 output 里，不另加；没有 usage 的事件跳过。
    { type: 'assistant/message', time: 350, data: { message: { source: { provider: 'teleai', model: 'xing4.1-preview' } }, usage: { inputTokens: 10, outputTokens: 5, reasoningTokens: 999 } } },
    { type: 'assistant/message', time: 360, data: { message: { source: { provider: 'teleai', model: 'xing4.1-preview' } } } },
  ]
  const rows = summarizeUsageEvents(events)
  assert.equal(rows.length, 2)
  const tele = rows.find((r) => r.model === 'xing4.1-preview')
  assert.equal(tele.calls, 2)
  assert.equal(tele.inputTokens, 70)
  assert.equal(tele.outputTokens, 159)
  assert.equal(tele.cacheReadTokens, 256)
  assert.equal(tele.totalTokens, 470 + 15, 'total = 未缓存输入 + 输出 + 缓存读 + 缓存写，reasoning 不重复加')
  assert.equal(tele.firstUsedAt, 200)
  assert.equal(tele.lastUsedAt, 350)

  const ds = rows.find((r) => r.model === 'deepseek-v4-pro')
  assert.equal(ds.calls, 1)
  assert.equal(ds.totalTokens, 5300)
})

test('source 缺字段时退回最近一次 request/header，不把用量丢到未知模型', () => {
  const rows = summarizeUsageEvents([
    { type: 'request/header', time: 1, data: { header: { config: { provider: 'teleai', model: 'old-model' } } } },
    { type: 'assistant/message', time: 2, data: { usage: { inputTokens: 10, outputTokens: 5 } } },
    { type: 'request/header', time: 3, data: { header: { config: { provider: 'teleai', model: 'new-model' } } } },
    { type: 'assistant/message', time: 4, data: { message: { source: { provider: 'teleai' } }, usage: { inputTokens: 7, outputTokens: 3 } } },
  ])
  assert.deepEqual(rows.map((r) => [r.model, r.calls, r.totalTokens]).sort(), [
    ['new-model', 1, 10],
    ['old-model', 1, 15],
  ])
})

test('只有 totalTokens 没有细分时退回 totalTokens；空/坏事件返回空数组', () => {
  const rows = summarizeUsageEvents([
    { type: 'assistant/message', time: 9, data: { message: { source: { provider: 'p', model: 'm' } }, usage: { totalTokens: 123 } } },
  ])
  assert.equal(rows.length, 1)
  assert.equal(rows[0].totalTokens, 123)
  assert.equal(rows[0].calls, 1)
  assert.deepEqual(summarizeUsageEvents([]), [])
  assert.deepEqual(summarizeUsageEvents(null), [])
  assert.deepEqual(summarizeUsageEvents([{ type: 'assistant/message', data: { message: { source: { provider: 'p', model: 'm' } }, usage: {} } }]).map((r) => r.totalTokens), [0])
})

test('多会话合并：同模型累加次数/token，首末时间取并集；空行不凭空生成', () => {
  const agg = new Map()
  mergeUsageInto(agg, summarizeUsageEvents([
    { type: 'assistant/message', time: 100, data: { message: { source: { provider: 'p', model: 'm' } }, usage: { inputTokens: 1, outputTokens: 2 } } },
  ]))
  mergeUsageInto(agg, summarizeUsageEvents([
    { type: 'assistant/message', time: 50, data: { message: { source: { provider: 'p', model: 'm' } }, usage: { inputTokens: 3, outputTokens: 4 } } },
    { type: 'assistant/message', time: 300, data: { message: { source: { provider: 'p', model: 'm' } }, usage: { inputTokens: 5, outputTokens: 6 } } },
  ]))
  const row = agg.get('p\u0000m')
  assert.equal(row.calls, 3)
  assert.equal(row.totalTokens, 21)
  assert.equal(row.firstUsedAt, 50)
  assert.equal(row.lastUsedAt, 300)
})

test('排序：总 token → 调用次数 → 最近使用；空行工厂形状完整', () => {
  const rows = [
    { ...emptyUsageRow('p', 'a'), totalTokens: 10, calls: 1, lastUsedAt: 100 },
    { ...emptyUsageRow('p', 'b'), totalTokens: 50, calls: 1, lastUsedAt: 1 },
    { ...emptyUsageRow('p', 'c'), totalTokens: 10, calls: 3, lastUsedAt: 1 },
    { ...emptyUsageRow('p', 'd'), totalTokens: 10, calls: 1, lastUsedAt: 300 },
  ]
  assert.deepEqual(sortUsageRows(rows).map((r) => r.model), ['b', 'c', 'd', 'a'])
  const z = emptyUsageRow('p', 'x')
  assert.equal(z.calls, 0)
  assert.equal(z.totalTokens, 0)
  assert.equal(z.firstUsedAt, null)
})
