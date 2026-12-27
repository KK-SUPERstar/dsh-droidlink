import test from 'node:test'
import assert from 'node:assert/strict'
import { locateModelLimit, publicModelLimit, buildLimitOps } from '../lib/model-limits.js'

// 用户这台机器的设置快照形状：自定义提供商 teleai 在 llm-pi-ai，账号模型在 llm-deepseek-account。
function sampleDescriptors() {
  return [
    {
      ns: 'llm-pi-ai', revision: 4,
      value: {
        providers: {
          teleai: {
            api: 'openai-completions', baseURL: 'https://example.invalid/v1', apiKeyEnv: 'TELEAI_API_KEY',
            defaultContextWindow: 1000000, defaultMaxTokens: 128000,
            models: [{ id: 'xing4.1-preview', name: 'Xing 4.1 Preview' }]
          },
          empty: { api: 'openai-completions', models: [{ id: 'other' }] }
        }
      }
    },
    {
      ns: 'llm-deepseek-account', revision: 9,
      value: { modelOverrides: { 'deepseek-v4-pro': { contextWindow: 256000 } } }
    },
    {
      ns: 'llm-deepseek', revision: 2,
      value: { defaultContextWindow: 128000, defaultMaxTokens: 8192, models: [{ id: 'deepseek-chat', maxTokens: 4096 }] }
    }
  ]
}

test('定位自定义提供商（pi-ai）的模型：读当前值 + 默认值，路径是 providers.<p>.models[i]', () => {
  const loc = locateModelLimit(sampleDescriptors(), 'teleai', 'xing4.1-preview')
  assert.ok(loc)
  assert.equal(loc.kind, 'pi-ai-models')
  assert.equal(loc.ns, 'llm-pi-ai')
  assert.equal(loc.revision, 4)
  assert.deepEqual(loc.path, ['providers', 'teleai', 'models', '0'])
  assert.equal(loc.contextWindow, null) // 没配就是 null，界面显示默认值而不是假装配过
  assert.equal(loc.maxTokens, null)
  assert.equal(loc.defaultContextWindow, 1000000)
  assert.equal(loc.defaultMaxTokens, 128000)
  const view = publicModelLimit(loc, 'teleai', 'xing4.1-preview')
  assert.equal(view.editable, true)
  assert.equal(view.contextWindow, null)
})

test('定位 DeepSeek 账号模型：路径是 modelOverrides.<id>，只认该模型的覆盖', () => {
  const loc = locateModelLimit(sampleDescriptors(), 'deepseek-account', 'deepseek-v4-pro')
  assert.ok(loc)
  assert.equal(loc.kind, 'deepseek-account-overrides')
  assert.equal(loc.ns, 'llm-deepseek-account')
  assert.deepEqual(loc.path, ['modelOverrides', 'deepseek-v4-pro'])
  assert.equal(loc.contextWindow, 256000)
  assert.equal(loc.maxTokens, null)

  // 没有覆盖的模型也能写（空白覆盖），不是「不可编辑」。
  const empty = locateModelLimit(sampleDescriptors(), 'deepseek-account', 'deepseek-flash')
  assert.ok(empty)
  assert.equal(empty.contextWindow, null)
  assert.equal(empty.maxTokens, null)
})

test('列表里没有的模型 / 不存在的提供商 → null（界面据此说不支持，不乱写）', () => {
  assert.equal(locateModelLimit(sampleDescriptors(), 'teleai', 'no-such-model'), null)
  assert.equal(locateModelLimit(sampleDescriptors(), 'nope', 'x'), null)
  assert.equal(locateModelLimit([], 'teleai', 'xing4.1-preview'), null)
  assert.equal(locateModelLimit(sampleDescriptors(), '', 'x'), null)
})

test('pi-ai 改长度：set 正整数字段；null → unset 回默认；值没变不产生 op', () => {
  const loc = locateModelLimit(sampleDescriptors(), 'teleai', 'xing4.1-preview')
  const set = buildLimitOps(loc, { contextWindow: 256000, maxTokens: 64000 })
  assert.equal(set.ok, true)
  assert.deepEqual(set.ops, [
    { op: 'set', path: ['providers', 'teleai', 'models', '0', 'contextWindow'], value: 256000 },
    { op: 'set', path: ['providers', 'teleai', 'models', '0', 'maxTokens'], value: 64000 }
  ])

  const same = buildLimitOps({ ...loc, contextWindow: 256000 }, { contextWindow: 256000 })
  assert.equal(same.ok, true)
  assert.deepEqual(same.ops, [])

  const reset = buildLimitOps({ ...loc, contextWindow: 256000, maxTokens: 64000 }, { contextWindow: null })
  assert.equal(reset.ok, true)
  assert.deepEqual(reset.ops, [
    { op: 'unset', path: ['providers', 'teleai', 'models', '0', 'contextWindow'] }
  ])
})

test('账号覆盖改长度：同时恢复默认时整条覆盖删掉，不留空壳', () => {
  const loc = locateModelLimit(sampleDescriptors(), 'deepseek-account', 'deepseek-v4-pro')
  const reset = buildLimitOps({ ...loc, contextWindow: 256000, maxTokens: null }, { contextWindow: null })
  assert.equal(reset.ok, true)
  assert.deepEqual(reset.ops, [{ op: 'unset', path: ['modelOverrides', 'deepseek-v4-pro'] }])

  const set = buildLimitOps(loc, { maxTokens: 32000 })
  assert.equal(set.ok, true)
  assert.deepEqual(set.ops, [{ op: 'set', path: ['modelOverrides', 'deepseek-v4-pro', 'maxTokens'], value: 32000 }])
})

test('非法长度被拒绝：0、负数、小数、字符串、过大都不写进配置', () => {
  const loc = locateModelLimit(sampleDescriptors(), 'teleai', 'xing4.1-preview')
  for (const bad of [0, -1, 1.5, '128000', NaN]) {
    const r = buildLimitOps(loc, { contextWindow: bad })
    assert.equal(r.ok, false, String(bad))
    assert.match(r.error, /正整数/)
  }
  const tooBig = buildLimitOps(loc, { maxTokens: 100000001 })
  assert.equal(tooBig.ok, false)
  assert.match(tooBig.error, /太大/)
  const none = buildLimitOps(loc, {})
  assert.equal(none.ok, false)
})
