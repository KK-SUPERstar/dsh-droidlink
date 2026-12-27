/**
 * 跑测试。CI 上串行，本机并行。
 *
 * 为什么分两种：Node 22 的测试运行器在并发子进程下会偶发
 * `Unable to deserialize cloned data due to invalid or unsupported version`
 * ——是 runner 自己的 IPC 报错，不是断言失败（2026-11-29 实测：并发红、串行全绿）。
 * 本机为了让反馈快，保留并行；CI 只求稳，串行约 80 秒，仍在 15 分钟预算内。
 *
 * 2026-12-27：不再把 `test/*.test.mjs` 这个 glob 直接交给 Node——Windows 不展开
 * glob，Node 收到字面量路径，**0 个用例**还全绿（审计第 9 条）。改成先枚举再显式传参。
 */
import { spawn } from 'node:child_process'
import { readdirSync } from 'node:fs'
import { join } from 'node:path'

const args = ['--test']
if (process.env.CI) args.push('--test-concurrency=1')
const files = readdirSync(new URL('../test/', import.meta.url))
  .filter((f) => f.endsWith('.test.mjs'))
  .sort()
  .map((f) => join('test', f))
args.push(...files)

const child = spawn(process.execPath, args, { stdio: 'inherit' })
child.on('exit', (code) => process.exit(code ?? 1))
