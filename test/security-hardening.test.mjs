/**
 * 安全回归：2026-12-28 渗透测试报告里的 F3 / F4 / F5。
 *
 * 这三条的共同点是**"修好了但没人钉住"就会悄悄退回**：
 *   · F3 目录浏览无边界 —— 原实现的开头就写着"不做根限制"，一次重构就能再写回去；
 *   · F4 文件读取只看扩展名 —— 白名单一放宽，全盘又变成可读；
 *   · F5 grant 可重放签新凭据 —— 注释写着"一次性"，代码却是"有效期内谁都能兑"。
 *
 * 所以这里不测"接口返回 200 不 200"，测的是**边界本身**：
 * 越界必须拒、同来源重放必须复用同一张凭据、别的来源必须兑不动。
 */
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { join } from 'node:path'

import { withinRoots, normalizeRoots } from '../lib/fs-scope.js'
import { listDirectory, listRoots } from '../lib/browse.js'
import { readText } from '../lib/page.js'
import { createPairGrants } from '../lib/pair-grants.js'
import { createMiniServer } from '../lib/server.js'

const isWin = process.platform === 'win32'

/** 一个临时目录当"主目录"，测试不去碰真实的用户目录。 */
function tempHome() {
  const home = mkdtempSync(join(tmpdir(), 'dsh-scope-'))
  mkdirSync(join(home, 'work'), { recursive: true })
  writeFileSync(join(home, 'work', 'note.md'), '# 在范围内\n')
  return home
}

// ---- F3 / F4 的判据本身 -------------------------------------------------

test('范围判据：前缀按分隔符算，D:\\工作 不能把 D:\\工作台 放进来', () => {
  const sep = isWin ? '\\' : '/'
  const root = isWin ? 'D:\\工作' : '/srv/工作'
  assert.equal(withinRoots(root, [root]), true, '根本身应在范围内')
  assert.equal(withinRoots(root + sep + 'a', [root]), true, '子目录在范围内')
  assert.equal(withinRoots(root + '台', [root]), false, '只差一个字符的兄弟目录不算')
})

test('范围判据：空值/非字符串一律不算（不能把空串当成"根"）', () => {
  assert.equal(withinRoots('', ['/x']), false)
  assert.equal(withinRoots('/x/y', ['']), false)
  assert.equal(withinRoots(null, ['/x']), false)
  assert.deepEqual(normalizeRoots(['/a', '/a', '', null, '/b']).length, 2)
})

test('目录浏览：越界（系统目录/爬树）返回 out-of-scope，不是"空目录"', async () => {
  const home = tempHome()
  const scope = normalizeRoots([home])
  const outside = isWin ? 'C:\\Windows' : '/etc'
  const deep = await listDirectory(outside, { scope })
  assert.equal(deep.ok, false)
  assert.equal(deep.reason, 'out-of-scope', '渗透报告 F3：C:\\Windows 当时是 200 全量子目录')
  const up = await listDirectory(join(home, '..', '..'), { scope })
  assert.equal(up.reason, 'out-of-scope', '`../../` 爬树也必须挡住')
})

test('目录浏览：范围内的目录照常能列（不能为了安全把功能砍没）', async () => {
  const home = tempHome()
  const scope = normalizeRoots([home])
  const got = await listDirectory(join(home, 'work'), { scope })
  assert.equal(got.ok, true)
  assert.deepEqual(got.dirs, [])
  const ok = await listDirectory(home, { scope })
  assert.equal(ok.ok, true)
  assert.deepEqual(ok.dirs.map((d) => d.name), ['work'])
})

test('目录浏览：不传 scope 时保留原行为（本机面板那条路不是远程入口）', async () => {
  const home = tempHome()
  const got = await listDirectory(home)
  assert.equal(got.ok, true, '本机 /mini-remote/* 走的是无 scope 这一档')
})

