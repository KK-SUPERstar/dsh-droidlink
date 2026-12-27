import 'dart:io';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/core/config.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只覆盖「新建会话挑工作区」这条链用到的接口：工作区列表、目录浏览、登记工作区、建会话。
int _todayMs(int h, int m, [int s = 0]) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day, h, m, s).millisecondsSinceEpoch;
}

class _WsFakeApi extends DshApi {
  _WsFakeApi() : super(baseUrl: 'https://fake.local');

  final List<String> calls = [];
  final List<String> createdWorkspaces = [];
  final List<String> createdSessions = [];

  static const _roots = [
    '/',
    '/home',
    '/home/cloud',
    '/home/cloud/proj',
    '/home/cloud/proj/newdir',
  ];

  List<Map<String, String>>? _ancestorsOf(String path) {
    if (!_roots.contains(path)) return null;
    final parts = path.split('/').where((e) => e.isNotEmpty).toList();
    final out = <Map<String, String>>[
      {'name': '/', 'path': '/'},
    ];
    var cur = '';
    for (final part in parts) {
      cur = '$cur/$part';
      out.add({'name': part, 'path': cur});
    }
    return out;
  }

  @override
  Future<Map<String, dynamic>> workspaces({bool refresh = false}) async {
    return {
      'workspaces': [
        {
          'id': 'w1',
          'title': 'default-workspace',
          'path': 'C:\\Users\\cloud_user\\Documents\\default-workspace',
        },
        for (final p in createdWorkspaces)
          {
            'id': 'w-${p.split('/').last}',
            'title': p.split('/').last,
            'path': p,
          },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> browseRoots() async {
    calls.add('roots');
    return {
      'home': '/home/cloud',
      'drives': ['/', 'D:\\'],
      'recent': ['/home/cloud/proj'],
    };
  }

  @override
  Future<Map<String, dynamic>> browse(String path) async {
    calls.add('browse:$path');
    final chain = _ancestorsOf(path);
    if (chain == null) {
      throw DshException('NOT_FOUND', '读不到这个目录，可能是不存在或者没有权限。');
    }
    final dirs = switch (path) {
      '/home/cloud' => [
        {'name': 'proj', 'path': '/home/cloud/proj'},
        {'name': 'docs', 'path': '/home/cloud/docs'},
      ],
      '/home/cloud/proj' => [
        {'name': 'newdir', 'path': '/home/cloud/proj/newdir'},
        {'name': 'sub', 'path': '/home/cloud/proj/sub'},
      ],
      _ => <Map<String, String>>[],
    };
    return {
      'ok': true,
      'path': path,
      'ancestors': chain,
      'dirs': dirs,
      'total': dirs.length,
      'truncated': false,
    };
  }

  @override
  Future<Map<String, dynamic>> makeDirectory(String path, String name) async {
    calls.add('mkdir:$path/$name');
    if (name == 'newdir') {
      throw DshException('BAD_REQUEST', '这个名字已经有一个文件夹了。');
    }
    final target = path == '/home/cloud/proj' && name == 'fresh'
        ? '/home/cloud/proj/newdir'
        : '$path/$name';
    return {'ok': true, 'path': target};
  }

  @override
  Future<Map<String, dynamic>> createWorkspace(String path) async {
    calls.add('createWorkspace:$path');
    createdWorkspaces.add(path);
    return {
      'ok': true,
      'created': true,
      'workspace': {
        'id': 'w-${path.split('/').last}',
        'title': path.split('/').last,
        'path': path,
      },
      'workspaces': (await workspaces())['workspaces'],
    };
  }

  @override
  Future<Map<String, dynamic>> createSession(String workspaceId) async {
    calls.add('createSession:$workspaceId');
    createdSessions.add(workspaceId);
    return {'ok': true, 'sessionId': 's2', 'boundSessionId': 's2'};
  }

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
        'text': '现在是晚上 7:47。',
        'timestamp': _todayMs(19, 51, 55),
        'turn': 1,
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
  Future<ModelsInfo> models() async => const ModelsInfo(
    available: true,
    current: ModelRef(provider: 'teleai', model: 'xing4.1-preview'),
    context: ContextUsage(20000, 1000000),
    groups: [
      ModelGroup(
        id: 'teleai',
        name: 'teleai',
        models: [ModelChoice(id: 'xing4.1-preview', name: 'xing4.1-preview')],
      ),
    ],
  );

  @override
  Future<List<dynamic>> pending() async => const [];

  @override
  Future<Map<String, dynamic>> permissions() async => {
    'options': [
      {'value': 'danger-full-access', 'name': '完全权限'},
    ],
    'currentValue': 'danger-full-access',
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
          'entries': <dynamic>[],
        },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> version() async => {
    'ok': true,
    'dshVersion': '0.9.5',
    'build': 'build123',
    'machine': '测试电脑',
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
}

Future<(AppState, _WsFakeApi)> _boot(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState();
  addTearDown(state.dispose);
  final api = _WsFakeApi();
  state.booted = true;
  state.account = const Account(
    baseUrl: 'https://dsh.iace.pw',
    deviceId: '1b1655c0b66fcd1e',
    deviceSecret: 'secret',
    machine: 'Z06250013265588',
    keyFp: 'ab12cd34',
  );
  state.api = api;
  state.link = LinkState.open;
  await state.loadAllSessions();
  await state.refresh(silent: true);
  await state.loadTurns(force: true);
  await tester.pump();
  return (state, api);
}

Widget _wrap(AppState state, {bool loadFonts = false}) {
  final light = buildTheme(Brightness.light);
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
        home: const ChatHomePage(),
      ),
    ),
  );
}

Future<void> _settleFrames(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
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

Future<void> _openNewSessionSheet(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.menu));
  await _settleFrames(tester);
  await tester.tap(find.text('新建会话'));
  await _settleFrames(tester);
}

