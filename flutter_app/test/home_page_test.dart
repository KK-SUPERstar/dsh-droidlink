import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/core/config.dart';
import 'package:dsh_remote/core/notifications.dart';
import 'package:dsh_remote/core/session_stats.dart';
import 'package:dsh_remote/core/sse.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';
import 'package:dsh_remote/ui/home_page.dart';

class _FakeApi extends DshApi {
  _FakeApi() : super(baseUrl: 'https://fake.local');

  final List<String> bound = [];
  String? boundId = 'chat-a';

  final Map<String, List<Map<String, dynamic>>> byWs = {
    'w-default': [
      {
        'id': 'chat-a',
        'title': '纯聊 A',
        'createdAt': 1798285900000,
        'running': false,
        'archived': false,
        'pinned': false,
      },
      {
        'id': 'pinned-a',
        'title': '置顶聊天',
        'createdAt': 1798285800000,
        'running': false,
        'archived': false,
        'pinned': true,
      },
      {
        'id': 'arch-a',
        'title': '已归档聊天',
        'createdAt': 1798285700000,
        'running': false,
        'archived': true,
        'pinned': false,
      },
    ],
    'w-project': [
      {
        'id': 'proj-a',
        'title': '项目会话',
        'createdAt': 1798285600000,
        'running': false,
        'archived': false,
        'pinned': false,
      },
    ],
  };

  @override
  Future<Map<String, dynamic>> workspaces({bool refresh = false}) async => {
    'workspaces': [
      {
        'id': 'w-default',
        'title': 'default-workspace',
        'path':
            r'C:\Users\cloud_user\Documents\deepseek-harness-default-workspace',
        'count': 3,
      },
      {'id': 'w-project', 'title': '项目甲', 'path': r'D:\proj', 'count': 1},
    ],
  };

  @override
  Future<Map<String, dynamic>> browse(String path) async => {
    'path': path,
    'dirs': [
      {'name': 'docs', 'path': '$path/docs'},
    ],
  };

  @override
  Future<Map<String, dynamic>> workspaceSessions(
    String workspaceId, {
    int limit = 500,
    bool refresh = false,
  }) async => {
    'pending': 0,
    'sessions': (byWs[workspaceId] ?? const [])
        .map((e) => Map<String, dynamic>.from(e))
        .toList(),
  };

  @override
  Future<Snapshot> state() async => Snapshot.from({
    'boundSessionId': boundId,
    'history': [
      {
        'role': 'user',
        'text': '你好',
        'timestamp': 1798285900000,
        'attachments': [
          {
            'kind': 'file',
            'id': 'att-1',
            'name': '报告.pdf',
            'bytes': 2048,
            'mediaType': 'application/pdf',
          },
        ],
      },
      {'role': 'assistant', 'text': '你好，我在。', 'timestamp': 1798285901000},
    ],
    'sessions': [
      {
        'id': 'chat-a',
        'title': '纯聊 A',
        'running': false,
        'lastActivity': 1798285901000,
        'seq': 1,
      },
    ],
    'running': false,
  });

  @override
  Future<ModelsInfo> models() async => const ModelsInfo(
    available: true,
    current: ModelRef(
      provider: 'teleai',
      model: 'xing4.1-preview',
      reasoningEffort: 'medium',
    ),
    groups: [
      ModelGroup(
        id: 'teleai',
        name: 'teleai',
        models: [ModelChoice(id: 'xing4.1-preview', name: 'xing4.1-preview')],
      ),
    ],
  );

  @override
  Future<SessionStats> sessionStats({required String sessionId}) async =>
      SessionStats.from({
        'sessionId': sessionId,
        'stats': {
          'turns': 21,
          'steps': 425,
          'llmMs': 2196000,
          'toolMs': 3458000,
          'ttftMs': 1020,
          'ttftSteps': 425,
          'decodeMs': 1199000,
          'decodeTokens': 205862,
        },
        'usage': {
          'uncachedInputTokens': 1563346,
          'outputTokens': 205862,
          'cacheReadTokens': 87240192,
          'cacheWriteTokens': 0,
        },
        'context': {'used': 342000, 'window': 1000000},
        'breakdown': {
          'systemTokens': 5900,
          'toolsTokens': 14800,
          'messageTokens': 354000,
        },
      });

  @override
  Future<List<dynamic>> pending() async => const [];

  @override
  Future<Map<String, dynamic>> permissions() async => {
    'options': [
      {'value': 'workspace-write', 'name': '全部允许'},
    ],
    'currentValue': 'workspace-write',
  };