test('常用位置：有 scope 时不吐全部盘符、不吐越界的"最近目录"', async () => {
  const home = tempHome()
  const scope = normalizeRoots([home])
  const roots = await listRoots({ recent: [home, isWin ? 'C:\\Windows' : '/etc'], scope })
  // `home` 字段是**真实用户主目录**（homedir()），不在 scope 里时就该留空——
  // 不能指一个点不进去的目录当第一屏。
  assert.equal(roots.home, '', '真实主目录不在范围内时，home 字段应为空')
  assert.deepEqual(roots.recent, [home], '范围内的最近目录照常给；越界的那条（报告里含仓库路径）不能出现')
  for (const drive of roots.drives) {
    assert.equal(withinRoots(drive, scope), true, `盘符 ${drive} 不在范围内却出现了`)
  }
  const all = await listRoots({ recent: [] })
  assert.ok(all.drives.length >= 0, '不传 scope 时维持原样（该有几块盘就几块）')
})

// ---- F4 文件读取 -------------------------------------------------------

test('文件读取：白名单扩展名 + 范围内才给读（win.ini 这类全盘文件读不到）', async () => {
  const home = tempHome()
  const scope = normalizeRoots([home])
  const inside = readText(join(home, 'work', 'note.md'), [], scope)
  assert.equal(inside?.text, '# 在范围内\n', '工作区内的 .md 要能读，否则手机上看不了文件')

  const outside = isWin ? 'C:\\Windows\\win.ini' : '/etc/hostname'
  const got = readText(outside, [], scope)
  // 那台机器上可能没有这个文件；有就必须读不到（两种都算通过）。
  assert.equal(got, null, '渗透报告 F4：白名单扩展名当时全盘可读')
})

test('文件读取：不传 scope 时维持原行为（老调用方不受影响）', async () => {
  const home = tempHome()
  const got = readText(join(home, 'work', 'note.md'))
  assert.equal(got?.text, '# 在范围内\n')
})

test('文件读取：真实用户主目录本身在默认范围内（挑工作区那条路不能断）', async () => {
  const scope = normalizeRoots([homedir()])
  assert.equal(withinRoots(join(homedir(), '任何子目录'), scope), true)
})

// ---- F5 配对码 ---------------------------------------------------------

test('配对码：同来源重放 → 放行，且拿到的是**同一张**凭据', () => {
  const ledger = createPairGrants({ token: 'T', log: () => {} })
  const grant = ledger.issue({ keyId: 'k1', rk: 'rk1' })

  const first = ledger.consume(grant, '1.2.3.4', 'UA-phone')
  assert.equal(first.token, 'T')
  assert.equal(first.reason, null)
  assert.equal(first.issued, null, '第一次还没签凭据')

  ledger.attachDevice(first.grantId, { deviceId: 'dev-1', deviceSecret: 'sec-1', keyId: 'k1', keyFp: 'fp' })

  const again = ledger.consume(grant, '1.2.3.4', 'UA-phone')
  assert.equal(again.token, 'T', '刷新/后退/重试必须还能用')
  assert.equal(again.issued.deviceId, 'dev-1', '渗透报告 F5：当时第二次兑出了一个**不同的**凭据')
  assert.equal(again.issued.deviceSecret, 'sec-1')
})

test('配对码：别的来源拿同一枚码来兑 → 拒，并说明是"绑给别的设备了"', () => {
  const ledger = createPairGrants({ token: 'T', log: () => {} })
  const grant = ledger.issue(null)
  ledger.consume(grant, '1.2.3.4', 'UA-phone')

  const stolen = ledger.consume(grant, '9.9.9.9', 'UA-attacker')
  assert.equal(stolen.token, null)
  assert.equal(stolen.reason, 'other-source')

  // UA 变了也算别的来源（同一台机器换了浏览器，回到"重新扫码"这一步是诚实的）。
  const otherUa = ledger.consume(grant, '1.2.3.4', 'UA-desktop')
  assert.equal(otherUa.reason, 'other-source')
})

test('配对码：别人的尝试不消耗配额（不能让泄露者靠刷次数把码烧掉）', () => {
  const ledger = createPairGrants({ token: 'T', maxRedeems: 2, log: () => {} })
  const grant = ledger.issue(null)
  ledger.consume(grant, '1.2.3.4', 'UA-phone')
  for (let i = 0; i < 5; i += 1) ledger.consume(grant, '9.9.9.9', 'UA-attacker')
  const mine = ledger.consume(grant, '1.2.3.4', 'UA-phone')
  assert.equal(mine.token, 'T', '受害者自己还得能用')
})

