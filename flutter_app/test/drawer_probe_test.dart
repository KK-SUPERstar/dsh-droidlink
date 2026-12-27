import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';

class _FakeApi extends DshApi {
  _FakeApi() : super(baseUrl: 'http://127.0.0.1:1');

  int bindCount = 0;
  int archiveStops = 0;
  bool busyOnArchive = false;

  final List<Map<String, dynamic>> _sessions = [
    {
      'id': 'session-x',
      'title': 'Message 1',
      'createdAt': 1798248012000,
      'running': false,
      'archived': false,
      'pinned': false,
    },
    {
      'id': 'session-y',
      'title': '另一个会话',
      'createdAt': 1798247000000,
      'running': false,
      'archived': false,
      'pinned': true,
    },
  ];

  @override
  Future<Map<String, dynamic>> workspaces({bool refresh = false}) async => {
        'workspaces': [
          {'id': 'w1', 'title': '默认工作区', 'path': r'D:\proj'},
        ],
      };

  @override
  Future<Map<String, dynamic>> workspaceSessions(String workspaceId,
      {int limit = 500, bool refresh = false}) async => {
        'pending': 0,
        'sessions': _sessions.map((e) => Map<String, dynamic>.from(e)).toList(),
      };

  @override
  Future<Snapshot> state() async => Snapshot.from({
        'boundSessionId': 'session-x',
        'history': [
          {'role': 'user', 'text': '你好', 'timestamp': 1798248012000},
          {'role': 'assistant', 'text': '你好！有什么我可以帮你的吗？', 'timestamp': 1798248015000},
        ],
        'sessions': [
          {'id': 'session-x', 'title': 'Message 1', 'running': false, 'lastActivity': 1798248015000, 'seq': 1},
        ],
      });

  @override
  Future<ModelsInfo> models() async => const ModelsInfo(
        available: true,
        current: ModelRef(provider: 'tele', model: 'xing4.1-preview'),
        groups: [
          ModelGroup(id: 'tele', name: 'TeleAI', models: [
            ModelChoice(id: 'xing4.1-preview', name: 'xing4.1-preview'),
          ]),
        ],
      );

  @override
  Future<List<dynamic>> pending() async => [];

  @override
  Future<Map<String, dynamic>> permissions() async => {
        'options': [
          {'value': 'workspace-write', 'name': '工作区内修改'},
        ],
        'currentValue': 'workspace-write',
      };

  @override
  Future<Map<String, dynamic>> commands() async => {'commands': []};

  @override
  Future<void> bind(String sessionId) async {
    bindCount++;
  }

  @override
  Future<void> renameSession(String sessionId, String title) async {
    for (final s in _sessions) {
      if (s['id'] == sessionId) s['title'] = title;
    }
  }

  @override
  Future<void> pinSession(String sessionId, {required bool pinned}) async {
    for (final s in _sessions) {
      if (s['id'] == sessionId) s['pinned'] = pinned;
    }
  }

  @override
  Future<void> archiveSession(String sessionId,
      {required bool archived, bool stop = false}) async {
    if (busyOnArchive && !stop) {
      throw DshException('BAD_REQUEST', '这条会话还在跑', data: const {'reason': 'active'});
    }
    if (stop) archiveStops++;
    for (final s in _sessions) {
      if (s['id'] == sessionId) s['archived'] = archived;
    }
  }

  @override
  Future<void> unarchiveSession(String sessionId) async {
    for (final s in _sessions) {
      if (s['id'] == sessionId) s['archived'] = false;
    }
  }

  @override
  Future<Map<String, dynamic>> forkSession(String sessionId) async {
    _sessions.add({
      'id': 'session-fork',
      'title': '另一个会话 (1)',
      'createdAt': 1798249000000,
      'running': false,
      'archived': false,
      'pinned': false,
    });
    return {'title': '另一个会话 (1)'};
  }

  @override
  Future<void> heartbeat({bool foreground = true}) async {}

  @override
  Future<Map<String, dynamic>> subagents() async => {'subagents': []};

  @override
  Future<Map<String, dynamic>> todos() async => {'total': 0, 'items': [], 'line': ''};
}

Future<AppState> _booted(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState();
  state.booted = true;
  state.api = _FakeApi();
  await state.loadAllSessions();
  await state.refresh(silent: true);
  return state;
}

Widget _app(AppState state) => AppScope(
      state: state,
      child: AnimatedBuilder(
        animation: state,
        builder: (context, _) => MaterialApp(
          theme: buildTheme(Brightness.light),
          themeMode: state.themeMode,
          home: const ChatHomePage(),
        ),
      ),
    );

void main() {
  testWidgets('抽屉：列表出来了，点一条会话', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _booted(tester);
    await tester.pumpWidget(_app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '打开抽屉');
    expect(find.text('Message 1'), findsWidgets);
    expect(find.text('另一个会话'), findsOneWidget);

    await tester.tap(find.text('另一个会话'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '点一条会话');
    final api = state.api as _FakeApi;
    expect(api.bindCount, 1);
  });

  testWidgets('长按会话：重命名 / 置顶 / 分叉 / 归档', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _booted(tester);
    await tester.pumpWidget(_app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '打开抽屉');

    // 重命名
    await tester.longPress(find.text('另一个会话'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '长按出菜单');
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '重命名弹窗');
    await tester.enterText(find.byType(TextField).last, '新名字');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '保存重命名');

    // 置顶（这条原本是置顶的，所以菜单里是「取消置顶」）
    await tester.longPress(find.text('新名字'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消置顶'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '取消置顶');

    // 分叉
    await tester.longPress(find.text('新名字'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分叉出一个副本'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '分叉');

    // 归档
    await tester.longPress(find.text('新名字'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('归档'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '归档');
  });

  testWidgets('归档正在跑的会话：弹确认 → 停掉并归档', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _booted(tester);
    final api = state.api as _FakeApi;
    api.busyOnArchive = true;
    await tester.pumpWidget(_app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('另一个会话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('归档'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '弹「还在跑」确认');
    expect(find.text('这条会话还在跑'), findsOneWidget);
    await tester.tap(find.text('停掉并归档'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '停掉并归档');
    expect(api.archiveStops, 1);
  });
}