Future<void> _openPicker(WidgetTester tester) async {
  await _openNewSessionSheet(tester);
  await tester.tap(find.byKey(const ValueKey('new-session-pick-folder')));
  await _settleFrames(tester);
}

void main() {
  setUpAll(() async {
    await _loadFonts();
  });

  testWidgets('新建会话：从「换个文件夹…」进目录浏览器，进目录/返回/新建文件夹/登记并建会话', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final (state, api) = await _boot(tester);
    await tester.pumpWidget(_wrap(state));
    await _settleFrames(tester);

    // 1) 新建会话弹层：原来只有 default-workspace，现在多出「换个文件夹…」
    await _openNewSessionSheet(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('新建会话'), findsOneWidget);
    expect(find.text('default-workspace'), findsOneWidget);
    expect(find.text('换个文件夹…'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('new-session-pick-folder')),
      findsOneWidget,
    );

    // 2) 点进目录浏览器：第一屏常用位置（主目录 / 最近用过 / 磁盘）
    await tester.tap(find.byKey(const ValueKey('new-session-pick-folder')));
    await _settleFrames(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('选择工作区文件夹'), findsOneWidget);
    expect(find.text('主目录'), findsOneWidget);
    expect(find.text('最近用过'), findsOneWidget);
    expect(find.text('磁盘'), findsNWidgets(2));
    expect(find.byKey(const ValueKey('folder-root-home')), findsOneWidget);
    expect(api.calls, contains('roots'));

    // 3) 进主目录 /home/cloud → 看到 proj / docs 两个文件夹和「就选这个文件夹」
    await tester.tap(find.byKey(const ValueKey('folder-root-home')));
    await _settleFrames(tester);
    expect(find.text('/home/cloud'), findsWidgets);
    expect(find.text('proj'), findsOneWidget);
    expect(find.text('docs'), findsOneWidget);
    expect(find.text('就选这个文件夹'), findsOneWidget);
    expect(find.byKey(const ValueKey('folder-picker-mkdir')), findsOneWidget);

    // 4) 进 proj，再返回上一级回到 /home/cloud，再进来
    await tester.tap(find.text('proj'));
    await _settleFrames(tester);
    expect(find.text('/home/cloud/proj'), findsWidgets);
    expect(find.text('sub'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('folder-picker-back')));
    await _settleFrames(tester);
    expect(api.calls.last, 'browse:/home/cloud');
    await tester.tap(find.text('proj'));
    await _settleFrames(tester);
    expect(api.calls.last, 'browse:/home/cloud/proj');

    // 5) 新建文件夹：重名会原地报错，不吞掉；换个名字成功后直接进新目录
    await tester.tap(find.byKey(const ValueKey('folder-picker-mkdir')));
    await _settleFrames(tester);
    final nameField = find.byKey(const ValueKey('folder-picker-mkdir-name'));
    expect(nameField, findsOneWidget);
    await tester.enterText(nameField, 'newdir');
    await tester.tap(find.byKey(const ValueKey('folder-picker-mkdir-ok')));
    await _settleFrames(tester);
    expect(find.text('这个名字已经有一个文件夹了。'), findsOneWidget);

    await tester.enterText(nameField, 'fresh');
    await tester.tap(find.byKey(const ValueKey('folder-picker-mkdir-ok')));
    await _settleFrames(tester);
    expect(api.calls, contains('mkdir:/home/cloud/proj/fresh'));
    expect(find.text('空文件夹'), findsOneWidget);

    // 6) 返回上一级到 proj，点「就选这个文件夹」：登记工作区 → 新建会话 → 回聊天页
    await tester.tap(find.byKey(const ValueKey('folder-picker-back')));
    await _settleFrames(tester);
    expect(api.calls.last, 'browse:/home/cloud/proj');
    await tester.tap(find.byKey(const ValueKey('folder-picker-choose')));
    await _settleFrames(tester);
    expect(api.calls, contains('createWorkspace:/home/cloud/proj'));
    expect(api.calls, contains('createSession:w-proj'));
    expect(tester.takeException(), isNull);
    // 新工作区已经同步进导航
    expect(state.navWorkspaces.any((w) => w['id'] == 'w-proj'), isTrue);
    expect(find.text('已新建会话'), findsOneWidget);
    // 让 SnackBar 自己走完，避免遗留定时器
    await tester.pump(const Duration(seconds: 3));
    await _settleFrames(tester);
  });

  testWidgets('目录浏览器：读不到常用位置时如实报错并可重试', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final (state, api) = await _boot(tester);
    api.calls.clear();
    // 用子类兜住 roots 失败
    final failing = _FailingRootsApi();
    state.api = failing;
    await tester.pumpWidget(_wrap(state));
    await _settleFrames(tester);

    await _openPicker(tester);
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.byKey(const ValueKey('folder-picker-retry')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('folder-picker-retry')));
    await _settleFrames(tester);
    // 第二次仍失败也照实显示，不会卡死或装成空列表
    expect(find.text('加载失败'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden: 挑工作区目录浏览器', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final (state, _) = await _boot(tester);
    await tester.pumpWidget(_wrap(state, loadFonts: true));
    await _settleFrames(tester);
    await _openPicker(tester);
    await tester.tap(find.byKey(const ValueKey('folder-root-home')));
    await _settleFrames(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/workspace_picker_light.png'),
    );
  });
}

class _FailingRootsApi extends _WsFakeApi {
  @override
  Future<Map<String, dynamic>> browseRoots() async {
    throw DshException('UNAVAILABLE', '这台电脑上的 DSH 没提供目录浏览。');
  }
}
