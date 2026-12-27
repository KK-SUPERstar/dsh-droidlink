import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';

class _PendingApi extends DshApi {
  _PendingApi() : super(baseUrl: 'http://127.0.0.1:1');

  final List<Map<String, dynamic>> answered = [];
  final List<Map<String, dynamic>> approved = [];

  @override
  Future<Snapshot> state() async => Snapshot.from({
        'boundSessionId': 's1',
        'history': [
          {'role': 'user', 'text': '继续', 'timestamp': 1798248012000},
          {'role': 'assistant', 'text': '有两件事等你定。', 'timestamp': 1798248015000},
        ],
        'sessions': [
          {'id': 's1', 'title': 'Message 1', 'running': false, 'seq': 1},
        ],
      });

  @override
  Future<ModelsInfo> models() async => const ModelsInfo(
        available: true,
        current: ModelRef(provider: 'tele', model: 'xing4.1-preview', reasoningEffort: 'high'),
        context: ContextUsage(31000, 100000),
        groups: [
          ModelGroup(id: 'tele', name: 'TeleAI', models: [
            ModelChoice(id: 'xing4.1-preview', name: 'xing4.1-preview'),
          ]),
        ],
      );

  @override
  Future<List<dynamic>> pending() async => [
        {'id': 'p1', 'kind': 'question'},
        {'id': 'p2', 'kind': 'approval', 'toolName': 'shell'},
      ];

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
  Future<Map<String, dynamic>> todos() async => {'total': 0, 'items': [], 'line': ''};

  @override
  Future<Map<String, dynamic>> workspaces({bool refresh = false}) async => {
        'workspaces': [
          {'id': 'w1', 'title': '默认工作区'},
        ],
      };

  @override
  Future<Map<String, dynamic>> workspaceSessions(String workspaceId,
          {int limit = 500, bool refresh = false}) async =>
      {
        'pending': 0,
        'sessions': [
          {'id': 's1', 'title': 'Message 1', 'createdAt': 1798248012000, 'running': false},
        ],
      };

  @override
  Future<void> answer(String id, List<Map<String, dynamic>> answers) async {
    answered.add({'id': id, 'answers': answers});
  }

  @override
  Future<void> cancelAnswer(String id) async {}

  @override
  Future<void> approve(String id, {required bool allow}) async {
    approved.add({'id': id, 'allow': allow});
  }
}

Future<AppState> _booted(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState();
  state.booted = true;
  state.api = _PendingApi();
  state.link = LinkState.open;
  await state.loadAllSessions();
  await state.refresh(silent: true);
  state.pendingDetail['p1'] = {
    'questions': [
      {
        'id': 'q1',
        'question': '要把配置写到哪？',
        'options': [
          {'label': '工作区', 'description': '只改当前项目'},
          {'label': '全局', 'description': '改整台电脑'},
        ],
      },
    ],
  };
  state.pendingDetail['p2'] = {
    'toolName': 'shell',
    'reason': '跑一下测试',
    'command': 'flutter test',
  };
  state.notifyListeners();
  return state;
}

Widget _app(AppState state) => AppScope(
      state: state,
      child: AnimatedBuilder(
        animation: state,
        builder: (context, _) => MaterialApp(
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          themeMode: state.themeMode,
          home: const ChatHomePage(),
        ),
      ),
    );

void main() {
  testWidgets('等你拍板：问题选选项发回、审批允许', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _booted(tester);
    await tester.pumpWidget(_app(state));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '渲染待办卡片');

    expect(find.text('等待回答'), findsOneWidget);
    expect(find.text('要把配置写到哪？'), findsOneWidget);

    // 选「全局」再发回
    await tester.ensureVisible(find.text('全局'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全局'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '点选项');
    await tester.ensureVisible(find.text('发回电脑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('发回电脑'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '发回电脑');
    final api = state.api as _PendingApi;
    expect(api.answered.length, 1);
    expect(api.answered.first['id'], 'p1');
    final ans = (api.answered.first['answers'] as List).first as Map;
    expect(ans['id'], 'q1');
    expect(ans['selected'], ['全局']);

    // 审批：允许一次
    await tester.ensureVisible(find.text('允许一次'));
    await tester.pumpAndSettle();
    expect(find.textContaining('shell'), findsWidgets);
    expect(find.text('flutter test'), findsOneWidget);
    await tester.tap(find.text('允许一次'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '点允许一次');
    expect(api.approved.length, 1);
    expect(api.approved.first['id'], 'p2');
    expect(api.approved.first['allow'], true);
  });

  testWidgets('320dp 窄屏上两张待办卡不溢出', (tester) async {
    tester.view.physicalSize = const Size(960, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _booted(tester);
    await tester.pumpWidget(_app(state));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '320dp 待办卡');
  });
}