  @override
  Future<Map<String, dynamic>> commands() async => {'commands': <dynamic>[]};

  @override
  Future<Map<String, dynamic>> todos() async => {
    'total': 0,
    'items': <dynamic>[],
  };

  @override
  Future<void> bind(String sessionId) async {
    bound.add(sessionId);
    boundId = sessionId;
  }

  final List<Map<String, dynamic>> scheduleItems = [
    {
      'id': 'sch-1',
      'kind': 'daily',
      'title': '每天早上汇总新闻',
      'prompt': '把今天的科技新闻整理成三条',
      'daily': {'time': '09:00:00', 'time_zone': 'Asia/Shanghai'},
      'scheduledAt': '2026-12-28T01:00:00.000Z',
      'status': 'active',
      'updatedAt': '2026-12-27T01:00:00.000Z',
    },
  ];
  final List<Map<String, dynamic>> createdSchedules = [];
  final List<Map<String, dynamic>> editedSchedules = [];
  final List<String> ranSchedules = [];
  final List<Map<String, dynamic>> createdShares = [];
  final List<String> revokedShares = [];

  @override
  Future<Map<String, dynamic>> scheduleList({
    bool? active,
    int limit = 100,
    int offset = 0,
  }) async => {
    'items': scheduleItems.map((e) => Map<String, dynamic>.from(e)).toList(),
    'shown': scheduleItems.length,
    'total': scheduleItems.length,
    'limit': limit,
    'offset': offset,
  };

  @override
  Future<Map<String, dynamic>> scheduleCreate(
    Map<String, dynamic> request,
  ) async {
    createdSchedules.add(Map<String, dynamic>.from(request));
    final timing = (request['timing'] as Map).cast<String, dynamic>();
    final item = <String, dynamic>{
      'id': 'sch-${scheduleItems.length + 1}',
      'kind': timing['kind'],
      'title': request['title'],
      'prompt': request['prompt'],
      'scheduledAt': '2026-12-28T02:00:00.000Z',
      'status': 'active',
      'updatedAt': '2026-12-27T02:00:00.000Z',
    };
    scheduleItems.add(item);
    return item;
  }

