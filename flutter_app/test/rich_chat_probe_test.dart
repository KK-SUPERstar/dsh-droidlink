import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/core/model_limits.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';

class _RichApi extends DshApi {
  int unqueued = 0;
  int stoppedSubagents = 0;
  final int messageCount;
  final bool longUser;

  _RichApi({this.messageCount = 6, this.longUser = false})
    : super(baseUrl: 'http://127.0.0.1:1');

  List<Map<String, dynamic>> _history() {
    // 略超 500 字：折叠后 500 字，展开只多两行；测试字体下不至于撑爆视口。
    final long = '长文折叠测试。' * 73;
    final rows = <Map<String, dynamic>>[
      {
        'role': 'user',
        'text': longUser ? long : '你好，带一张截图',
        'timestamp': 1798248012000,
        'attachments': [
          {
            'id': 'a1',
            'kind': 'image',
            'mediaType': 'image/png',
            'name': '截图.png',
          },
        ],
      },
      {
        'role': 'assistant',
        'text': '**粗体** 回答 `code`',
        'timestamp': 1798248015000,
        'interrupted': true,
      },
      {
        'role': 'command',
        'commandId': 'c1',
        'name': 'compact',
        'args': '',
        'kind': 'done',
        'text': '已压缩上下文',
        'timestamp': 1798248020000,
      },
      {
        'role': 'notice',
        'text': '子任务的结果正文',
        'summary': '子任务完成',
        'senderSessionId': 'session-child-123456789',
        'timestamp': 1798248030000,
      },
    ];
    for (var i = 0; i < messageCount; i++) {
      rows.add({
        'role': 'assistant',
        'text': '第 $i 条历史回答',
        'timestamp': 1798248030000 + i * 1000,
      });
    }
    return rows;
  }

  @override
  Future<Snapshot> state() async => Snapshot.from({
    'boundSessionId': 'session-x',
    'history': _history(),
    'live': '正在写回答的正文',
    'thought': '先想一下再回答',
    'running': true,
    'queued': [
      {'id': 'q1', 'text': '排队的一句话', 'placement': 'next-turn'},
    ],
    'subagentsRunning': true,
    'sessions': [
      {
        'id': 'session-x',
        'title': 'Message 1',
        'running': true,
        'lastActivity': 1798248030000,
        'seq': 1,
      },
    ],
  });

  @override
  Future<ModelsInfo> models() async => const ModelsInfo(
    available: true,
    current: ModelRef(
      provider: 'tele',
      model: 'xing4.1-preview',
      reasoningEffort: 'high',
    ),
    context: ContextUsage(31000, 100000),
    groups: [
      ModelGroup(
        id: 'tele',
        name: 'TeleAI',
        models: [ModelChoice(id: 'xing4.1-preview', name: 'xing4.1-preview')],
      ),
    ],
  );

  @override
  Future<List<dynamic>> pending() async => [];

  @override
  Future<Map<String, dynamic>> permissions() async => {
    'options': [
      {'value': 'workspace-write', 'name': '工作区内修改'},
      {'value': 'danger-full-access', 'name': '完全权限', 'dangerous': true},
    ],
    'currentValue': 'workspace-write',
  };

  @override
  Future<Map<String, dynamic>> commands() async => {'commands': []};

  @override
  Future<Map<String, dynamic>> todos() async => {
    'total': 3,
    'done': 1,
    'line': '1/3',
    'items': [
      {'text': '写报告', 'status': 'completed'},
      {'text': '改 bug', 'status': 'in_progress'},
      {'text': '发版', 'status': 'pending'},
    ],
  };

  @override
  Future<Map<String, dynamic>> subagents() async => {
    'subagents': [
      {
        'id': 'child-1',
        'label': '查资料',
        'mode': 'continuable',
        'running': true,
        'lastTurnCompleted': false,
        'tokens': 12345,
        'durationMs': 83000,
      },
      {
        'id': 'child-2',
        'label': '写测试',
        'mode': 'oneshot',
        'running': false,
        'lastTurnCompleted': true,
        'tokens': 800,
        'durationMs': 12000,
        'diagnostic': 'ok',
      },
    ],
  };

