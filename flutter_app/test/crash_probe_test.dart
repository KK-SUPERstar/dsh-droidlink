import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';

AppState _state() {
  final state = AppState();
  state.booted = true;
  state.models = const ModelsInfo(
    available: true,
    current: ModelRef(provider: 'tele', model: 'xing4.1-preview', reasoningEffort: 'high'),
    context: ContextUsage(31000, 100000),
    groups: [
      ModelGroup(id: 'tele', name: 'TeleAI', models: [
        ModelChoice(id: 'xing4.1-preview', name: 'xing4.1-preview'),
      ]),
    ],
  );
  state.permOptions = const [
    {'value': 'workspace-write', 'name': '工作区内修改'},
    {'value': 'danger-full-access', 'name': '完全权限', 'dangerous': true},
  ];
  state.permCurrent = 'workspace-write';
  state.permAvailable = true;
  state.snap = Snapshot.from({
    'boundSessionId': 'session-x',
    'history': [
      {'role': 'user', 'text': '你好', 'timestamp': 1798248012000},
      {'role': 'assistant', 'text': '你好！有什么我可以帮你的吗？', 'timestamp': 1798248015000},
    ],
    'sessions': [
      {'id': 'session-x', 'title': 'Message 1', 'running': false, 'lastActivity': 1798248015000, 'seq': 1},
    ],
  });
  return state;
}

/// 照 DshApp 的真实骨肉：AppScope → AnimatedBuilder → MaterialApp。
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
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('设置页：打开、切 Tab、切主题、开关纯Chat、返回', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = _state();
    await tester.pumpWidget(_app(state));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '打开设置页');

    await tester.tap(find.text('账号与数据'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '切到账号与数据');

    await tester.tap(find.text('通用'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '切回通用');

    await tester.tap(find.text('纯 Chat 模式'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '关掉纯Chat');

    await tester.tap(find.text('纯 Chat 模式'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '开回纯Chat');

    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '切深色');

    await tester.tap(find.text('浅色'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '切浅色');

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '返回聊天页');
  });

  testWidgets('模型/权限面板：打开、点选、关闭', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = _state();
    await tester.pumpWidget(_app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.auto_awesome));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '打开模型面板');
    expect(find.text('xing4.1-preview'), findsWidgets);
    await tester.tapAt(const Offset(180, 100));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '关掉模型面板');

    await tester.tap(find.text('工作区内'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '打开权限面板');
    await tester.tap(find.text('完全权限').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '点选权限');
  });

  testWidgets('抽屉、斜杠指令弹层、输入发送', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = _state();
    state.commands = [
      {'name': 'compact', 'description': '压缩上下文'},
      {'name': 'clear', 'description': '清空对话'},
    ];
    await tester.pumpWidget(_app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '打开抽屉');
    await tester.tapAt(const Offset(350, 300));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '关掉抽屉');

    await tester.enterText(find.byType(TextField), '/');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '斜杠弹层');
    await tester.tap(find.text('/compact'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '点指令候选');
  });
}