  @override
  Future<Map<String, dynamic>> scheduleRun(String id) async {
    ranSchedules.add(id);
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> scheduleEdit(
    Map<String, dynamic> request,
  ) async {
    editedSchedules.add(Map<String, dynamic>.from(request));
    final id = (request['id'] ?? '').toString();
    if (request['action'] == 'delete') {
      scheduleItems.removeWhere((e) => e['id'] == id);
    } else if (request['action'] == 'update') {
      final patch = (request['patch'] as Map?)?.cast<String, dynamic>() ?? {};
      for (final item in scheduleItems) {
        if (item['id'] == id && patch.containsKey('active')) {
          item['status'] = patch['active'] == true ? 'active' : 'paused';
        }
      }
    }
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> shareCreate(
    String sessionId, {
    int ttlMinutes = 60,
  }) async {
    createdShares.add({'sessionId': sessionId, 'ttlMinutes': ttlMinutes});
    return {'token': 'tok-test', 'ttlMinutes': ttlMinutes};
  }

  @override
  Future<Map<String, dynamic>> shareRevoke(String token) async {
    revokedShares.add(token);
    return {'revoked': true};
  }

  @override
  Future<Map<String, dynamic>> plugins() async => {
    'ok': true,
    'bundles': [
      {
        'name': 'dsh-everywhere',
        'version': '0.3.5',
        'enabled': true,
        'installed': true,
        'description': '手机遥控插件',
      },
    ],
    'official': [
      {'id': 'web-search', 'title': '网页搜索', 'description': '打开网页搜索'},
    ],
    'entries': <dynamic>[],
  };
}

Future<AppState> _boot(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState();
  addTearDown(state.dispose);
  state.booted = true;
  state.account = const Account(
    baseUrl: 'https://dsh.iace.pw',
    deviceId: 'dev',
    deviceSecret: 'secret',
    machine: '测试电脑',
    keyFp: 'ab12',
  );
  state.api = _FakeApi();
  state.link = LinkState.open;
  await state.loadAllSessions();
  await state.refresh(silent: true);
  await tester.pump();
  return state;
}

Widget _wrap(AppState state, Widget home) => AppScope(
  state: state,
  child: AnimatedBuilder(
    animation: state,
    builder: (context, _) =>
        MaterialApp(theme: buildTheme(Brightness.light), home: home),
  ),
);

Future<void> _goHomeTab(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('nav-home')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  tearDown(() => NotificationService.debugOnShow = null);

  testWidgets('ChatGPT 式首页：功能宫格、底部导航、接不了的写清原因', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(_wrap(state, const HomePage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await _goHomeTab(tester);
    expect(tester.takeException(), isNull);

    for (final t in ['资料空间', '已上传文件', '项目', '图像', '已安排', 'Code', '插件', '自定义']) {
      expect(find.text(t), findsOneWidget, reason: '首页应有「$t」卡片');
    }
    // 底部三个按钮还在，但只显示图标，不带汉字；数据行不在首页出现。
    expect(find.byKey(const ValueKey('main-nav')), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-home')), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-more')), findsOneWidget);
    expect(find.text('首页'), findsNothing);
    expect(find.text('对话'), findsNothing);
    expect(find.text('更多'), findsNothing);
    expect(find.byKey(const ValueKey('session-stats-bar')), findsNothing);
    expect(find.text('搜索'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('gpt-app-images')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('暂不支持'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));

    await tester.ensureVisible(find.byKey(const ValueKey('gpt-app-plugin')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byKey(const ValueKey('gpt-app-plugin')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('插件'), findsOneWidget);
    expect(find.text('dsh-everywhere'), findsOneWidget);
    expect(find.text('网页搜索'), findsOneWidget);
  });

  testWidgets('底栏会话数据行可点开小窗看会话统计 / Token 用量 / 上下文组成', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(_wrap(state, const HomePage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);

    // 默认就落在对话页，会话数据行开局可见；切去首页后不跟过去。
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('session-stats-bar')), findsOneWidget);
    await _goHomeTab(tester);
    expect(find.byKey(const ValueKey('session-stats-bar')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('nav-chat')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('session-stats-bar')), findsOneWidget);
    expect(find.textContaining('21轮 425步'), findsOneWidget);
    expect(find.textContaining('89M tok'), findsOneWidget);
    expect(find.text('34%'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('session-stats-bar')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);

    expect(find.text('会话统计'), findsOneWidget);
    expect(find.text('模型用时'), findsOneWidget);
    expect(find.text('工具调用用时'), findsOneWidget);
    expect(find.text('首token平均（TTFT）'), findsOneWidget);
    expect(find.text('输出速度（TPS）'), findsOneWidget);
    expect(find.text('Token 用量'), findsOneWidget);
    expect(find.text('89,009,400 tok'), findsOneWidget);
    expect(find.text('未缓存输入'), findsOneWidget);
    expect(find.text('1,563,346 tok'), findsOneWidget);
    expect(find.text('缓存读取'), findsOneWidget);
    expect(find.text('87,240,192 tok'), findsOneWidget);
    expect(find.text('上下文已用 '), findsOneWidget);
    expect(find.text('~342K / 1M'), findsOneWidget);
    expect(find.text('系统提示词'), findsOneWidget);
    expect(find.text('工具定义'), findsOneWidget);
    expect(find.text('对话消息'), findsOneWidget);

    // 关掉小窗切去「更多」页：底部数据行不该跟过去。
    Navigator.of(tester.element(find.text('会话统计'))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('nav-more')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('session-stats-bar')), findsNothing);
    expect(find.byKey(const ValueKey('main-nav')), findsOneWidget);
  });

  testWidgets('已安排：列出电脑任务，新建、暂停、立即运行都走真实接口', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    final api = state.api as _FakeApi;
    await tester.pumpWidget(_wrap(state, const HomePage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await _goHomeTab(tester);

    await tester.tap(find.byKey(const ValueKey('gpt-app-scheduled')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('每天早上汇总新闻'), findsOneWidget);
    expect(find.textContaining('每天'), findsWidgets);

    // 暂停已有任务
    await tester.tap(find.byKey(const ValueKey('schedule-menu-sch-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('暂停').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.editedSchedules.last['action'], 'update');
    expect((api.editedSchedules.last['patch'] as Map)['active'], false);
    expect(find.text('已暂停'), findsWidgets);

    // 立即运行
    await tester.tap(find.byKey(const ValueKey('schedule-menu-sch-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('立即运行').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.ranSchedules, ['sch-1']);

    // 新建一个“每隔 5 分钟”的任务
    await tester.tap(find.byKey(const ValueKey('schedule-add')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(
      find.byKey(const ValueKey('schedule-title')),
      '检查构建',
    );
    await tester.enterText(
      find.byKey(const ValueKey('schedule-prompt')),
      '看看有没有失败的流水线',
    );
    await tester.tap(find.byKey(const ValueKey('schedule-kind-every')));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('schedule-minutes')), '5');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('schedule-submit')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(api.createdSchedules, hasLength(1));
    expect(api.createdSchedules.last['title'], '检查构建');
    expect(api.createdSchedules.last['prompt'], '看看有没有失败的流水线');
    expect(api.createdSchedules.last['timing'], {
      'kind': 'every',
      'every_seconds': 300,
    });
    expect(find.text('检查构建'), findsOneWidget);
  });

  testWidgets('抽屉：置顶 / 项目 / 纯聊天分开，项目会话不混进聊天列表，项目里能开会话', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(_wrap(state, const HomePage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await _goHomeTab(tester);
    await tester.tap(find.byKey(const ValueKey('gpt-home-menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);

    expect(find.text('置顶'), findsOneWidget);
    expect(find.text('项目'), findsWidgets);
    expect(find.text('聊天'), findsOneWidget);
    expect(find.text('置顶聊天'), findsOneWidget);
    expect(find.text('纯聊 A'), findsOneWidget);
    expect(find.text('项目甲'), findsOneWidget);
    expect(find.text('项目会话'), findsNothing, reason: '项目里的会话不该直接混进抽屉的聊天列表');
    expect(find.text('已归档聊天'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('drawer-project-w-project')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('gpt-project-w-project')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('项目会话'), findsOneWidget);
    expect(find.byKey(const ValueKey('project-new-chat')), findsOneWidget);

    await tester.tap(find.text('项目会话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final api = state.api as _FakeApi;
    expect(api.bound.last, 'proj-a');
    expect(tester.takeException(), isNull);
  });

  testWidgets('聊天页右上角菜单：可用项接入，分享/锁定/移动项目等写明原因', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(_wrap(state, const ChatHomePage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('chat-menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    for (final t in [
      '新聊天',
      '分享',
      '置顶',
      '锁定聊天',
      '添加到项目',
      '已上传文件',
      '在聊天中查找',
      '添加到主屏幕',
      '归档',
      '删除',
    ]) {
      expect(find.text(t), findsWidgets, reason: '聊天菜单应有「$t」');
    }

    await tester.ensureVisible(find.byKey(const ValueKey('gpt-menu-share')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byKey(const ValueKey('gpt-menu-share')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final api = state.api as _FakeApi;
    expect(find.text('分享会话'), findsOneWidget);
    expect(api.createdShares.last, {'sessionId': 'chat-a', 'ttlMinutes': 60});
    expect(
      find.textContaining('https://dsh.iace.pw/api/v1/share/view/tok-test'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('share-revoke')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.revokedShares, ['tok-test']);
    expect(find.byKey(const ValueKey('share-link')), findsNothing);
    Navigator.of(tester.element(find.text('分享会话'))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byKey(const ValueKey('chat-menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('gpt-menu-find')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField).last, '你好');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('你好'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('资料空间与已上传文件：宫格入口接到真实页面并可浏览', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(_wrap(state, const HomePage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await _goHomeTab(tester);

    // 已上传文件：从历史附件汇总出来
    await tester.ensureVisible(find.byKey(const ValueKey('gpt-app-uploads')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('gpt-app-uploads')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('报告.pdf'), findsWidgets);
    expect(find.textContaining('pdf'), findsWidgets);
    Navigator.of(tester.element(find.text('报告.pdf').first)).pop();
    await tester.pumpAndSettle();

    // 资料空间：按工作区进入文件夹浏览
    await tester.ensureVisible(find.byKey(const ValueKey('gpt-app-library')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('gpt-app-library')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('资料空间'), findsWidgets);
    expect(find.text('default-workspace'), findsOneWidget);
    expect(find.text('项目甲'), findsOneWidget);
    await tester.tap(find.text('项目甲'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('docs'), findsOneWidget);
    await tester.tap(find.text('docs'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('本地锁定：生物识别不通过不放行，通过后仍保持锁定', (tester) async {
    final state = await _boot(tester);
    var allow = false;
    var prompts = 0;
    const channel = MethodChannel('dsh/biometric');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'isAvailable') return true;
          if (call.method == 'authenticate') {
            prompts++;
            return allow;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final api = state.api as _FakeApi;
    await state.setChatLock('chat-a');
    expect(state.chatLockSessionId, 'chat-a');
    final before = api.bound.length;

    expect(await state.selectSession('chat-a'), isFalse);
    expect(prompts, 1);
    expect(api.bound.length, before);
    expect(state.chatLockSessionId, 'chat-a');

    allow = true;
    expect(await state.selectSession('chat-a'), isTrue);
    expect(prompts, 2);
    expect(state.chatLockSessionId, 'chat-a', reason: '解锁是显式操作，不是通过一次就失效');

    await state.clearChatLock();
    expect(state.chatLockSessionId, isNull);
  });

  testWidgets('桌面快捷方式：冷启动带 sessionId 时直接切进那条聊天', (tester) async {
    final state = await _boot(tester);
    const channel = MethodChannel('dsh/pin_shortcut');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getPendingSessionId') return 'proj-a';
          if (call.method == 'pinChatShortcut') return true;
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await tester.pumpWidget(_wrap(state, const HomePage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 300));
    final api = state.api as _FakeApi;
    expect(api.bound, contains('proj-a'));
    expect(state.snap.boundSessionId, 'proj-a');
    expect(find.byKey(const ValueKey('session-stats-bar')), findsOneWidget);
  });

  test('任务输出完成：后台/不在对话页时发系统通知，前台看着对话时不打扰，且不重复', () async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState();
    addTearDown(state.dispose);
    state.account = const Account(
      baseUrl: 'https://dsh.iace.pw',
      deviceId: 'dev',
      deviceSecret: 'secret',
      machine: '测试电脑',
      keyFp: 'ab12',
    );
    state.api = _FakeApi();
    state.booted = true;
    await state.refresh(silent: true);
    await state.loadAllSessions();

    final shown = <Map<String, String>>[];
    NotificationService.debugOnShow = (title, body, sid) async {
      shown.add({'title': title, 'body': body, 'sid': sid});
    };
    state.setAppForeground(false);
    state.setChatVisible(false);
    final ev = SseEvent(
      event: 'reply',
      data: jsonEncode({
        'sessionId': 'chat-a',
        'text': '任务跑完了，结果在这里。',
        'timestamp': 1798285999000,
      }),
    );
    state.debugOnEvent(ev);
    await Future<void>.delayed(Duration.zero);
    expect(shown.length, 1);
    expect(shown.first['title'], contains('任务输出完成'));
    expect(shown.first['title'], contains('纯聊 A'));
    expect(shown.first['body'], contains('任务跑完了'));
    expect(shown.first['sid'], 'chat-a');

    // 同一条回复从快照又到一次：不重复弹。
    state.debugOnEvent(ev);
    await Future<void>.delayed(Duration.zero);
    expect(shown.length, 1);

    // 用户正在前台看对话：不打扰。
    state.setAppForeground(true);
    state.setChatVisible(true);
    state.debugOnEvent(
      SseEvent(
        event: 'reply',
        data: jsonEncode({
          'sessionId': 'chat-a',
          'text': '另一条回复',
          'timestamp': 1798286001000,
        }),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(shown.length, 1);

    // 在前台但切到首页：仍然推。
    state.setAppForeground(true);
    state.setChatVisible(false);
    state.debugOnEvent(
      SseEvent(
        event: 'reply',
        data: jsonEncode({
          'sessionId': 'chat-a',
          'text': '第三条回复',
          'timestamp': 1798286002000,
        }),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(shown.length, 2);
  });

  testWidgets('默认落在会话模式；更多页有关于作者入口', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(_wrap(state, const HomePage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    // 默认就是对话页。
    expect(find.byKey(const ValueKey('session-stats-bar')), findsOneWidget);
    expect(find.text('资料空间'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('nav-more')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.byKey(const ValueKey('more-about-author')));
    expect(find.text('关于作者'), findsOneWidget);
    expect(find.text('iace.pw'), findsOneWidget);
    expect(find.byKey(const ValueKey('more-about-author')), findsOneWidget);
  });

  testWidgets('全局搜索：空态展示功能/最近，可搜功能与会话并跳转', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(_wrap(state, const HomePage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await _goHomeTab(tester);

    await tester.tap(find.byKey(const ValueKey('gpt-search')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('gpt-search-field')), findsOneWidget);
    expect(find.text('功能'), findsOneWidget);
    expect(find.byKey(const ValueKey('gpt-search-settings')), findsOneWidget);
    expect(find.byKey(const ValueKey('gpt-search-feature-plugin')), findsOneWidget);
    expect(find.text('最近'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('gpt-search-field')),
      '插件',
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const ValueKey('gpt-search-feature-plugin')), findsOneWidget);
    expect(find.text('最近'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('gpt-search-field')),
      '纯聊',
    );
    await tester.pump(const Duration(milliseconds: 250));
    final hit = find.byKey(const ValueKey('gpt-search-hit-chat-a'));
    expect(hit, findsOneWidget);
    await tester.tap(hit);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('gpt-search-field')), findsNothing);
    expect(find.byKey(const ValueKey('session-stats-bar')), findsOneWidget);
  });
}
