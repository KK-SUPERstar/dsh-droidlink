import 'dart:io';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/core/model_limits.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LimitsFakeApi extends DshApi {
  _LimitsFakeApi() : super(baseUrl: 'https://fake.local');

  ModelLimits limits = const ModelLimits(
    provider: 'teleai',
    model: 'xing4.1-preview',
    editable: true,
    source: 'pi-ai-models',
    defaultContextWindow: 1000000,
    defaultMaxTokens: 128000,
  );
  int loadCount = 0;
  bool failLoad = false;
  bool failSave = false;
  bool failSwitch = false;
  final List<Map<String, dynamic>> patches = [];
  final List<String> switches = [];
  ModelRef current = const ModelRef(
    provider: 'teleai',
    model: 'xing4.1-preview',
  );

  @override
  Future<Snapshot> state() async => Snapshot.from({
    'boundSessionId': 's1',
    'history': [
      {'role': 'user', 'text': '你好', 'timestamp': 1798285900000},
      {'role': 'assistant', 'text': '你好！', 'timestamp': 1798285901000},
    ],
    'sessions': [
      {
        'id': 's1',
        'title': '你好',
        'running': false,
        'lastActivity': 1798285901000,
        'seq': 1,
      },
    ],
    'running': false,
  });

  static const groups = [
    ModelGroup(
      id: 'deepseek-account',
      name: 'DeepSeek Account',
      models: [ModelChoice(id: 'deepseek-flash', name: 'DeepSeek-V4.1-Flash')],
    ),
    ModelGroup(
      id: 'teleai',
      name: 'teleai',
      models: [ModelChoice(id: 'xing4.1-preview', name: 'xing4.1-preview')],
    ),
  ];

  @override
  Future<ModelsInfo> models() async => ModelsInfo(
    available: true,
    current: current,
    context: const ContextUsage(20000, 1000000),
    groups: groups,
  );

  @override
  Future<ModelLimits> modelLimits({
    required String provider,
    required String model,
  }) async {
    loadCount++;
    if (failLoad) throw DshException('HTTP_503', '这台电脑上的 DSH 没提供模型设置。');
    return limits;
  }

  @override
  Future<ModelLimits> setModelLimits(
    String provider,
    String model,
    Map<String, dynamic> patch,
  ) async {
    patches.add(Map<String, dynamic>.from(patch));
    if (failSave) throw DshException('HTTP_409', '没改成，电脑那边拒绝了。');
    var ctx = limits.contextWindow;
    var out = limits.maxTokens;
    if (patch.containsKey('contextWindow'))
      ctx = patch['contextWindow'] as int?;
    if (patch.containsKey('maxTokens')) out = patch['maxTokens'] as int?;
    limits = ModelLimits(
      provider: limits.provider,
      model: limits.model,
      editable: limits.editable,
      source: limits.source,
      contextWindow: ctx,
      maxTokens: out,
      defaultContextWindow: limits.defaultContextWindow,
      defaultMaxTokens: limits.defaultMaxTokens,
    );
    return limits;
  }

  @override
  Future<void> setModel({
    required String provider,
    required String model,
    String? reasoningEffort,
  }) async {
    switches.add('$provider/$model/${reasoningEffort ?? ''}');
    if (failSwitch) throw DshException('HTTP_503', '电脑那边拒绝了这次模型选择');
    current = ModelRef(
      provider: provider,
      model: model,
      reasoningEffort: reasoningEffort,
    );
  }

  @override
  Future<Map<String, dynamic>> workspaces({bool refresh = false}) async => {
    'workspaces': [
      {'id': 'w1', 'title': 'default-workspace', 'path': 'C:\\work'},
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
          'title': '你好',
          'workspaceId': workspaceId,
          'createdAt': 1798285900000,
          'running': false,
        },
      ],
    };
  }
}

