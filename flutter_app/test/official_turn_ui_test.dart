import 'dart:io';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/core/config.dart';
import 'package:dsh_remote/core/model_limits.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';
import 'package:dsh_remote/ui/settings_page.dart';

int _todayMs(int h, int m, [int s = 0]) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day, h, m, s).millisecondsSinceEpoch;
}

class _FakeApi extends DshApi {
  _FakeApi() : super(baseUrl: 'https://fake.local');
  String? effortOverride;
  ModelsInfo? modelsOverride;
  bool permReadOnly = false;
  bool permEmpty = false;
  final List<Map<String, dynamic>> setModelCalls = [];

  @override
  Future<Snapshot> state() async => Snapshot.from({
    'boundSessionId': 's1',
    'history': [
      {
        'role': 'user',
        'text': '几点了',
        'timestamp': _todayMs(19, 51, 54),
        'turn': 1,
      },
      {
        'role': 'assistant',
        'text': '现在是 2026 年 12 月 26 日（周六）晚上 19:51（北京时间）。',
        'timestamp': _todayMs(19, 51, 55),
        'turn': 1,
      },
      {
        'role': 'user',
        'text': 'hello',
        'timestamp': _todayMs(19, 51, 40),
        'turn': 2,
      },
      {
        'role': 'assistant',
        'text':
            '你好！🌙\n\n现在是 **2026 年 12 月 26 日**（周六）晚上 7:47（北京时间）。有什么我可以帮你的吗？',
        'timestamp': _todayMs(19, 51, 41),
        'turn': 2,
      },
    ],
    'sessions': [
      {
        'id': 's1',
        'title': '询问当前时间',
        'running': false,
        'lastActivity': _todayMs(19, 51, 41),
        'seq': 1,
      },
    ],
    'running': false,
  });

  @override
  Future<ModelsInfo> models() async {
    final base = modelsOverride;
    return ModelsInfo(
      available: base?.available ?? true,
      current: ModelRef(
        provider: base?.current?.provider ?? 'teleai',
        model: base?.current?.model ?? 'xing4.1-preview',
        reasoningEffort:
            effortOverride ?? base?.current?.reasoningEffort ?? 'medium',
      ),
      context: base?.context ?? const ContextUsage(20000, 1000000),
      groups:
          base?.groups ??
          const [
            ModelGroup(
              id: 'ds',
              name: 'DeepSeek Account',
              models: [
                ModelChoice(
                  id: 'deepseek-v4.1-flash',
                  name: 'DeepSeek-V4.1-Flash',
                ),
                ModelChoice(id: 'deepseek-v4-pro', name: 'DeepSeek-V4-Pro'),
              ],
            ),
            ModelGroup(
              id: 'teleai',
              name: 'teleai',
              models: [
                ModelChoice(id: 'xing4.1-preview', name: 'xing4.1-preview'),
              ],
            ),
          ],
    );
  }

  @override
  Future<List<dynamic>> pending() async => const [];

  @override
  Future<Map<String, dynamic>> permissions() async {
    if (permEmpty) {
      return {'ok': false, 'reason': 'no-session'};
    }
    return {
      'ok': true,
      'options': [
        {'value': 'workspace-write', 'name': '全部允许'},
        {'value': 'danger-full-access', 'name': '完全权限', 'dangerous': true},
      ],
      'currentValue': 'danger-full-access',
      if (permReadOnly) 'readOnly': true,
      if (permReadOnly) 'live': false,
    };
  }

