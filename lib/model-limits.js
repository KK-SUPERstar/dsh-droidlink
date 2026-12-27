/**
 * 模型长度设置（上下文窗口 contextWindow / 最大输出 token 数 maxTokens）。
 *
 * 这两项不是会话级选择，而是「模型目录」里的配置，官方 DSH 在
 * 设置 → 模型 → 模型选项 里也是改这两项（存储形态随提供商不同）：
 *
 *   · 自定义提供商（llm-pi-ai）：`providers.<provider>.models[i].contextWindow / maxTokens`，
 *     没写时回落到该提供商的 `defaultContextWindow / defaultMaxTokens`；
 *     走内置目录（没有 models 列表）的路由写在 `providers.<provider>.modelOverrides.<id>`。
 *   · DeepSeek 账号（llm-deepseek-account）：`modelOverrides.<modelId>.contextWindow / maxTokens`。
 *   · DeepSeek 官方 API Key 路由（llm-deepseek）：`models[i].contextWindow / maxTokens`。
 *
 * 本模块只做两件事：从 `settings.describe()` 的快照里定位到那个模型；
 * 把「要改成什么」变成 `settings.mutate` 能吃的路径操作。不直接碰磁盘、不改文件。
 */

const FIELD_LABEL = { contextWindow: '上下文窗口', maxTokens: '最大输出 token 数' }
const MAX_LIMIT = 100000000 // 1 亿 token，够大了；再大只可能是填错了

