/**
 * 配对 grant 的**账本**：签发、短码、兑换、以及「这枚码已经签给谁了」。
 *
 * ## 为什么从 index.js 里抽出来
 *
 * 2026-12-28 渗透测试 F5 之前，这套逻辑埋在插件主文件的一个闭包里，**测试碰不到**。
 * 结果是一条写着「一次消费」、实际却是「有效期内任何来源都能反复兑、每兑一次签一张
 * 新设备凭据」的实现活了将近一个月，直到有人拿真 grant 打了两次才看出来。
 * 一个安全判据如果没法被测试直接钉住，它就只是注释。
 *
 * 抽出来的边界很干脆：**只碰内存和 crypto，不碰设备名册、不碰设置、不碰 HTTP**。
 * 设备凭据的签发在 server 那边（`devices.register`），签完把结果交回来存（attachDevice）。
 *
 * ## 现在的语义（"一次性"到底指什么）
 *
 * | 情形 | 结果 |
 * |---|---|
 * | 第一次兑换 | 通过，并把这枚码绑到「来源指纹 = IP + UA」 |
 * | 同一来源再兑（刷新/后退/重试/App 重进） | 通过，返回**同一张**凭据（`issued`），不新建设备 |
 * | 别的来源拿同一枚码来兑 | 拒（`reason:'other-source'`），并留审计日志 |
 * | 过期 / 同来源兑超上限 / 服务重启后内存没了 | 分别给 `expired` / `used` / `unknown` |
 *
 * 也就是说：**码只会给一台设备，且只给第一次那个来源**——这才是"泄露了也没用"。
 * 之前那句"用一次就作废"做不到这一点：它对同一来源反复放行，而对别的来源也放行。
 */

import { createHash, randomBytes } from 'node:crypto'

/** 「同一来源」的判据：IP + UA。缺哪一个都用固定占位符，免得两个空值被算成同一格。 */
export function sourceOf(ip, ua) {
  return `${String(ip || '').trim() || 'unknown'}|${String(ua || '').trim()}`
}

/** 短配对码的字母表：去掉 0/O/1/I，手抄不会认错。 */
export const PAIR_CODE_ALPHABET = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ'

/** 一枚 grant 对应的 6 位短码（由 grant 推导，不入库）。 */
export function pairCodeOf(grant) {
  const digest = createHash('sha256').update(String(grant)).digest()
  let code = ''
  for (let i = 0; i < 6; i += 1) code += PAIR_CODE_ALPHABET[digest[i] % PAIR_CODE_ALPHABET.length]
  return code
}

/**
 * 建一本 grant 账本。参数全给默认值，调用方只需要传 `token`。
 *
 * @param {object} opts
 * @param {string} opts.token        兑出来的那个令牌（与长期口令是同一个；这台电脑的口令）。
 * @param {number} [opts.ttlMs]      有效期，默认 30 分钟。
 * @param {number} [opts.maxGrants]  内存里最多留多少枚，默认 256。
 * @param {number} [opts.maxRedeems] 同一来源最多兑几次，默认 5。
 * @param {number} [opts.attemptLimit] 同一 IP 每分钟最多试几次，默认 10。
 * @param {number} [opts.retainUsedMs] 用过的码多留多久（好让"用过了"和"过期了"分得开），默认 10 分钟。
 * @param {(line:string)=>void} [opts.log] 审计日志出口，默认 console.log。
 * @param {() => number} [opts.now]  时间源（测试用）。
 */
