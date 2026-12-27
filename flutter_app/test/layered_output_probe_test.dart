import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/core/sse.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

AppState _state() {
  final state = AppState();
  state.booted = true;
  state.pureChat = false;
  state.permOptions = const [
    {'value': 'workspace-write', 'name': '全部允许'},
  ];
  state.permCurrent = 'workspace-write';
  state.permAvailable = true;
  state.snap = Snapshot.from({
    'boundSessionId': 'session-x',
    'history': [
      {'role': 'user', 'text': '帮我查一下', 'timestamp': 1798248012000},
    ],
    'sessions': [
      {
        'id': 'session-x',
        'title': 'Message 1',
        'running': false,
        'lastActivity': 1798248012000,
        'seq': 1,
      },
    ],
  });
  return state;
}

SseEvent _ev(String name, Map<String, dynamic> data) => SseEvent(
  event: name,
  data: Uri.encodeComponent('') == '' ? _json(data) : '',
);

String _json(Map<String, dynamic> data) {
  // 用简单 JSON 编码，避免额外依赖。
  String enc(Object? v) {
    if (v == null) return 'null';
    if (v is num || v is bool) return '$v';
    if (v is String)
      return '"${v.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\n', '\\n')}"';
    if (v is List) return '[${v.map(enc).join(',')}]';
    if (v is Map)
      return '{${v.entries.map((e) => '${enc('${e.key}')}:${enc(e.value)}').join(',')}}';
    return enc('$v');
  }

  return enc(data);
}

void main() {
  test('状态机处理 status / trajectory-live / trajectory / reply，收尾后不再转圈', () {
    final state = _state();

    state.debugOnEvent(_ev('status', {'running': true}));
    expect(state.snap.running, isTrue);

    state.debugOnEvent(
      _ev('trajectory-live', {
        'sessionId': 'session-x',
        'kind': 'reasoning',
        'detail': '先看看文件',
      }),
    );
    expect(state.snap.thought, '先看看文件');

    state.debugOnEvent(
      _ev('trajectory-live', {
        'sessionId': 'session-x',
        'kind': 'text',
        'delta': '第一段',
      }),
    );
    state.debugOnEvent(
      _ev('trajectory-live', {
        'sessionId': 'session-x',
        'kind': 'text',
        'delta': '第二段',
      }),
    );
    expect(state.snap.live, '第一段第二段');

    state.debugOnEvent(
      _ev('trajectory-live', {
        'sessionId': 'session-x',
        'kind': 'tool',
        'name': 'read_file',
        'delta': '{"path":"a.txt"}',
      }),
    );
    expect(state.liveToolName, 'read_file');
    expect(state.liveToolArgs, '{"path":"a.txt"}');

    state.debugOnEvent(
      _ev('trajectory', {
        'sessionId': 'session-x',
        'state': 'running',
        'add': [
          {
            'id': 't1',
            'kind': 'tool',
            'name': 'read_file',
            'args': '{"path":"a.txt"}',
            'summary': 'a.txt',
            'state': 'running',
          },
        ],
        'update': [],
      }),
    );
    expect(state.trajectory.length, 1);
    expect(state.snap.live, isEmpty);
    expect(state.snap.thought, isNull);

    state.debugOnEvent(
      _ev('trajectory', {
        'sessionId': 'session-x',
        'add': [],
        'update': [
          {'id': 't1', 'state': 'ok', 'output': '文件内容'},
        ],
      }),
    );
    expect(state.trajectory.first['state'], 'ok');
    expect(state.trajectory.first['output'], '文件内容');

    state.debugOnEvent(
      _ev('reply', {
        'sessionId': 'session-x',
        'text': '查好了：文件里写着 hello',
        'timestamp': 1798248015000,
      }),
    );
    expect(state.snap.running, isFalse);
    expect(state.snap.live, isEmpty);
    expect(state.snap.thought, isNull);
    expect(state.liveToolName, isEmpty);
    expect(state.snap.history.last['role'], 'assistant');
    expect(state.snap.history.last['text'], '查好了：文件里写着 hello');

    // 别的会话的事件不能串到当前会话。
    state.debugOnEvent(
      _ev('reply', {
        'sessionId': 'other-session',
        'text': '不该出现',
        'timestamp': 1798248016000,
      }),
    );
    expect(state.snap.history.last['text'], '查好了：文件里写着 hello');
  });

  testWidgets('聊天页：新输入框 + 分层过程 + 运行状态与计时', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = _state();
    addTearDown(state.dispose);
    state.debugOnEvent(_ev('status', {'running': true}));
    state.debugOnEvent(
      _ev('trajectory', {
        'sessionId': 'session-x',
        'state': 'running',
        'add': [
          {
            'id': 't1',
            'kind': 'tool',
            'name': 'read_file',
            'args': '{"path":"a.txt"}',
            'summary': 'a.txt',
            'state': 'running',
          },
        ],
        'update': [],
      }),
    );
    state.debugOnEvent(
      _ev('trajectory-live', {
        'sessionId': 'session-x',
        'kind': 'reasoning',
        'detail': '先想一下',
      }),
    );

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: AnimatedBuilder(
          animation: state,
          builder: (context, _) => MaterialApp(
            theme: buildTheme(Brightness.light),
            home: const ChatHomePage(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));

    expect(tester.takeException(), isNull);
    expect(find.text('我的电脑'), findsOneWidget);
    expect(find.text('选择项目'), findsOneWidget);
    expect(find.text('全部允许'), findsOneWidget);
    expect(find.text('发消息'), findsOneWidget);
    // 思考/工具过程默认折叠，避免过程每来一条把正文顶得上下乱跳。
    expect(find.textContaining('read_file'), findsNothing);
    expect(find.textContaining('思考过程'), findsOneWidget);
    expect(find.textContaining('正在思考'), findsWidgets);
    expect(find.text('停止'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('live-process-toggle')));
    await tester.pump();
    expect(find.textContaining('read_file'), findsOneWidget);
    // 计时文本在聊天区里（格式 mm:ss）。
    expect(find.textContaining(RegExp(r'\d{2}:\d{2}')), findsWidgets);

    state.debugOnEvent(
      _ev('reply', {
        'sessionId': 'session-x',
        'text': '这是最终回复',
        'timestamp': 1798248015000,
      }),
    );
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.textContaining('这是最终回复'), findsOneWidget);
    expect(find.text('停止'), findsNothing);
  });
}