  @override
  Future<Map<String, dynamic>> modelUsage({bool refresh = false}) async => {
    'ok': true,
    'generatedAt': 1798286000000,
    'sessionCount': 3,
    'scannedSessions': 3,
    'failedSessions': 0,
    'models': [
      {
        'provider': 'teleai',
        'model': 'xing4.1-preview',
        'calls': 7,
        'inputTokens': 5200,
        'outputTokens': 860,
        'cacheReadTokens': 12400,
        'cacheWriteTokens': 300,
        'totalTokens': 18760,
        'firstUsedAt': 1798233000000,
        'lastUsedAt': _todayMs(19, 51, 40),
      },
      {
        'provider': 'ds',
        'model': 'deepseek-v4-pro',
        'calls': 2,
        'inputTokens': 1200,
        'outputTokens': 340,
        'cacheReadTokens': 5600,
        'cacheWriteTokens': 0,
        'totalTokens': 7140,
        'firstUsedAt': 1798233000000,
        'lastUsedAt': 1798285000000,
      },
    ],
  };

  @override
  Future<Map<String, dynamic>> commands() async => {'commands': <dynamic>[]};

  @override
  Future<Map<String, dynamic>> todos() async => {
    'total': 0,
    'done': 0,
    'items': <dynamic>[],
  };

