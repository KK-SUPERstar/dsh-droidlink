/**
 * log-tail 的 worker（2026-12-27 审计第 6 条）。
 *
 * 主文件里那套「读窗口 → 扫帧 → zstdDecompressSync → 拆行」全是同步调用：
 * 窗口从 4MB 起、最大放大到 64MB，冷打开会话时整段在事件循环上跑——SSE 心跳、
 * 别的会话请求全被拖住，手机上表现为「卡一下/转圈」。
 *
 * 这个 worker 只做重活：读文件尾部 + 解压 + 解析行。主线程只发一次请求、收一次
 * 结果，事件循环全程空闲。worker 常驻（池），请求带 id 配对，失败也不会卡住下一个。
 */
import { parentPort } from 'node:worker_threads'
import { closeSync, openSync, readSync, statSync } from 'node:fs'
import { zstdDecompressSync } from 'node:zlib'

const ZSTD_MAGIC = 0xfd2fb528

/** 只读文件末尾 count 字节（文件比 count 短就全读）。 */
function readFileTail(file, count) {
  const size = statSync(file).size
  const start = Math.max(0, size - count)
  const length = size - start
  const buffer = Buffer.allocUnsafe(length)
  const fd = openSync(file, 'r')
  try {
    readSync(fd, buffer, 0, length, start)
  } finally {
    closeSync(fd)
  }
  return { buffer, whole: start === 0 }
}

/** 扫出一个 buffer 里**完整**的 zstd 帧区间（不解压内容）。与主文件 frameRanges 同口径。 */
function frameRanges(buffer) {
  const frames = []
  let offset = 0
  while (offset + 4 < buffer.length) {
    if (buffer.readUInt32LE(offset) !== ZSTD_MAGIC) {
      offset += 1
      continue
    }
    const start = offset
    let cursor = offset + 4
    const descriptor = buffer.readUInt8(cursor)
    cursor += 1
    if ((descriptor & 24) !== 0) {
      offset += 1
      continue
    }
    const contentSizeFlag = descriptor >>> 6
    const singleSegment = (descriptor & 32) !== 0
    const checksum = (descriptor & 4) !== 0
    const dictionaryFlag = descriptor & 3
    const dictionaryBytes = dictionaryFlag === 3 ? 4 : dictionaryFlag
    const contentSizeBytes = contentSizeFlag === 0 ? (singleSegment ? 1 : 0) : 1 << contentSizeFlag
    cursor += (singleSegment ? 0 : 1) + dictionaryBytes + contentSizeBytes
    let ok = cursor <= buffer.length
    while (ok) {
      if (cursor + 3 > buffer.length) {
        ok = false
        break
      }
      const blockHeader = buffer.readUIntLE(cursor, 3)
      cursor += 3
      const lastBlock = (blockHeader & 1) !== 0
      const blockType = (blockHeader >>> 1) & 3
      const blockSize = blockHeader >>> 3
      if (blockType === 3) {
        ok = false
        break
      }
      cursor += blockType === 1 ? 1 : blockSize
      if (cursor > buffer.length) {
        ok = false
        break
      }
      if (lastBlock) break
    }
    if (!ok) {
      offset += 1
      continue
    }
    if (checksum) cursor += 4
    if (cursor <= buffer.length) {
      frames.push({ start, end: cursor })
      offset = cursor
    } else {
      offset += 1
    }
  }
  return frames
}

/** 读一个窗口并解出里面的完整帧 → 事件。读不了回 null。 */
function eventsInWindow(file, windowBytes) {
  let tail
  try {
    tail = readFileTail(file, windowBytes)
  } catch {
    return null
  }
  const events = []
  for (const { start, end } of frameRanges(tail.buffer)) {
    let text
    try {
      text = zstdDecompressSync(tail.buffer.subarray(start, end)).toString('utf8')
    } catch {
      continue
    }
    for (const line of text.split('\n')) {
      if (!line.trim()) continue
      try {
        events.push(JSON.parse(line))
      } catch {
        /* 半截行（正在写）跳过 */
      }
    }
  }
  return { events, whole: tail.whole }
}

parentPort.on('message', (req) => {
  const { id, file, windowBytes } = req
  try {
    const read = eventsInWindow(file, windowBytes)
    parentPort.postMessage({ id, read })
  } catch (err) {
    parentPort.postMessage({ id, read: null, error: String(err?.message ?? err) })
  }
})