  @override
  Future<ModelLimits> modelLimits({
    required String provider,
    required String model,
  }) async {
    return const ModelLimits(
      provider: 'tele',
      model: 'xing4.1-preview',
      editable: true,
      contextWindow: 128000,
      maxTokens: 16000,
    );
  }

  @override
  Future<Map<String, dynamic>> workspaces({bool refresh = false}) async => {
    'workspaces': [
      {'id': 'w1', 'title': '默认工作区'},
    ],
  };

  @override
  Future<Map<String, dynamic>> workspaceSessions(
    String workspaceId, {
    int limit = 500,
    bool refresh = false,
  }) async => {
    'pending': 0,
    'sessions': [
      {
        'id': 'session-x',
        'title': 'Message 1',
        'createdAt': 1798248012000,
        'running': true,
        'archived': false,
        'pinned': false,
      },
    ],
  };

  @override
  Future<void> unqueue(String id) async {
    unqueued++;
  }

  @override
  Future<Map<String, dynamic>> stopSubagent(
    String id, {
    String mode = '',
  }) async {
    stoppedSubagents++;
    return {'ok': true};
  }

  @override
  Future<void> stop() async {}
}

Future<AppState> _booted(
  WidgetTester tester, {
  int messageCount = 6,
  bool longUser = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState();
  addTearDown(state.dispose);
  state.booted = true;
  state.api = _RichApi(messageCount: messageCount, longUser: longUser);
  state.link = LinkState.open; // 测试里不建 SSE，直接当成已连接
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
      darkTheme: buildTheme(Brightness.dark),
      themeMode: state.themeMode,
      home: const ChatHomePage(),
    ),
  ),
);