export function createPairGrants({
  token,
  ttlMs = 30 * 60 * 1000,
  maxGrants = 256,
  maxRedeems = 5,
  attemptLimit = 10,
  retainUsedMs = 10 * 60 * 1000,
  log = (line) => console.log(line),
  now = () => Date.now(),
} = {}) {
  /** grant -> { token, expiresAt, e2ee, source?, redeemed?, usedAt?, issued? } */
  const grants = new Map()
  /** ip -> { start, count }：每分钟一窗。 */
  const attempts = new Map()

  function prune(at = now()) {
    for (const [key, value] of grants) {
      // 过期之后多留一会儿（不管用没用过）：这样"过期了"和"电脑上没有这枚码"
      // 在界面上分得开——前者让用户回电脑刷新，后者要说明"服务重启过、码不落盘"。
      // 原来只给用过的码多留 10 分钟，于是**从没用过、刚过期**的码被直接清掉，
      // 用户拿到的是一句"这台电脑上没有这枚码"，指向了错误的原因（2026-12-28 发现）。
      const keepUntil = value.expiresAt + retainUsedMs
      if (keepUntil <= at) grants.delete(key)
    }
    while (grants.size > maxGrants) grants.delete(grants.keys().next().value)
    while (attempts.size > 1024) attempts.delete(attempts.keys().next().value)
  }

  /**
   * 发一枚新码。`key` 是配对时那把 E2EE 根密钥（`{ keyId, rk }`），没有就传空。
   * 老码/浏览器那条路没有这把钥匙，所以允许 null。
   */
  function issue(key) {
    prune()
    const grant = randomBytes(32).toString('base64url')
    // 存字符串而不是 Buffer：名册里那个字段也是字符串，两头形状一致省一次转换。
    const e2ee = key && typeof key.keyId === 'string' && typeof key.rk === 'string'
      ? { keyId: key.keyId, rk: key.rk }
      : null
    grants.set(grant, { token, expiresAt: now() + ttlMs, e2ee })
    return grant
  }

  /** 按短码找回完整 grant（线性扫一遍；表最多 256 条）。 */
  function grantOfCode(code) {
    const want = String(code || '').toUpperCase()
    if (!/^[0-9A-Z]{6}$/.test(want)) return null
    for (const grant of grants.keys()) {
      if (pairCodeOf(grant) === want) return grant
    }
    return null
  }

  /**
   * 兑换。返回值里**不含任何凭据本体**，只有令牌和「这枚码之前签给谁了（issued）」。
   */
  function consume(grant, ip = 'unknown', ua = '') {
    const at = now()
    const ipKey = String(ip || 'unknown')
    let attempt = attempts.get(ipKey)
    if (!attempt || at - attempt.start >= 60_000) {
      attempt = { start: at, count: 0 }
      attempts.set(ipKey, attempt)
    }
    attempt.count += 1
    prune(at)
    if (attempt.count > attemptLimit) return { token: null, rateLimited: true }

    // 先按完整 grant 精确查；查不到再当短码解析一次。
    let id = typeof grant === 'string' ? grant : ''
    let entry = id ? grants.get(id) : undefined
    if (!entry && typeof grant === 'string' && /^[0-9A-Za-z]{6}$/.test(grant.trim())) {
      const resolved = grantOfCode(grant.trim())
      if (resolved) {
        id = resolved
        entry = grants.get(resolved)
      }
    }
    if (!entry) return { token: null, rateLimited: false, reason: 'unknown' }
    if (entry.expiresAt <= at) {
      entry.usedAt = entry.usedAt || at
      return { token: null, rateLimited: false, reason: 'expired' }
    }

    // ---- 来源绑定（F5 的修复点）-----------------------------------------
    // 必须排在 `entry.redeemed += 1` 之前：否则别人的尝试也会消耗配额，
    // 泄露者可以靠刷次数把这枚码烧掉（拒绝服务），而受害者只是"码坏了"。
    const src = sourceOf(ip, ua)
    if (!entry.source) entry.source = src
    if (entry.source !== src) {
      log(`[dsh-droidlink] 配对码被其他来源尝试，已拒绝：${String(id).slice(0, 8)}… 来自 ${ip}，UA=${String(ua || '').slice(0, 60)}`)
      return { token: null, rateLimited: false, reason: 'other-source' }
    }

    entry.redeemed = (entry.redeemed || 0) + 1
    entry.usedAt = at
    // 谁兑的：只记码的前 8 位、来源 IP 和浏览器标识（不记整枚码，也不记令牌）。
    log(`[dsh-droidlink] 配对码已兑换：${String(id).slice(0, 8)}… 第 ${entry.redeemed} 次，来自 ${ip}，UA=${String(ua || '').slice(0, 60)}`)
    if (entry.redeemed > maxRedeems) {
      return { token: null, rateLimited: false, reason: 'used' }
    }
    return {
      token: entry.token,
      rateLimited: false,
      reason: null,
      e2ee: entry.e2ee ?? null,
      // 第一次兑换时由 attachDevice 记下；同来源再兑时原样返回，调用方**不要**再登记新设备。
      issued: entry.issued ?? null,
      // 解析后的完整 grant：调用方拿它回写 issued（短码那条路会改写 grant 本身）。
      grantId: id,
    }
  }

  /**
   * 记下这枚码第一次签出去的设备凭据。
   *
   * 存在 grant 自己身上而不是第二张表：两者寿命本来就该一致（码一清掉，
   * 那条记录也没人能再兑，留着只是垃圾），清理只走 `prune` 一条路径。
   *
   * 只存必要的四项，**不存整条 credential 字符串**——客户端自己按 `id.密钥` 拼，
   * 这边多存一份只是多一个能泄露的副本。
   */
  function attachDevice(grantId, issued) {
    const entry = grants.get(String(grantId || ''))
    if (!entry || !issued || typeof issued !== 'object') return
    entry.issued = {
      deviceId: String(issued.deviceId || ''),
      deviceSecret: String(issued.deviceSecret || ''),
      keyId: issued.keyId ?? null,
      keyFp: issued.keyFp ?? null,
    }
  }

  return {
    issue,
    codeOf: pairCodeOf,
    grantOfCode,
    consume,
    attachDevice,
    /** 给测试用：现在账上有几枚。 */
    size: () => grants.size,
  }
}