  @override
  Future<Map<String, dynamic>> trajectory({
    String? sessionId,
    bool full = false,
    int? turn,
  }) async {
    return {
      'ok': true,
      'turns': [
        {
          'turn': 1,
          'state': 'done',
          'startedAt': _todayMs(19, 51, 54),
          'endedAt': _todayMs(19, 51, 55),
          'entries': [
            {
              'id': 'k1',
              'kind': 'think',
              'turn': 1,
              'step': 1,
              'output': '先算一下当前时间',
              'timestamp': 1798285914200,
              'state': 'ok',
            },
          ],
        },
        {
          'turn': 2,
          'state': 'done',
          'startedAt': _todayMs(19, 51, 40),
          'endedAt': _todayMs(19, 51, 41),
          'entries': [
            {
              'id': 'u2',
              'kind': 'user',
              'turn': 2,
              'summary': 'hello',
              'output': 'hello',
              'timestamp': _todayMs(19, 51, 40),
            },
            {
              'id': 'k2',
              'kind': 'think',
              'turn': 2,
              'step': 1,
              'output': '用户只是打了个招呼，礼貌回应即可。',
              'timestamp': 1798285900200,
              'state': 'ok',
              'usage': {'input': 1180, 'output': 54, 'total': 1234},
              'tokens': 54,
            },
            {
              'id': 'tool1',
              'kind': 'tool',
              'turn': 2,
              'step': 2,
              'name': 'clock',
              'summary': '查询当前时间',
              'args': '{}',
              'output': '19:47',
              'state': 'ok',
              'timestamp': 1798285900500,
            },
          ],
        },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> version() async => {
    'ok': true,
    'dshVersion': '0.9.5',
    'build': 'build123456789',
    'machine': '测试电脑',
  };

  @override
  Future<Map<String, dynamic>> workspaces({bool refresh = false}) async => {
    'workspaces': [
      {'id': 'w1', 'title': 'default-workspace', 'path': '/home/user/work'},
    ],
  };

  @override
  Future<Map<String, dynamic>> workspaceSessions(
    String workspaceId, {
    int limit = 500,
    bool refresh = false,
  }) async {
    return {
      'pending': 0,
      'sessions': [
        {
          'id': 's1',
          'title': '询问当前时间',
          'workspaceId': workspaceId,
          'createdAt': _todayMs(19, 51, 40),
          'running': false,
        },
      ],
    };
  }

  @override
  Future<ModelLimits> modelLimits({
    required String provider,
    required String model,
  }) async {
    return const ModelLimits(
      provider: 'teleai',
      model: 'xing4.1-preview',
      editable: true,
      source: 'pi-ai-models',
      contextWindow: 128000,
      maxTokens: 32000,
      defaultContextWindow: 1000000,
      defaultMaxTokens: 128000,
    );
  }

  @override
  Future<void> setModel({
    required String provider,
    required String model,
    String? reasoningEffort,
  }) async {
    setModelCalls.add({
      'provider': provider,
      'model': model,
      'reasoningEffort': reasoningEffort,
    });
    if (reasoningEffort != null) effortOverride = reasoningEffort;
  }

  @override
  Future<void> bind(String sessionId) async {}
}

Future<AppState> _boot(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState();
  addTearDown(state.dispose);
  state.booted = true;
  state.account = const Account(
    baseUrl: 'https://dsh.iace.pw',
    deviceId: '1b1655c0b66fcd1e',
    deviceSecret: 'secret',
    machine: 'Z06250013265588',
    keyFp: 'ab12cd34',
  );
  state.api = _FakeApi();
  state.link = LinkState.open;
  await state.loadAllSessions();
  await state.refresh(silent: true);
  await state.loadTurns(force: true);
  await tester.pump();
  return state;
}

Widget _wrap(
  AppState state, {
  ThemeMode mode = ThemeMode.light,
  bool loadFonts = false,
}) {
  final light = buildTheme(Brightness.light);
  final dark = buildTheme(Brightness.dark);
  ThemeData themed(ThemeData t) => t.copyWith(
    textTheme: t.textTheme.apply(fontFamily: loadFonts ? 'NotoCJK' : null),
    appBarTheme: t.appBarTheme.copyWith(
      titleTextStyle: t.appBarTheme.titleTextStyle?.copyWith(
        fontFamily: loadFonts ? 'NotoCJK' : null,
      ),
    ),
  );
  return AppScope(
    state: state,
    child: AnimatedBuilder(
      animation: state,
      builder: (context, _) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: themed(light),
        darkTheme: themed(dark),
        themeMode: mode == ThemeMode.system ? state.themeMode : mode,
        home: state.paired ? const ChatHomePage() : const SettingsPage(),
      ),
    ),
  );
}

Future<void> _settleFrames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> _loadFonts() async {
  final f = FontLoader('NotoCJK');
  for (final path in [
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
  ]) {
    f.addFont(Future.value(ByteData.view(File(path).readAsBytesSync().buffer)));
  }
  await f.load();
  final icons = FontLoader('MaterialIcons');
  icons.addFont(
    Future.value(
      ByteData.view(
        File(
          '/home/user/dev/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        ).readAsBytesSync().buffer,
      ),
    ),
  );
  await icons.load();
}

bool _composerFocused() {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  return ctx.findAncestorWidgetOfExactType<TextField>() != null;
}

Future<void> _tapLowest(WidgetTester tester, Finder finder) async {
  final els = finder.evaluate().toList();
  expect(els, isNotEmpty);
  Element best = els.first;
  double bestY = -1;
  for (final e in els) {
    final dy = tester.getTopLeft(find.byWidget(e.widget)).dy;
    if (dy > bestY) {
      bestY = dy;
      best = e;
    }
  }
  await tester.tap(find.byWidget(best.widget));
}

void main() {
  setUpAll(() async {
    await _loadFonts();
  });

  testWidgets('官方排版：折叠头+用量时间栏，无散落 hello/思考过程，展开收起正常', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    // 模拟完成后客户端本地还留着上一轮的实时轨迹（含 user 回显条目）
    state.trajectory = [
      {'id': 'live-u', 'kind': 'user', 'summary': 'hello', 'output': 'hello'},
      {'id': 'live-t', 'kind': 'think', 'output': '残留的实时思考'},
    ];
    state.notifyListeners();

    await tester.pumpWidget(_wrap(state));
    await _settleFrames(tester);

    expect(tester.takeException(), isNull);
    // 官方折叠头与用量、操作栏
    expect(find.textContaining('已完成，用时'), findsNWidgets(2));
    expect(find.text('用量 1.2K tok'), findsOneWidget);
    expect(find.byTooltip('赞'), findsWidgets);
    expect(find.byTooltip('踩'), findsWidgets);
    expect(find.byTooltip('分享或分支'), findsWidgets);

    // 纯 Chat 模式默认开启：回复下方不再散落灰色 hello 和裸露的思考过程折叠条
    final bareHello = find.byWidgetPredicate(
      (w) => w is Text && w.data == 'hello',
    );
    expect(bareHello, findsNothing);
    expect(find.text('思考过程'), findsNothing);

    // 点视觉最底部那条折叠头（turn 2）展开：能看到时钟工具过程，再点收起
    final lastHeader = find.textContaining('已完成，用时');
    await _tapLowest(tester, lastHeader);
    await _settleFrames(tester);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('clock'), findsWidgets);
    await _tapLowest(tester, find.textContaining('已完成，用时'));
    await _settleFrames(tester);
    expect(find.textContaining('clock'), findsNothing);
  });

  testWidgets('键盘与焦点：点输入框后再开模型弹层/返回，不自动弹回输入框焦点', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(_wrap(state));
    await _settleFrames(tester);

    final fieldFinder = find.widgetWithText(TextField, '发消息');
    await tester.tap(fieldFinder);
    await _settleFrames(tester);
    expect(_composerFocused(), isTrue, reason: '点击输入框后焦点应在输入框');

    await tester.tap(find.byIcon(Icons.auto_awesome));
    await _settleFrames(tester);
    expect(_composerFocused(), isFalse, reason: '打开模型弹层时不应保持输入框焦点');

    await tester.tapAt(const Offset(180, 40));
    await _settleFrames(tester);
    expect(_composerFocused(), isFalse, reason: '关闭模型弹层后焦点不应弹回输入框');
  });

