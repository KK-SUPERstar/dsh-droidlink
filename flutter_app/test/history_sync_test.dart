import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/core/history_store.dart';

List<Map<String, dynamic>> _msgs(int n) => List.generate(n, (i) {
  final role = i.isEven ? 'user' : 'assistant';
  return {
    'role': role,
    'text': '$role 第${i + 1}条',
    'timestamp': 1700000000000 + i * 1000,
  };
});

String _rev(List<Map<String, dynamic>> all) {
  if (all.isEmpty) return '0:0:0';
  return '${all.length}:${all.first['timestamp']}:${all.last['timestamp']}';
}

class _FakeStore extends HistoryStore {
  Map<String, List<Map<String, dynamic>>> cache = {};
  int fullSaves = 0;
  int deltaCalls = 0;
  String lastDeltaRev = '';
  int lastDeltaCount = 0;

  @override
  Future<List<Map<String, dynamic>>> load(String sessionId) async =>
      (cache[sessionId] ?? const [])
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

  @override
  Future<void> save(
    String sessionId,
    List<Map<String, dynamic>> entries, {
    String rev = '',
  }) async {
    fullSaves += 1;
    cache[sessionId] = entries
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  @override
  Future<int> saveDelta(
    String sessionId,
    List<Map<String, dynamic>> entries, {
    String rev = '',
  }) async {
    deltaCalls += 1;
    lastDeltaRev = rev;
    lastDeltaCount = entries.length;
    return entries.length;
  }
}

class _FakeApi extends DshApi {
  _FakeApi() : super(baseUrl: 'https://fake.local');
  List<Map<String, dynamic>> all = const [];
  int tailSize = 120;
  bool failHistoryOnce = false;
  int historyCalls = 0;

  Map<String, dynamic> get _snapshot {
    final tail = all.length > tailSize
        ? all.sublist(all.length - tailSize)
        : all;
    return {
      'boundSessionId': 's1',
      'history': tail,
      'historyRev': _rev(all),
      'historyCount': all.length,
      'historyTruncated': tail.length < all.length,
      'running': false,
      'sessions': [],
    };
  }

  @override
  Future<Snapshot> state() async => Snapshot.from(_snapshot);

  @override
  Future<Map<String, dynamic>> history({
    String? sessionId,
    int sinceTs = 0,
    int? beforeTs,
    int limit = 400,
  }) async {
    historyCalls += 1;
    if (failHistoryOnce) {
      failHistoryOnce = false;
      throw Exception('temporary network down');
    }
    final cap = limit.clamp(1, 2000);
    List<Map<String, dynamic>> picked;
    var truncated = false;
    if (beforeTs != null) {
      picked = all.where((m) => (m['timestamp'] as int) < beforeTs).toList();
      truncated = picked.length > cap;
      if (truncated) picked = picked.sublist(picked.length - cap);
    } else {
      picked = all.where((m) => (m['timestamp'] as int) > sinceTs).toList();
      truncated = picked.length > cap;
      if (truncated) picked = picked.sublist(0, cap);
    }
    return {
      'entries': picked,
      'truncated': truncated,
      'rev': _rev(all),
      'count': all.length,
    };
  }

  @override
  Future<ModelsInfo> models() async => ModelsInfo.unavailable;
  @override
  Future<void> bind(String sessionId) async {}
  @override
  Future<List<dynamic>> pending() async => const [];
  @override
  Future<Map<String, dynamic>> todos() async => const {};
  @override
  Future<Map<String, dynamic>> commands() async => const {};
  @override
  Future<Map<String, dynamic>> permissions() async => const {};
}

Future<AppState> _stateWith(_FakeApi api, _FakeStore store) async {
  HistoryStore.debugOverride = store;
  final state = AppState();
  state.api = api;
  return state;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => HistoryStore.debugOverride = null);

  testWidgets('冷启动：本地已有完整历史时同 rev 不重写整表，也不被快照尾巴覆盖', (tester) async {
    final all = _msgs(300);
    final store = _FakeStore()..cache['s1'] = all;
    final api = _FakeApi()..all = all;
    final state = await _stateWith(api, store);
    addTearDown(state.dispose);

    await state.selectSession('s1');
    await tester.pump(const Duration(milliseconds: 80));

    expect(state.snap.history.length, 300);
    expect(state.snap.history.first['text'], 'user 第1条');
    expect(store.fullSaves, 0, reason: '完整缓存不该被整表重写');
    expect(store.deltaCalls, 1);
    expect(store.lastDeltaCount, 0);
    expect(store.lastDeltaRev, _rev(all));
    expect(api.historyCalls, 0, reason: '本地已齐全，不该再拉历史接口');

    // 下一份相同 rev 的快照：一行都不写。
    await state.refresh(silent: true);
    await tester.pump(const Duration(milliseconds: 30));
    expect(store.deltaCalls, 1);
    expect(api.historyCalls, 0);
    expect(state.snap.history.length, 300);
  });

  testWidgets('冷启动：本地只有尾巴时用 beforeTs 往前翻页补齐，只增量落库', (tester) async {
    final all = _msgs(300);
    final tail = all.sublist(180);
    final store = _FakeStore()..cache['s1'] = tail;
    final api = _FakeApi()..all = all;
    final state = await _stateWith(api, store);
    addTearDown(state.dispose);

    await state.selectSession('s1');
    await tester.pump(const Duration(milliseconds: 80));

    expect(state.snap.history.length, 300);
    expect(state.snap.history.first['text'], 'user 第1条');
    expect(state.snap.history.last['text'], all.last['text']);
    expect(store.fullSaves, 0);
    expect(store.lastDeltaCount, 180);
    expect(store.lastDeltaRev, _rev(all));
    expect(api.historyCalls, 2, reason: '一次 sinceTs 空响应 + 一次 beforeTs 补旧');
  });

  testWidgets('电脑端 replay 还没加载完（服务端条数暂时比本地少）时保留本地完整历史', (tester) async {
    final full = _msgs(300);
    final store = _FakeStore()..cache['s1'] = full;
    final api = _FakeApi()..all = _msgs(5);
    final state = await _stateWith(api, store);
    addTearDown(state.dispose);

    await state.selectSession('s1');
    await tester.pump(const Duration(milliseconds: 80));

    expect(state.snap.history.length, 300, reason: '不能因为快照先只有 5 条就把缓存清掉');
    expect(state.snap.history.first['text'], 'user 第1条');
    expect(store.fullSaves, 0);
    expect(store.lastDeltaCount, 5);
    expect(api.historyCalls, 0);
  });

  testWidgets('增量接口临时失败不降级：下一次刷新继续补齐', (tester) async {
    final all = _msgs(300);
    final store = _FakeStore()..cache['s1'] = all.sublist(180);
    final api = _FakeApi()
      ..all = all
      ..failHistoryOnce = true;
    final state = await _stateWith(api, store);
    addTearDown(state.dispose);

    await state.selectSession('s1');
    await tester.pump(const Duration(milliseconds: 80));
    expect(state.snap.history.length, 120, reason: '第一次网络失败只保留已有部分');

    await state.refresh(silent: true);
    await tester.pump(const Duration(milliseconds: 80));
    expect(state.snap.history.length, 300, reason: '下一次刷新要能续上，而不是永久降级');
  });
}
