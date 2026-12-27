/**
 * 「这条路径准不准许读」的唯一判据。
 *
 * ## 为什么要有这一层（2026-12-28 渗透测试 F3/F4）
 *
 * 之前 `browse.js` 开头明确写着「不做白名单式的根限制，因为挑一个项目文件夹本来就
 * 要能走到任意盘」。那条判断放在「这台电脑的主人坐在电脑前」的语境里成立，但这里
 * 的请求来自**网络对面的手机**，而手机那一侧的身份是「一枚 grant 换来的设备凭据」——
 * 那枚 grant 会截图、会转发、会留在聊天记录里。于是「能走到任意盘」等价于
 * 「任何拿到过配对链接的人，都能读全盘目录树和白名单扩展名的文件内容」。
 *
 * 实测（渗透报告 F3）：`/mini/api/browse?path=C:\Windows` 200、`?path=../../` 能爬树、
 * `/browse/roots` 直接回 home + 全部盘符。所以这一层不是「更严格一点」，
 * 是把一条**本来就不该对远程开的通道**收回边界内。
 *
 * ## 边界是什么
 *
 * 允许的根 = **用户主目录** ∪ **已登记的工作区** ∪ **显式配置的额外根**
 * （设置项 `browseRoots`，或环境变量 `DSH_DROIDLINK_BROWSE_ROOTS`，分号/逗号分隔）。
 *
 * 为什么主目录也算：手机上「新建工作区」要从一个像样的起点往下点，而绝大多数项目
 * 就在主目录底下。把它排除掉的话，非技术用户那条路（点两下就到地方）就断了。
 * 系统目录（`C:\Windows`、`C:\Program Files`、别的用户的家目录）不在其中——那才是
 * 真正该够不着的部分。要够得着别处，就把那个目录登记成工作区，或者把它写进
 * `browseRoots`：**显式的一次动作**，而不是默认全网可读。
 *
 * 判据只做**路径**这一件事，不碰磁盘（不用 realpath）：符号链接指到边界外的情况
 * 留给下面的 `realpath` 复核那一段，两条一起用才闭合。
 */
import { realpathSync } from 'node:fs'
import { resolve as resolvePath, sep } from 'node:path'

/** 规范化 + 统一大小写口径（Windows 不区分大小写）。 */
function norm(p) {
  let abs = p
  try {
    abs = resolvePath(String(p))
  } catch {
    return ''
  }
  // 去掉尾部分隔符（`D:\` 除外——它就是根，去掉就成了空串）。
  if (abs.length > 1 && abs.endsWith(sep)) abs = abs.slice(0, -1)
  return process.platform === 'win32' ? abs.toLowerCase() : abs
}

/** 根列表去重（口径同上），顺便丢掉空值和非字符串。 */
export function normalizeRoots(list) {
  const out = []
  const seen = new Set()
  for (const raw of Array.isArray(list) ? list : []) {
    if (typeof raw !== 'string' || !raw.trim()) continue
    const key = norm(raw)
    if (!key || seen.has(key)) continue
    seen.add(key)
    out.push(key)
  }
  return out
}

/**
 * `target` 是否落在 `roots` 里任意一条之内（含「就是这条本身」）。
 *
 * 用「前缀 + 分隔符」而不是 `startsWith`：否则 `D:\工作` 会把 `D:\工作台` 也算进去，
 * 那是把边界放宽一个字符——这种错在安全判断里不能有。
 */
export function withinRoots(target, roots) {
  if (typeof target !== 'string' || !target.trim()) return false
  const t = norm(target)
  if (!t) return false
  for (const raw of Array.isArray(roots) ? roots : []) {
    if (typeof raw !== 'string' || !raw) continue
    const r = norm(raw)
    if (!r) continue
    if (t === r) return true
    const prefix = r.endsWith(sep) ? r : r + sep
    if (t.startsWith(prefix)) return true
  }
  return false
}

/**
 * 再问一次磁盘：这条路径**真实落点**是不是也在范围里。
 *
 * 只做前缀判断挡不住「主目录里放一个指向 C:\Windows 的目录联接」。`realpath` 解析一次
 * 就能把这种绕路算回真实位置。解析失败（路径不存在、没权限）时**按不允许处理**——
 * 这条通道只用来"看"，看不成就当没这个路径，界面上和「不存在」同一种表现。
 *
 * 对不存在的路径故意不 fail open：`realpath` 抛错时返回 false，调用方按越界拒。
 */
export function withinRootsReal(target, roots) {
  if (!withinRoots(target, roots)) return false
  try {
    const real = realpathSync(target)
    return withinRoots(real, roots)
  } catch {
    return false
  }
}
