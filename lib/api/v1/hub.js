/**
 * `/api/v1/events` 的事件账本。
 *
 * ## 它解决的那个具体毛病
 *
 * 旧的那条 `/mini/api/stream` 是**纯推送**：只有 `: connected` 和 `: ping` 两行注释，
 * 一个 `id:` 都没有。于是手机一断，唯一的选择是**整份重拉**——重连那一刻不知道
 * 断在哪，只能从头对齐。锁屏一次、切一次网，都要付一整个回合的代价。
 *
 * 这里给每条事件编号（`id:` = 该会话的 `seq`），并按 `Last-Event-ID` 补发。
 * 客户端于是只需要记一个数。
 *
 * ## 2026-12-27 性能改造（审计第 4、5 条）
 *
 *   - **环形缓冲按字节限量**：原来 2048 条 × 整份 state 快照（实测一份约 51KB），
 *     最坏上百 MB 常驻。现在默认 8MB 字节上限，超出从最老一条开始淘汰。
 *   - **state 不逐条进账本**：快照是「整份」级别的大事件，中间态没有意义——
 *     只留**最新一份**供重连，同一时刻多个事件触发的 state 广播合并到 150ms 一次。
 *   - **背压**：`res.write` 返回 false 时该订阅暂停接收（state 只保留最新待发），
 *     长时间不 drain 就断开这条订阅——网络差的手机不再把 Node 写缓冲堆到内存膨胀。
 */

/** 事件 → 订阅位。一个事件可以属于多个订阅位，这里只记"最小必要"那一个。 */
const TOPIC_OF = {
  'message.user': 'text',
  'assistant.delta': 'text',
  'assistant.final': 'text',
  'assistant.thinking': 'text',
  'turn.started': 'trace',
  'turn.ended': 'trace',
  'step.started': 'trace',
  'step.ended': 'trace',
  'tool.started': 'trace',
  'tool.ended': 'trace',
  'trajectory': 'trace',
  'trajectory-live': 'trace',
  'approval.requested': 'approval',
  'approval.resolved': 'approval',
  'question.requested': 'approval',
  'question.answered': 'approval',
  'command.run': 'trace',
  'command.done': 'trace',
  'subagent.changed': 'state',
  'session.state': 'state',
  'presence': 'state'
}

export function topicOf(event) {
  return TOPIC_OF[event] || 'state'
}

/** 环形缓冲的字节上限（state 不进账本，剩下的都是小事件）。 */
const RING_MAX_BYTES = 8 * 1024 * 1024
/** state 广播合并窗口：同一轮里多个事件触发的 state 只发最新一份。 */
const STATE_COALESCE_MS = 150
/** 背压多久不 drain 就断开订阅。 */
const BACKPRESSURE_TIMEOUT_MS = 15_000

export class EventHub {
  /**
   * @param {object} [opts]
   * @param {number} [opts.size] 环形缓冲条数（兼容旧参数；实际按字节限量）
   * @param {number} [opts.heartbeatMs] `: ping` 间隔
   */
  constructor({ size = 2048, heartbeatMs = 25_000 } = {}) {
    this.size = Math.max(64, size)
    this.heartbeatMs = heartbeatMs
    this.seq = 0
    this.ring = []
    /** 环形缓冲当前占用的字节数（frame 序列化后的长度）。 */
    this.ringBytes = 0
    this.subscribers = new Set()
    this.epoch = Math.random().toString(36).slice(2, 10)
    /** state 合并：最新的那份快照 + 待 flush 的定时器。 */
    this.latestState = null
    this.latestStateSeq = 0
    this.stateTimer = null
  }

  /** 最新一条的编号。客户端第一次连不上时用它判断"是不是全新"。 */
  get head() {
    return this.seq
  }

  /** 窗口内最老的一条。`since` 比它还老就是缺口。 */
  get oldest() {
    return this.ring.length ? this.ring[0].seq : this.seq + 1
  }

  /**
   * 记一条事件并推给所有订阅者。
   *
   * **永不抛**：调用点是页面推送那条老路（`broadcast`），事件账本出问题不该
   * 让页面也跟着断。出错只在内部消化。
   *
   * @param {string} event 事件名
   * @param {any} data 载荷（必须可 JSON 化）
   * @returns {number} 这一条的编号
   */
  publish(event, data) {
    let payload
    try {
      payload = JSON.parse(JSON.stringify(data ?? null))
    } catch {
      payload = null
    }
    this.seq += 1
    const entry = {
      seq: this.seq,
      event: String(event || 'message'),
      data: payload,
      ts: Date.now(),
      sessionId: typeof payload?.sessionId === 'string' ? payload.sessionId : null
    }
    // state 是「整份快照」级的大事件：不逐条进账本（内存），只留最新一份供重连，
    // 并把同一时刻多个事件触发的广播合并到 STATE_COALESCE_MS 一次。
    if (entry.event === 'state') {
      this.latestState = payload
      this.latestStateSeq = entry.seq
      this.scheduleStateFlush()
      return this.seq
    }
    this.pushRing(entry)
    const frame = this.frame(entry)
    for (const sub of this.subscribers) {
      if (!sub.wants(entry) || sub.paused) continue
      sub.send(frame)
    }
    return this.seq
  }

  /** state 合并 flush：把最新那份快照发给所有订阅者（背压暂停的跳过）。 */
  scheduleStateFlush() {
    if (this.stateTimer) return
    this.stateTimer = setTimeout(() => {
      this.stateTimer = null
      const data = this.latestState
      const seq = this.latestStateSeq
      if (!data) return
      const frame = `id: ${seq}\nevent: state\ndata: ${JSON.stringify(data)}\n\n`
      for (const sub of this.subscribers) {
        if (!sub.wantsState || sub.paused) continue
        try {
          sub.send(frame)
        } catch {
          this.subscribers.delete(sub)
        }
      }
    }, STATE_COALESCE_MS)
    this.stateTimer.unref?.()
  }