AppState _state(_LimitsFakeApi api) {
  final state = AppState();
  state.booted = true;
  state.api = api;
  state.link = LinkState.open;
  state.models = ModelsInfo(
    available: true,
    current: api.current,
    context: const ContextUsage(20000, 1000000),
    groups: _LimitsFakeApi.groups,
  );
  state.snap = Snapshot.from({
    'boundSessionId': 's1',
    'history': [
      {'role': 'user', 'text': '你好', 'timestamp': 1798285900000},
      {'role': 'assistant', 'text': '你好！', 'timestamp': 1798285901000},
    ],
    'sessions': [
      {
        'id': 's1',
        'title': '你好',
        'running': false,
        'lastActivity': 1798285901000,
        'seq': 1,
      },
    ],
    'running': false,
  });
  return state;
}

Widget _app(AppState state, {bool loadFonts = false}) {
  final light = buildTheme(Brightness.light);
  final themed = loadFonts
      ? light.copyWith(textTheme: light.textTheme.apply(fontFamily: 'NotoCJK'))
      : light;
  return AppScope(
    state: state,
    child: AnimatedBuilder(
      animation: state,
      builder: (context, _) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: themed,
        home: const ChatHomePage(),
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester, {int frames = 12}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> _loadFonts() async {
  final f = FontLoader('NotoCJK');
  for (final path in [
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
  ]) {
    if (File(path).existsSync()) {
      f.addFont(
        Future.value(ByteData.view(File(path).readAsBytesSync().buffer)),
      );
    }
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

Future<_LimitsFakeApi> _openSheet(WidgetTester tester) async {
  final api = _LimitsFakeApi();
  final state = _state(api);
  await tester.pumpWidget(_app(state));
  await _settle(tester);
  await tester.tap(find.byIcon(Icons.auto_awesome));
  await _settle(tester);
  return api;
}

void main() {
  setUpAll(() async {
    await _loadFonts();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('长度写法：128K/1M 解析与格式化', () {
    expect(formatTokenCapacity(128000), '128K');
    expect(formatTokenCapacity(1000000), '1M');
    expect(formatTokenCapacity(131072), '131072');
    expect(formatTokenCapacity(null), '');
    expect(parseTokenCapacity('128K'), 128000);
    expect(parseTokenCapacity(' 1m '), 1000000);
    expect(parseTokenCapacity('1.5M'), 1500000);
    expect(parseTokenCapacity('131,072'), 131072);
    expect(parseTokenCapacity('0'), isNull);
    expect(parseTokenCapacity('abc'), isNull);
    expect(parseTokenCapacity(''), isNull);
  });

  testWidgets('模型弹层：显示当前模型的上下文/输出长度，改快捷档位并恢复默认', (tester) async {
    tester.view.physicalSize = const Size(1220, 2712);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = await _openSheet(tester);
    expect(tester.takeException(), isNull);
    expect(api.loadCount, 1);
    // 模型弹层和会话统计弹窗同一底色：纯白，不再用 M3 的浅紫 surface。
    expect(
      buildTheme(Brightness.light).bottomSheetTheme.modalBackgroundColor,
      Colors.white,
    );
    final sheet = tester.widget<BottomSheet>(find.byType(BottomSheet).first);
    expect(sheet.backgroundColor, Colors.white);
    expect(find.text('模型选项'), findsOneWidget);
    expect(find.text('上下文窗口'), findsOneWidget);
    expect(find.text('最大输出 token 数'), findsOneWidget);
    // 没配过：显示提供商默认值，不显示假装配过
    expect(find.text('默认 1M'), findsOneWidget);
    expect(find.text('默认 128K'), findsOneWidget);

    // 改上下文窗口：选 256K
    await tester.tap(find.byKey(const ValueKey('model-limit-context')));
    await _settle(tester);
    expect(find.text('快捷选择'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('limit-preset-256000')));
    await _settle(tester, frames: 3);
    await tester.tap(find.byKey(const ValueKey('limit-save')));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(api.patches, [
      {'contextWindow': 256000},
    ]);
    expect(find.text('256K'), findsOneWidget);
    expect(find.text('模型选项'), findsOneWidget);

    // 改最大输出：手填 32K
    await tester.tap(find.byKey(const ValueKey('model-limit-output')));
    await _settle(tester);
    await tester.enterText(find.byKey(const ValueKey('limit-input')), '32K');
    await _settle(tester, frames: 3);
    await tester.tap(find.byKey(const ValueKey('limit-save')));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(api.patches.last, {'maxTokens': 32000});
    expect(find.text('32K'), findsOneWidget);

    // 恢复默认：maxTokens 传 null
    await tester.tap(find.byKey(const ValueKey('model-limit-output')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('limit-reset')));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(api.patches.last, {'maxTokens': null});
    expect(api.limits.contextWindow, 256000, reason: '只恢复被点的那一项');
    expect(find.text('默认 128K'), findsOneWidget);
  });

  testWidgets('读取失败可重试；保存失败留在弹层里报错，不假装改成功', (tester) async {
    tester.view.physicalSize = const Size(1220, 2712);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _LimitsFakeApi()..failLoad = true;
    final state = _state(api);
    await tester.pumpWidget(_app(state));
    await _settle(tester);
    await tester.tap(find.byIcon(Icons.auto_awesome));
    await _settle(tester);
    expect(find.text('读取失败'), findsOneWidget);
    expect(find.byKey(const ValueKey('model-limit-context')), findsNothing);

    api.failLoad = false;
    await tester.tap(find.byKey(const ValueKey('model-limits-retry')));
    await _settle(tester);
    expect(find.text('模型选项'), findsOneWidget);
    expect(find.text('默认 1M'), findsOneWidget);

    api.failSave = true;
    await tester.tap(find.byKey(const ValueKey('model-limit-context')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('limit-preset-128000')));
    await _settle(tester, frames: 3);
    await tester.tap(find.byKey(const ValueKey('limit-save')));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('没改成'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('limit-save')),
      findsOneWidget,
      reason: '保存失败不能关掉编辑器',
    );
    expect(api.limits.contextWindow, isNull);

    api.failSave = false;
    await tester.tap(find.byKey(const ValueKey('limit-save')));
    await _settle(tester);
    expect(find.text('128K'), findsOneWidget);
    expect(api.limits.contextWindow, 128000);
  });

  testWidgets('手填非法长度被拦住；不可编辑的模型如实说明', (tester) async {
    tester.view.physicalSize = const Size(1220, 2712);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = await _openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('model-limit-context')));
    await _settle(tester);
    await tester.enterText(find.byKey(const ValueKey('limit-input')), 'abc');
    await _settle(tester, frames: 3);
    await tester.tap(find.byKey(const ValueKey('limit-save')));
    await _settle(tester);
    expect(find.text('格式无效'), findsOneWidget);
    expect(api.patches, isEmpty);
    // 清空后保存也拦住
    await tester.enterText(find.byKey(const ValueKey('limit-input')), '');
    await _settle(tester, frames: 3);
    await tester.tap(find.byKey(const ValueKey('limit-save')));
    await _settle(tester);
    expect(find.text('请输入长度'), findsOneWidget);
    expect(api.patches, isEmpty);
    // 关掉编辑器与模型弹层
    Navigator.of(tester.element(find.byKey(const ValueKey('limit-input'))))
        .pop();
    await _settle(tester);
    Navigator.of(tester.element(find.text('模型选项'))).pop();
    await _settle(tester);

    // 提供商没开放（editable=false）：显示说明，不给可点的行
    api.limits = const ModelLimits(
      provider: 'teleai',
      model: 'xing4.1-preview',
      editable: false,
    );
    await tester.tap(find.byIcon(Icons.auto_awesome));
    await _settle(tester);
    expect(find.text('不可设置'), findsOneWidget);
    expect(find.byKey(const ValueKey('model-limit-context')), findsNothing);
  });

  testWidgets('在模型弹层点另一个模型：不关窗，勾立刻移过去，选项跟着换新模型，失败会提示并回退', (tester) async {
    tester.view.physicalSize = const Size(1220, 2712);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _LimitsFakeApi();
    final state = _state(api);
    await tester.pumpWidget(_app(state));
    await _settle(tester);
    await tester.tap(find.byIcon(Icons.auto_awesome));
    await _settle(tester);
    expect(api.loadCount, 1);

    // 点 DeepSeek-V4.1-Flash：窗口不关、勾移到新模型、模型选项立刻跟着换成新模型并可继续设置
    await tester.tap(
      find.byKey(
        const ValueKey('model-option-deepseek-account/deepseek-flash'),
      ),
    );
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(BottomSheet), findsOneWidget, reason: '选完模型不能自动关窗');
    expect(api.switches, ['deepseek-account/deepseek-flash/']);
    expect(state.models.current?.provider, 'deepseek-account');
    expect(state.models.current?.model, 'deepseek-flash');
    final newTile = find.byKey(
      const ValueKey('model-option-deepseek-account/deepseek-flash'),
    );
    final oldTile = find.byKey(
      const ValueKey('model-option-teleai/xing4.1-preview'),
    );
    expect(
      find.descendant(of: newTile, matching: find.byIcon(Icons.check)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: oldTile, matching: find.byIcon(Icons.check)),
      findsNothing,
    );
    expect(find.text('模型选项'), findsOneWidget);
    expect(find.byKey(const ValueKey('model-limit-context')), findsOneWidget);
    expect(api.loadCount, 2, reason: '切完模型要马上读新模型的长度设置');

    // 不用重开弹层，直接点上下文窗口就能进编辑页
    await tester.tap(find.byKey(const ValueKey('model-limit-context')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('limit-preset-256000')), findsOneWidget);
    await tester.tapAt(const Offset(180, 40)); // 关掉长度编辑页
    await _settle(tester);
    await tester.tapAt(const Offset(180, 40)); // 关掉模型弹层
    await _settle(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byKey(const ValueKey('composer-model')), findsOneWidget);
    expect(find.textContaining('DeepSeek Account · deepseek-flash'), findsNothing);

    // 切换失败：退回原来的模型，弹层不关，并弹出可见提示
    api.failSwitch = true;
    await tester.tap(find.byIcon(Icons.auto_awesome));
    await _settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('model-option-teleai/xing4.1-preview')),
    );
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('切换失败'), findsOneWidget);
    expect(
      state.models.current?.model,
      'deepseek-flash',
      reason: '失败了就得退回原来的模型',
    );
    expect(
      find.descendant(of: newTile, matching: find.byIcon(Icons.check)),
      findsOneWidget,
    );
    expect(find.text('模型选项'), findsOneWidget);
    await _settle(tester, frames: 48); // 等 SnackBar 自己收掉，别留 pending timer
  });

  testWidgets('golden: 模型长度设置弹层与编辑页（浅色）', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _LimitsFakeApi()
      ..limits = const ModelLimits(
        provider: 'teleai',
        model: 'xing4.1-preview',
        editable: true,
        source: 'pi-ai-models',
        contextWindow: 256000,
        defaultContextWindow: 1000000,
        defaultMaxTokens: 128000,
      );
    final state = _state(api);
    await tester.pumpWidget(_app(state, loadFonts: true));
    await _settle(tester);
    await tester.tap(find.byIcon(Icons.auto_awesome));
    await _settle(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/model_limits_sheet_light.png'),
    );

    await tester.tap(find.byKey(const ValueKey('model-limit-context')));
    await _settle(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/model_limits_editor_light.png'),
    );
    expect(tester.takeException(), isNull);
  });
}