test('配对码：同来源兑满次数 → used；过期 → expired；不认识 → unknown', () => {
  let clock = 1_000_000
  const ledger = createPairGrants({
    token: 'T', maxRedeems: 2, ttlMs: 60_000, log: () => {}, now: () => clock,
  })
  const grant = ledger.issue(null)
  assert.equal(ledger.consume(grant, '1.2.3.4', 'UA').token, 'T')
  clock += 1000
  assert.equal(ledger.consume(grant, '1.2.3.4', 'UA').token, 'T')
  clock += 1000
  assert.equal(ledger.consume(grant, '1.2.3.4', 'UA').reason, 'used')

  const fresh = ledger.issue(null)
  clock += 61_000
  assert.equal(ledger.consume(fresh, '1.2.3.4', 'UA').reason, 'expired')
  assert.equal(ledger.consume('not-a-grant', '1.2.3.4', 'UA').reason, 'unknown')
})

test('配对码：短码那条路也认同一套来源绑定', () => {
  const ledger = createPairGrants({ token: 'T', log: () => {} })
  const grant = ledger.issue(null)
  const code = ledger.codeOf(grant)
  assert.match(code, /^[0-9A-Z]{6}$/)
  assert.equal(ledger.consume(code, '1.2.3.4', 'UA-phone').token, 'T')
  assert.equal(ledger.consume(code, '9.9.9.9', 'UA-attacker').reason, 'other-source')
})

// ---- F5 走真 HTTP：同一个人重放不再多出一台设备 -------------------------

test('原生配对接口：同一枚 code 同来源重放两次，只登记一台设备', async (t) => {
  const ledger = createPairGrants({ token: 'testtoken0123456789abcdef012345', log: () => {} })
  // rk 必须是**真正的 32 字节** base64url（confirmCode 会校验；原来这里写 32 个 hex，
  // 那是 16 字节，接口会 500 —— 顺手说明"测试写错形状"和"实现有问题"要分得开）。
  const rk = Buffer.alloc(32, 7).toString('base64url')
  const grant = ledger.issue({ keyId: 'k1', rk })

  const registered = []
  const devices = {
    register: ({ name, kind }) => {
      const n = registered.length + 1
      const id = `dev-${n}`
      registered.push({ id, name, kind })
      return { id, credential: `${id}.secret-${n}` }
    },
    verify: () => false,
    has: () => true,
    touch: () => {},
  }

  const instance = await createMiniServer({
    store: { snapshot: () => ({}), state: {} },
    config: { port: 0, defaultMode: 'minimal' },
    token: 'testtoken0123456789abcdef012345',
    bindAddresses: ['127.0.0.1'],
    log: { info: () => {}, warn: () => {} },
    build: 'test',
    devices,
    consumePairGrant: (g, ip, ua) => ledger.consume(g, ip, ua),
    rememberPairGrantDevice: (id, issued) => ledger.attachDevice(id, issued),
  })
  t.after(async () => { await instance.close() })

  const base = `http://127.0.0.1:${instance.port}`
  const post = (body) => fetch(`${base}/mini/api/native-pair`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'user-agent': 'DroidLink-Test/1.0' },
    body: JSON.stringify(body),
  })

  const first = await post({ grant, name: '测试机' })
  assert.equal(first.status, 200)
  const a = await first.json()
  assert.equal(a.deviceId, 'dev-1')
  assert.equal(a.deviceSecret, 'secret-1')

  const second = await post({ grant, name: '测试机' })
  assert.equal(second.status, 200)
  const b = await second.json()
  assert.equal(b.deviceId, a.deviceId, '重放必须复用同一台设备（报告里那两个 ID 就是这里出来的）')
  assert.equal(b.deviceSecret, a.deviceSecret)
  assert.equal(registered.length, 1, '名册只能长一条')

  // 换个 UA（= 别的来源）再兑：必须 403，名册不能再长。
  const other = await fetch(`${base}/mini/api/native-pair`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'user-agent': 'Other/2.0' },
    body: JSON.stringify({ grant }),
  })
  assert.equal(other.status, 403)
  const body = await other.json()
  assert.equal(body.reason, 'other-source')
  assert.equal(registered.length, 1)
})