  /** 进环形缓冲；按字节限量，超出从最老一条开始淘汰。 */
  pushRing(entry) {
    this.ring.push(entry)
    this.ringBytes += this.frame(entry).length
    while (this.ring.length > 1 && this.ringBytes > RING_MAX_BYTES) {
      const dropped = this.ring.shift()
      this.ringBytes -= this.frame(dropped).length
    }
    if (this.ring.length > this.size) {
      const dropped = this.ring.shift()
      this.ringBytes -= this.frame(dropped).length
    }
  }

  frame(entry) {
    // `id:` 必须在 `data:` 之前——SSE 的解析器读到空行才提交一条，顺序错了
    // Last-Event-ID 就取不到值。
    return `id: ${entry.seq}\nevent: ${entry.event}\ndata: ${JSON.stringify(entry.data)}\n\n`
  }

  /**
   * 开一条事件流。
   *
   * @param {import('node:http').ServerResponse} res
   * @param {object} opts
   * @param {number|null} [opts.since] 客户端已有的最后一条编号（`Last-Event-ID` 或 `?since=`）
   * @param {string[]} [opts.topics] 订阅位；空 = 全订
   * @param {string} [opts.clientId]
   * @param {string} [opts.deviceId]
   * @param {(info:object)=>void} [opts.onOpen] 回调，用来把这条连接登记进 devices 台账
   * @returns {{close:Function, info:object}}
   */
  open(res, { since = null, topics = [], clientId = '', deviceId = '', onOpen = null } = {}) {
    res.writeHead(200, {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-cache, no-transform',
      Connection: 'keep-alive',
      // 反向代理（Cloudflare）会攒一段再发，流式就没了。这两个头是给它的。
      'X-Accel-Buffering': 'no',
      'Content-Encoding': 'identity'
    })
    // 让浏览器/SSE 库自带的重连等 3 秒再来，别一秒一次打穿。
    res.write('retry: 3000\n\n')
    res.write(`: connected epoch=${this.epoch} head=${this.seq}\n\n`)

    const wanted = Array.isArray(topics) ? topics.filter((t) => typeof t === 'string' && t) : []
    const sub = {
      clientId,
      deviceId,
      wants: (entry) => wanted.length === 0 || wanted.includes(topicOf(entry.event)),
      wantsState: wanted.length === 0 || wanted.includes('state'),
      send: (frame) => {
        try {
          const ok = res.write(frame)
          if (ok === false) {
            // 背压：写缓冲满了。这一订阅先停（state 只保留最新待发），等 drain。
            if (!sub.paused) {
              sub.paused = true
              sub.pausedAt = Date.now()
            }
          } else if (sub.paused) {
            sub.paused = false
          }
          return ok
        } catch {
          this.subscribers.delete(sub)
        }
      },
      res
    }

    // 补发：`since` 落在窗口内就一条条补，落在窗口外就明确说缺口。
    let gap = null
    if (Number.isFinite(since) && since >= 0) {
      if (since < this.oldest - 1) {
        gap = { since, oldest: this.oldest, head: this.seq }
      } else {
        for (const entry of this.ring) {
          if (entry.seq <= since) continue
          if (!sub.wants(entry)) continue
          res.write(this.frame(entry))
        }
      }
    }

    this.subscribers.add(sub)
    if (gap) {
      // 用一条控制事件把缺口说出来，而不是直接断开：客户端收到它就去拉快照，
      // 不用先猜"为什么什么都没来"。
      res.write(`event: stream.gap\ndata: ${JSON.stringify(gap)}\n\n`)
    }

    const timer = setInterval(() => {
      try {
        res.write(`: ping ${this.seq}\n\n`)
      } catch {
        clearInterval(timer)
        this.subscribers.delete(sub)
      }
    }, this.heartbeatMs)
    timer.unref?.()

    // 背压看门狗：暂停太久（写缓冲一直堆着）就断开这条订阅，别让它拖垮内存。
    const watchdog = setInterval(() => {
      if (!sub.paused) return
      if (Date.now() - sub.pausedAt > BACKPRESSURE_TIMEOUT_MS) {
          try { res.end() } catch { /* 已断 */ }
          this.subscribers.delete(sub)
          clearInterval(watchdog)
        }
      }, 2_000)
    watchdog.unref?.()

    const info = {
      clientId,
      deviceId,
      since,
      gap,
      topics: wanted,
      epoch: this.epoch,
      head: this.seq,
      subscribers: this.subscribers.size
    }
    try {
      onOpen?.(info)
    } catch {
      /* 登记失败不影响这条流 */
    }

    const close = () => {
      clearInterval(timer)
      clearInterval(watchdog)
      if (this.stateTimer && !this.subscribers.size) {
        clearTimeout(this.stateTimer)
        this.stateTimer = null
      }
      this.subscribers.delete(sub)
    }
    res.on('close', close)
    res.on('error', close)
    return { close, info }
  }

  /** 掐掉某个设备的全部流（撤销设备那一步用）。 */
  dropDevice(deviceId) {
    let dropped = 0
    for (const sub of [...this.subscribers]) {
      if (sub.deviceId !== deviceId) continue
      dropped += 1
      this.subscribers.delete(sub)
      try { sub.res.end() } catch { /* 已经断了 */ }
    }
    return dropped
  }

  stats() {
    return { seq: this.seq, oldest: this.oldest, buffered: this.ring.length, bytes: this.ringBytes, subscribers: this.subscribers.size, epoch: this.epoch }
  }
}
