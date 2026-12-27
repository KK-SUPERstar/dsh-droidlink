import 'dart:convert';

import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/core/sse.dart';
import 'package:flutter_test/flutter_test.dart';

SseEvent _ev(String name, Map<String, dynamic> data) =>
    SseEvent(event: name, data: jsonEncode(data));

Map<String, dynamic> _stateJson({
  required String rev,
  required int count,
  required List<Map<String, dynamic>> history,
}) => {
  'boundSessionId': 's1',
  'historyRev': rev,
  'historyCount': count,
  'history': history,
  'running': false,
};

void main() {
  test('回复先到快照再到 reply 事件：时间戳不同也只显示一条', () {
    final state = AppState();
    addTearDown(state.dispose);
    state.booted = true;
    const user = {'role': 'user', 'text': '你好', 'timestamp': 100};
    const reply = {'role': 'assistant', 'text': '你好，我在。', 'timestamp': 200};

    // 第一次快照建立当前会话与本地合并历史
    state.debugOnEvent(
      _ev('state', _stateJson(rev: '1:100:100', count: 1, history: [user])),
    );
    // 第二次快照已带落定回复
    state.debugOnEvent(
      _ev(
        'state',
        _stateJson(rev: '2:100:200', count: 2, history: [user, reply]),
      ),
    );
    expect(state.snap.history.where((e) => e['role'] == 'assistant').length, 1);

    // reply 广播的时间戳是广播时的 Date.now，比快照里的 event.time 晚
    state.debugOnEvent(
      _ev('reply', {
        'sessionId': 's1',
        'text': '你好，我在。',
        'timestamp': 250,
      }),
    );

    final answers = state.snap.history
        .where((e) => e['role'] == 'assistant')
        .toList();
    expect(answers, hasLength(1));
    expect(answers.single['text'], '你好，我在。');
    expect(answers.single['timestamp'], 200);
  });

  test('reply 事件先到、快照后到：合并时压成一条并采用服务端时间', () {
    final state = AppState();
    addTearDown(state.dispose);
    state.booted = true;
    const user = {'role': 'user', 'text': '你好', 'timestamp': 100};
    const reply = {'role': 'assistant', 'text': '你好，我在。', 'timestamp': 200};

    state.debugOnEvent(
      _ev('state', _stateJson(rev: '1:100:100', count: 1, history: [user])),
    );
    state.debugOnEvent(
      _ev('reply', {
        'sessionId': 's1',
        'text': '你好，我在。',
        'timestamp': 250,
      }),
    );
    expect(state.snap.history.where((e) => e['role'] == 'assistant').length, 1);

    state.debugOnEvent(
      _ev(
        'state',
        _stateJson(rev: '2:100:200', count: 2, history: [user, reply]),
      ),
    );

    final answers = state.snap.history
        .where((e) => e['role'] == 'assistant')
        .toList();
    expect(answers, hasLength(1));
    expect(answers.single['text'], '你好，我在。');
    expect(answers.single['timestamp'], 200);
  });
}