void _phone(WidgetTester tester, {double width = 360, double height = 800}) {
  tester.view.physicalSize = Size(width * 3, height * 3);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// 页面里有一轮在跑（转圈 + 每秒计时），pumpAndSettle 永远不会停；
/// 用手动推帧代替，480ms 足够走完弹层/路由动画。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

/// 往上翻更早的历史（reverse 列表里 = 手指往下拖）。
Future<void> _scrollToTop(WidgetTester tester) async {
  await tester.drag(find.byType(ListView).first, const Offset(0, 3000));
  await _settle(tester);
}

void main() {
  testWidgets('富聊天页：状态条 / 复制 / 中断 / 排队 / 待办 / 子智能体', (tester) async {
    _phone(tester);
    final state = await _booted(tester);
    await tester.pumpWidget(_app(state));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '首屏渲染');

    // 顶部不再放模型状态条；模型入口收进输入栏
    expect(find.textContaining('已连接'), findsNothing);
    expect(find.textContaining('思考 high'), findsNothing);
    expect(find.byKey(const ValueKey('composer-model')), findsOneWidget);
    // 上下文改为只在底部 DSH 数据行显示。
    expect(find.textContaining('上下文 31%'), findsNothing);

    // 思考 / 运行块 / 排队
    expect(find.text('思考过程'), findsOneWidget);
    await tester.tap(find.text('思考过程'));
    await _settle(tester);
    expect(find.text('先想一下再回答'), findsOneWidget);

    expect(find.textContaining('正在写回答'), findsWidgets);
    expect(find.text('排队中（1）'), findsOneWidget);
    expect(find.text('排队的一句话'), findsOneWidget);

    // 撤掉排队
    await tester.tap(find.byTooltip('撤掉这条'));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '撤掉排队');
    expect((state.api as _RichApi).unqueued, 1);

    // 待办展开
    await tester.tap(find.textContaining('待办 1/3'));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '展开待办');
    expect(find.text('写报告'), findsOneWidget);
    expect(find.text('改 bug'), findsWidgets); // 收起条上「当前在做」也会显示一次
    expect(find.text('发版'), findsOneWidget);

    // 翻到最早的消息：附件名、复制、已中断
    await _scrollToTop(tester);
    expect(find.text('截图.png'), findsOneWidget);
    expect(find.text('你好，带一张截图'), findsOneWidget);
    expect(find.byTooltip('复制'), findsWidgets);
    expect(find.text('已中断'), findsOneWidget);

    // 切到完整模式：command / notice 出现
    state.pureChat = false;
    state.notifyListeners();
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '完整模式');
    await _scrollToTop(tester);
    // 底部多了会话数据行，视口比之前矮一截；再多翻一点让最早的系统卡片露出来。
    await tester.drag(find.byType(ListView).first, const Offset(0, 220));
    await _settle(tester);
    expect(find.text('/compact'), findsOneWidget);
    expect(find.text('已压缩上下文'), findsOneWidget);
    expect(find.text('子智能体完工'), findsOneWidget);
    await tester.tap(find.text('子智能体完工'));
    await _settle(tester);
    expect(find.text('子任务的结果正文'), findsOneWidget);

    // 子智能体面板
    await tester.tap(find.byTooltip('子智能体'));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '打开子智能体面板');
    expect(find.text('查资料'), findsOneWidget);
    expect(find.text('写测试'), findsOneWidget);
    expect(find.textContaining('12.3k tokens'), findsOneWidget);
    await tester.tap(find.text('停'));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '停子智能体');
    expect((state.api as _RichApi).stoppedSubagents, 1);

    // 关闭面板
    await tester.tapAt(const Offset(180, 30));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '关掉子智能体面板');

    // 输入栏模型按钮点开模型面板
    await tester.tap(find.byKey(const ValueKey('composer-model')));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '状态条打开模型面板');
    expect(find.text('xing4.1-preview'), findsWidgets);
    await tester.tapAt(const Offset(180, 30));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '关闭模型面板');

    // 深色主题下再渲染一遍
    state.themeMode = ThemeMode.dark;
    state.notifyListeners();
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '深色主题');
  });

  testWidgets('长用户消息：默认折叠，点「展开全文」变「收起」', (tester) async {
    _phone(tester);
    final state = await _booted(tester, longUser: true, messageCount: 0);
    await tester.pumpWidget(_app(state));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '长文首屏');

    await _scrollToTop(tester);
    expect(find.text('展开全文'), findsOneWidget);
    // 长气泡比视口高：往新消息方向挪一点，把气泡底部的「展开全文」露出来
    await tester.drag(find.byType(ListView).first, const Offset(0, -650));
    await _settle(tester);
    await tester.tap(find.text('展开全文'));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '展开长文');
    expect(find.text('收起'), findsOneWidget);
  });

  testWidgets('窄屏 320dp 富内容不溢出', (tester) async {
    _phone(tester, width: 320, height: 640);
    final state = await _booted(tester);
    state.pureChat = false;
    await tester.pumpWidget(_app(state));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '320dp 渲染');
    await _scrollToTop(tester);
    expect(tester.takeException(), isNull, reason: '320dp 翻到顶');
  });

  testWidgets('翻历史时出「回到底部」按钮，点了回到底部', (tester) async {
    _phone(tester);
    final state = await _booted(tester, messageCount: 40);
    await tester.pumpWidget(_app(state));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '长列表首屏');
    expect(find.byTooltip('回到底部'), findsNothing);

    // 往下拖 = 往上看更早的历史
    await tester.drag(find.byType(ListView).first, const Offset(0, 500));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '上翻历史');
    expect(find.byTooltip('回到底部'), findsOneWidget);

    await tester.tap(find.byTooltip('回到底部'));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: '回到底部');
    expect(find.byTooltip('回到底部'), findsNothing);
  });
}
