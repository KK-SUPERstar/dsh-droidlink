import test from 'node:test'
import assert from 'node:assert/strict'
import { EventHub, topicOf } from '../lib/api/v1/hub.js'
import { CODES, fail, ok, sendJson } from '../lib/api/v1/envelope.js'

/** 最小可用的假 res：记下写进去的每一段。 */
function fakeRes() {
  const chunks = []
  return {
    headersSent: false,
    status: 0,
    headers: null,
    chunks,
    writeHead(status, headers) {
      this.status = status
      this.headers = headers
      this.headersSent = true
      return this
    },
    write(s) {
      chunks.push(String(s))
      return true
    },
    end(s) {
      if (s) chunks.push(String(s))
      this.ended = true
    },
    on() {},
    get text() {
      return chunks.join('')
    }
  }
}

test('publish 递增编号，并按体积裁剪环形缓冲', () => {
  const hub = new EventHub({ size: 64 })
  for (let i = 0; i < 100; i++) hub.publish('assistant.delta', { text: `t${i}` })
  assert.equal(hub.head, 100)
  assert.equal(hub.stats().buffered, 64)
  assert.equal(hub.oldest, 37) // 100 - 64 + 1
})

test('事件名映射到订阅位', () => {
  assert.equal(topicOf('assistant.delta'), 'text')
  assert.equal(topicOf('approval.requested'), 'approval')
  assert.equal(topicOf('step.started'), 'trace')
  assert.equal(topicOf('没听过的事件'), 'state')
})

test('新连接（since=null）不补发历史', () => {
  const hub = new EventHub()
  hub.publish('message.user', { text: 'hi' })
  const res = fakeRes()
  const opened = hub.open(res, { since: null })
  assert.equal(opened.info.gap, null)
  assert.ok(res.text.includes(': connected'))
  assert.ok(!res.text.includes('id: 1'))
  opened.close()
})

test('带上最后一条编号：窗口内就从下一条补起，且带 id', () => {
  const hub = new EventHub()
  for (let i = 0; i < 5; i++) hub.publish('assistant.delta', { text: `t${i}` })
  const res = fakeRes()
  const opened = hub.open(res, { since: 2 })
  const body = res.text
  assert.ok(body.includes('id: 3'))
  assert.ok(body.includes('id: 5'))
  assert.ok(!body.includes('id: 2'))
  assert.equal(opened.info.gap, null)
  opened.close()
})

test('since 太老：给出 stream.gap，不假装补上了', () => {
  const hub = new EventHub({ size: 64 })
  for (let i = 0; i < 300; i++) hub.publish('assistant.delta', { text: `t${i}` })
  const res = fakeRes()
  const opened = hub.open(res, { since: 3 })
  assert.ok(opened.info.gap)
  assert.equal(opened.info.gap.oldest, 237)
  assert.ok(res.text.includes('event: stream.gap'))
  opened.close()
})

test('订阅位过滤：只订 approval 就不收正文增量', () => {
  const hub = new EventHub()
  const res = fakeRes()
  const opened = hub.open(res, { topics: ['approval'] })
  hub.publish('assistant.delta', { text: 'ah' })
  hub.publish('approval.requested', { id: 'a1' })
  const body = res.text
  // 断言要盯着**事件名**，不能拿两个字符的载荷去搜整份正文：开头那行
  // `: connected epoch=xxxxxxxx head=1` 里的 epoch 是随机 base36 串，
  // 有约千分之六的概率自带 "ah"，于是这条会偶发变红（2026-12-28 CI 就这么红了一次，
  // 而实现一点问题都没有）。
  assert.ok(!body.includes('assistant.delta'), '正文增量不该发到只订 approval 的订阅上')
  assert.ok(body.includes('approval.requested'))
  opened.close()
})

test('撤销设备会掐掉它那条流', () => {
  const hub = new EventHub()
  const res = fakeRes()
  hub.open(res, { deviceId: 'dev-1' })
  assert.equal(hub.dropDevice('dev-1'), 1)
  assert.equal(hub.stats().subscribers, 0)
  assert.equal(res.ended, true)
})

test('信封：成功与失败的形状固定', () => {
  const a = fakeRes()
  ok(a, { boundSessionId: 's1' })
  const bodyA = JSON.parse(a.text)
  assert.equal(bodyA.ok, true)
  assert.equal(bodyA.data.boundSessionId, 's1')

  const b = fakeRes()
  fail(b, CODES.UNAUTHORIZED, '没凭据')
  const bodyB = JSON.parse(b.text)
  assert.equal(bodyB.ok, false)
  assert.equal(bodyB.error.code, 'UNAUTHORIZED')
  assert.equal(b.status, 401)
  assert.equal(bodyB.error.retryable, false)
})

test('sendJson 不会二次写头', () => {
  const res = fakeRes()
  sendJson(res, 200, { ok: true })
  sendJson(res, 200, { ok: true })
  assert.equal(res.chunks.length, 1)
})