  testWidgets('模型弹层：带底部系统导航栏 inset 与超长列表不出界', (tester) async {
    tester.view.physicalSize = const Size(1220, 2712);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
    tester.view.viewPadding = const FakeViewPadding(bottom: 135); // 45dp 导航栏
    tester.view.padding = const FakeViewPadding(bottom: 135);

    final state = await _boot(tester);
    await tester.pumpWidget(_wrap(state));
    await _settleFrames(tester);

    await tester.tap(find.byIcon(Icons.auto_awesome));
    await _settleFrames(tester);
    expect(tester.takeException(), isNull);

    // 弹层内 ListView 底边不能伸进底部 45dp 系统导航区（2712 - 135 = 2577 物理像素 -> 逻辑 859）
    final logicalH = 2712 / 3;
    final lists = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(ListView),
    );
    expect(lists, findsWidgets);
    final sheetListRect = tester.getRect(lists.last);
    expect(
      sheetListRect.bottom,
      lessThanOrEqualTo(logicalH - 45 + 1),
      reason: '模型列表容器底部不能越过系统导航栏上沿',
    );

    // 再测一个模型很多的分组（强制内部滚动）也不溢出
    await tester.tapAt(const Offset(180, 60));
    await _settleFrames(tester);
    state.models = ModelsInfo(
      available: true,
      current: const ModelRef(provider: 'p', model: 'm99'),
      groups: [
        ModelGroup(
          id: 'p',
          name: '大量模型组',
          models: [
            for (var i = 0; i < 30; i++)
              ModelChoice(id: 'm$i', name: '测试模型-$i'),
          ],
        ),
      ],
    );
    state.notifyListeners();
    await tester.tap(find.byIcon(Icons.auto_awesome));
    await _settleFrames(tester);
    expect(tester.takeException(), isNull);
    expect(sheetListRect.bottom, lessThanOrEqualTo(logicalH - 45 + 1));
  });

  test('外观切换立即同步通知，不等本地持久化完成', () async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState();
    var notified = false;
    state.addListener(() => notified = true);
    final future = state.setThemeMode(ThemeMode.dark);
    expect(state.themeMode, ThemeMode.dark);
    expect(notified, isTrue);
    await future;
    state.dispose();
  });

  testWidgets('账号与数据页：补齐会话/权限/版本/重连入口，权限弹层安全', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: AppScope(state: state, child: const SettingsPage()),
      ),
    );
    await _settleFrames(tester);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('账号与数据'));
    await _settleFrames(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('当前会话'), findsOneWidget);
    final lv = find.widgetWithText(ListView, '这台电脑');
    for (var i = 0; i < 20 && find.text('版本与连接').evaluate().isEmpty; i++) {
      await tester.drag(lv, const Offset(0, -240));
      await tester.pump(const Duration(milliseconds: 90));
    }
    await _settleFrames(tester);
    expect(find.text('版本与连接'), findsOneWidget);
    expect(find.textContaining('v$kAppVersion'), findsWidgets);

    for (var i = 0; i < 20 && find.text('会话权限').evaluate().isEmpty; i++) {
      await tester.drag(lv, const Offset(0, 240));
      await tester.pump(const Duration(milliseconds: 90));
    }
    await _settleFrames(tester);
    await tester.ensureVisible(
      find.byKey(const ValueKey('settings-perm-tile')),
    );
    await tester.tap(find.byKey(const ValueKey('settings-perm-tile')));
    await _settleFrames(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('执行权限'), findsOneWidget);
  });

  testWidgets('设置-通用页：每个模型的用量统计（合计/分模型/零用量/缓存拆分）', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: AppScope(state: state, child: const SettingsPage()),
      ),
    );
    await _settleFrames(tester);
    expect(tester.takeException(), isNull);

    final lv = find.byType(ListView).first;
    for (var i = 0; i < 12 && find.text('各模型用量').evaluate().isEmpty; i++) {
      await tester.drag(lv, const Offset(0, -220));
      await tester.pump(const Duration(milliseconds: 80));
    }
    await _settleFrames(tester);
    expect(find.text('各模型用量'), findsOneWidget);
    expect(find.text('25.9K tok · 9 次调用'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('model-usage-row-teleai/xing4.1-preview')),
    );
    await _settleFrames(tester);
    expect(find.text('18.8K tok'), findsOneWidget);
    expect(find.text('当前'), findsOneWidget, reason: '当前模型要标出来');
    expect(find.text('7 次调用'), findsOneWidget);
    expect(find.textContaining('未缓存输入 5.20K'), findsOneWidget);
    expect(find.textContaining('缓存读 12.4K'), findsOneWidget);
    expect(find.textContaining('输出 860'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('model-usage-row-ds/deepseek-v4.1-flash')),
    );
    await _settleFrames(tester);
    expect(find.text('7.14K tok'), findsOneWidget);
    expect(find.text('未使用'), findsOneWidget, reason: '目录里有但没用过的模型也要列出来');
    expect(tester.takeException(), isNull);
  });

  testWidgets('会话权限：没在电脑上打开时只读展示且不弹空框', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    (state.api as _FakeApi).permReadOnly = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: AppScope(state: state, child: const SettingsPage()),
      ),
    );
    await _settleFrames(tester);
    await tester.tap(find.text('账号与数据'));
    await _settleFrames(tester);
    expect(find.text('只读'), findsWidgets);
    await tester.ensureVisible(
      find.byKey(const ValueKey('settings-perm-tile')),
    );
    await tester.tap(find.byKey(const ValueKey('settings-perm-tile')));
    await _settleFrames(tester);
    expect(find.text('执行权限'), findsOneWidget);
    expect(find.text('只读'), findsWidgets);
    final tile = tester.widget<ListTile>(
      find.byKey(const ValueKey('perm-option-workspace-write')),
    );
    expect(tile.enabled, isFalse);
    await tester.tap(
      find.byKey(const ValueKey('perm-option-workspace-write')),
      warnIfMissed: false,
    );
    await _settleFrames(tester);
    expect(
      find.text('执行权限'),
      findsOneWidget,
      reason: '只读时点选项不应该关掉弹层或假装切成功',
    );
    expect((state.api as _FakeApi).setModelCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('会话权限：没有档位时不弹空弹层，改用提示条', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    (state.api as _FakeApi).permEmpty = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: AppScope(state: state, child: const SettingsPage()),
      ),
    );
    await _settleFrames(tester);
    await tester.tap(find.text('账号与数据'));
    await _settleFrames(tester);
    await tester.ensureVisible(
      find.byKey(const ValueKey('settings-perm-tile')),
    );
    await tester.tap(find.byKey(const ValueKey('settings-perm-tile')));
    await _settleFrames(tester);
    expect(find.text('执行权限'), findsNothing, reason: '不能只弹一个空标题把页面压暗');
    expect(find.text('无法读取权限档位'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('聊天输入栏菱形按钮：开关深度思考并记住上次档位', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    state.models = const ModelsInfo(
      available: true,
      current: ModelRef(
        provider: 'teleai',
        model: 'xing4.1-preview',
        reasoningEffort: 'high',
      ),
      context: ContextUsage(20000, 1000000),
      groups: [
        ModelGroup(
          id: 'teleai',
          name: 'teleai',
          models: [
            ModelChoice(
              id: 'xing4.1-preview',
              name: 'xing4.1-preview',
              efforts: [
                ModelChoice(id: 'off', name: '关闭'),
                ModelChoice(id: 'low', name: '低'),
                ModelChoice(id: 'high', name: '高'),
                ModelChoice(id: 'max', name: '最高'),
              ],
            ),
          ],
        ),
      ],
    );
    final fake = state.api as _FakeApi;
    fake.modelsOverride = state.models;
    fake.effortOverride = 'high';
    await tester.pumpWidget(_wrap(state));
    await _settleFrames(tester);
    expect(find.byIcon(Icons.diamond), findsOneWidget);
    expect(find.byIcon(Icons.diamond_outlined), findsNothing);

    await tester.tap(find.byKey(const ValueKey('deep-thinking-toggle')));
    await _settleFrames(tester);
    expect(fake.setModelCalls.last['reasoningEffort'], 'off');
    expect(state.models.current?.reasoningEffort, 'off');
    expect(find.byIcon(Icons.diamond_outlined), findsOneWidget);
    expect(find.text('已关闭'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('deep-thinking-toggle')));
    await _settleFrames(tester);
    expect(
      fake.setModelCalls.last['reasoningEffort'],
      'high',
      reason: '重新开启要恢复上次档位',
    );
    expect(state.models.current?.reasoningEffort, 'high');
    expect(find.byIcon(Icons.diamond), findsOneWidget);
    expect(find.text('已开启'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏 320dp 官方回复工具栏不溢出', (tester) async {
    tester.view.physicalSize = const Size(320 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    await tester.pumpWidget(_wrap(state));
    await _settleFrames(tester);
    expect(tester.takeException(), isNull);

    await _tapLowest(tester, find.byTooltip('分享或分支'));
    await _settleFrames(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('复制问答内容'), findsOneWidget);
    expect(find.text('分叉出新会话'), findsOneWidget);
  });

  // 用真实中文字体生成视觉核验图（update-goldens 时写出 PNG）
  testWidgets('golden: 官方聊天浅色 / 深色 / 模型弹层 / 账号页', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _boot(tester);
    state.usage.todayMessages = 3;
    state.usage.todayChars = 86;
    await tester.pumpWidget(_wrap(state, loadFonts: true));
    await _settleFrames(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/official_chat_light.png'),
    );

    await tester.pumpWidget(
      _wrap(state, mode: ThemeMode.dark, loadFonts: true),
    );
    await _settleFrames(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/official_chat_dark.png'),
    );

    await tester.pumpWidget(_wrap(state, loadFonts: true));
    await _settleFrames(tester);
    await tester.tap(find.byIcon(Icons.auto_awesome));
    await _settleFrames(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/model_sheet_light.png'),
    );
    await tester.tapAt(const Offset(180, 30));
    await _settleFrames(tester);

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await _settleFrames(tester);
    await tester.tap(find.text('账号与数据'));
    await _settleFrames(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_account.png'),
    );
  });
}