function isObj(v) {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function posInt(v) {
  return typeof v === 'number' && Number.isInteger(v) && v > 0 ? v : null
}

/** 定位结果对外的口径：只暴露可读的当前值与默认值。 */
export function publicModelLimit(loc, provider, model) {
  if (!loc) {
    return {
      provider, model, editable: false, source: null,
      contextWindow: null, maxTokens: null,
      defaultContextWindow: null, defaultMaxTokens: null,
    }
  }
  return {
    provider, model,
    editable: loc.editable !== false,
    source: loc.kind,
    contextWindow: posInt(loc.contextWindow),
    maxTokens: posInt(loc.maxTokens),
    defaultContextWindow: posInt(loc.defaultContextWindow),
    defaultMaxTokens: posInt(loc.defaultMaxTokens),
  }
}

/**
 * 在 `settings.describe()` 的快照里找到 provider/model 对应的那一格。
 * 找不到返回 null（界面据此说「这个模型不支持在这里调长度」，而不是瞎写一个位置）。
 */
export function locateModelLimit(descriptors, provider, model) {
  if (!Array.isArray(descriptors) || typeof provider !== 'string' || !provider) return null
  if (typeof model !== 'string' || !model) return null

  // 1) 自定义提供商（pi-ai）：一个命名空间里按 provider 分块。
  const piAi = descriptors.find((d) => isObj(d?.value?.providers) && isObj(d.value.providers[provider]))
  if (piAi) {
    const p = piAi.value.providers[provider]
    const models = Array.isArray(p.models) ? p.models : []
    const idx = models.findIndex((m) => m && m.id === model)
    const defaults = {
      defaultContextWindow: posInt(p.defaultContextWindow),
      defaultMaxTokens: posInt(p.defaultMaxTokens),
    }
    if (idx >= 0) {
      const entry = isObj(models[idx]) ? models[idx] : {}
      return {
        kind: 'pi-ai-models',
        ns: piAi.ns,
        revision: piAi.revision,
        // 模型条目所在的父路径；字段追加在末尾
        path: ['providers', provider, 'models', String(idx)],
        contextWindow: posInt(entry.contextWindow),
        maxTokens: posInt(entry.maxTokens),
        ...defaults,
        editable: true,
      }
    }
    // 没有 models 列表（内置目录路由）：覆盖写在 modelOverrides.<id>。
    if (models.length === 0) {
      const ov = isObj(p.modelOverrides) && isObj(p.modelOverrides[model]) ? p.modelOverrides[model] : {}
      return {
        kind: 'pi-ai-overrides',
        ns: piAi.ns,
        revision: piAi.revision,
        path: ['providers', provider, 'modelOverrides', model],
        contextWindow: posInt(ov.contextWindow),
        maxTokens: posInt(ov.maxTokens),
        ...defaults,
        editable: true,
      }
    }
    // 这个提供商显式列了模型，但列表里没有它 —— 不是能改的模型。
    return null
  }

  // 2) DeepSeek 账号路由：每个账号模型可单独覆盖。只认它自己的 provider id，
  //    不能因为「配置里有 modelOverrides」就把别的提供商的同名模型也挂上去。
  const isAccountProvider = provider === 'deepseek-account'
  const account = isAccountProvider
    ? descriptors.find(
      (d) => d?.ns === 'llm-deepseek-account'
        || (typeof d?.ns === 'string' && d.ns.includes('deepseek-account') && isObj(d?.schema))
        || (isObj(d?.value) && isObj(d.value.modelOverrides)),
    )
    : null
  if (account) {
    const overrides = isObj(account.value?.modelOverrides) ? account.value.modelOverrides : {}
    const ov = isObj(overrides[model]) ? overrides[model] : {}
    return {
      kind: 'deepseek-account-overrides',
      ns: account.ns,
      revision: account.revision,
      path: ['modelOverrides', model],
      contextWindow: posInt(ov.contextWindow),
      maxTokens: posInt(ov.maxTokens),
      defaultContextWindow: null,
      defaultMaxTokens: null,
      editable: true,
    }
  }

  // 3) DeepSeek 官方 API Key 路由：models 列表里的条目。
  const isOfficialProvider = provider === 'deepseek-official' || provider === 'deepseek'
  const official = isOfficialProvider
    ? descriptors.find((d) => d?.ns === 'llm-deepseek' && Array.isArray(d?.value?.models))
    : null
  if (official) {
    const idx = official.value.models.findIndex((m) => m && m.id === model)
    if (idx >= 0) {
      const entry = isObj(official.value.models[idx]) ? official.value.models[idx] : {}
      return {
        kind: 'deepseek-models',
        ns: official.ns,
        revision: official.revision,
        path: ['models', String(idx)],
        contextWindow: posInt(entry.contextWindow),
        maxTokens: posInt(entry.maxTokens),
        defaultContextWindow: posInt(official.value.defaultContextWindow),
        defaultMaxTokens: posInt(official.value.defaultMaxTokens),
        editable: true,
      }
    }
  }

  return null
}

/**
 * 把手机传来的改动整理成 settings.mutate 的 ops。
 *
 * patch 里只出现「这次要改的字段」：数值 = 设成这个数；null = 恢复默认（删掉覆盖，回落到提供商默认）。
 * 没出现的字段不动。校验不过返回 `{ ok:false, error }`，不把非法值写进配置。
 */
export function buildLimitOps(loc, patch) {
  if (!loc || loc.editable === false) {
    return { ok: false, error: '这个模型的提供商没有开放长度设置。' }
  }
  const input = isObj(patch) ? patch : {}
  const want = {}
  for (const field of ['contextWindow', 'maxTokens']) {
    if (!Object.prototype.hasOwnProperty.call(input, field)) continue
    const raw = input[field]
    if (raw === null) {
      want[field] = null
      continue
    }
    if (typeof raw !== 'number' || !Number.isInteger(raw) || raw <= 0) {
      return { ok: false, error: `${FIELD_LABEL[field]}要填正整数 token 数，比如 128K 或 131072。` }
    }
    if (raw > MAX_LIMIT) {
      return { ok: false, error: `${FIELD_LABEL[field]}太大了，最多 ${MAX_LIMIT}。` }
    }
    want[field] = raw
  }
  if (Object.keys(want).length === 0) {
    return { ok: false, error: '要改哪一项？contextWindow / maxTokens 至少带一个。' }
  }

  const current = {
    contextWindow: posInt(loc.contextWindow),
    maxTokens: posInt(loc.maxTokens),
  }
  const next = {
    contextWindow: Object.prototype.hasOwnProperty.call(want, 'contextWindow') ? want.contextWindow : current.contextWindow,
    maxTokens: Object.prototype.hasOwnProperty.call(want, 'maxTokens') ? want.maxTokens : current.maxTokens,
  }
  const overrideKind = loc.kind === 'deepseek-account-overrides' || loc.kind === 'pi-ai-overrides'
  const ops = []

  if (overrideKind) {
    // 覆盖条目整块为空时把这条覆盖本身删掉，不留 `modelOverrides: { xxx: {} }` 这种空壳。
    if (next.contextWindow === null && next.maxTokens === null) {
      if (current.contextWindow !== null || current.maxTokens !== null) {
        ops.push({ op: 'unset', path: [...loc.path] })
      }
      return { ok: true, ops, next: { contextWindow: null, maxTokens: null } }
    }
    for (const field of ['contextWindow', 'maxTokens']) {
      if (!Object.prototype.hasOwnProperty.call(want, field)) continue
      const value = want[field]
      if (value === current[field]) continue
      ops.push(value === null
        ? { op: 'unset', path: [...loc.path, field] }
        : { op: 'set', path: [...loc.path, field], value })
    }
    return { ok: true, ops, next }
  }

  for (const field of ['contextWindow', 'maxTokens']) {
    if (!Object.prototype.hasOwnProperty.call(want, field)) continue
    const value = want[field]
    if (value === current[field]) continue
    ops.push(value === null
      ? { op: 'unset', path: [...loc.path, field] }
      : { op: 'set', path: [...loc.path, field], value })
  }
  return { ok: true, ops, next }
}