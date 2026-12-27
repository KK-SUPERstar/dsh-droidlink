import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'config.dart';
import 'history_store.dart';
import 'model_limits.dart';
import 'model_usage.dart';
import 'native_bridge.dart';
import 'notifications.dart';
import 'session_stats.dart';
import 'sse.dart';
import 'usage.dart';

enum LinkState { offline, connecting, open, reconnecting, error }

/// 一条排队中的消息：当前任务还没结束时先存在本地，结束后按顺序自动发出去。
class QueuedMessage {
  final String id;
  final String text;
  final List<String> uploadIds;
  final String? sessionId;

  const QueuedMessage({
    required this.id,
    required this.text,
    this.uploadIds = const [],
    this.sessionId,
  });
}

class AppState extends ChangeNotifier {
  final AccountStore store = AccountStore();

  Account? account;
  DshApi? api;
  SseConnection? _sse;

  Snapshot snap = Snapshot.empty;
  ModelsInfo models = ModelsInfo.unavailable;

  /// 当前会话的官方统计（底栏一行 + 详情小窗）。ValueNotifier 单独通知：
  /// 流式输出每帧 notifyListeners 时只重建底栏，不重建整页。
  final ValueNotifier<SessionStats?> sessionStatsNotifier =
      ValueNotifier<SessionStats?>(null);
  SessionStats? _rawSessionStats;
  String _sessionStatsSid = '';
  Timer? _statsTimer;
  bool _statsFetching = false;
  bool _statsPending = false;
  bool _statsUnsupported = false;
  DateTime? _statsLastAt;

  /// 模型长度设置的内存缓存（provider/model → 上次读到的值）。
  /// 弹层再打开时先用缓存立刻画出来，后台再对一次电脑端，不让人干等转圈。
  final Map<String, ModelLimits> modelLimitCache = {};

  /// 每个模型上次开着深度思考时的强度，关掉再开时恢复。
  final Map<String, String> _lastThinkingEffort = {};
  UsageMeter usage = UsageMeter.blank();

  /// 电脑端推过来的分层过程：think / say / tool 条目（当前绑定会话）。
  /// 这是 v1 SSE 的 `trajectory` 增量帧合并后的本地视图。
  List<Map<String, dynamic>> trajectory = [];
  String trajectoryState = '';

  /// 服务端按轮归好的轨迹组：`{turn, state, reason, entries, startedAt, endedAt}`。
  /// 用来画官方那种「已完成，用时 X 秒」折叠条、每轮过程明细和 token 用量。
  List<Map<String, dynamic>> turnGroups = const [];
  bool turnsLoading = false;
  DateTime _turnsFetchedAt = DateTime.fromMillisecondsSinceEpoch(0);
  String _turnsSid = '';
  final Map<String, Future<void>> _turnDetailInflight = {};

  /// loadTurns 的 single-flight：同一会话的并发调用只发一次 /trajectory，
  /// 后面来的直接搭车（refresh 内部 + selectSession/设置页显式 force 的重复请求根除）。
  final Map<String, Future<void>> _turnsInflight = {};
  String? trajectoryReason;

  /// ---- 历史对账（2026-12-27 性能改造）----
  /// 服务端快照只带最近一段 + historyRev 指纹；本地维护**完整**合并历史，
  /// rev 没变就一行 SQLite 都不写，变了才按 sinceTs 增量拉 + upsert 落库。
  String _historyRev = '';
  String _historySid = '';
  String _historyTargetRev = '';
  int _historyTargetCount = 0;
  int? _historyForwardFromTs;
  bool _historyDirty = false;
  Future<void>? _historyInflight;
  int _historyEpoch = 0;

  /// 增量接口被旧服务端拒绝过一次：之后把每个快照当全量收（降级兼容）。
  bool _historyApiBroken = false;

  /// refresh 的 single-flight（按会话）。
  final Map<String, Future<void>> _refreshInflight = {};

  /// selectSession 的世代号：快速连切时作废上一个会话的在途响应。
  int _selectEpoch = 0;

  /// loadAllSessions 的 single-flight。
  Future<void>? _loadAllSessionsInflight;

  /// 正在流式生成的工具调用参数（`trajectory-live` kind=tool）。
  String liveToolName = '';
  String liveToolArgs = '';

  /// 任务运行期间新发的消息先排在这里；当前一轮结束后自动逐条发送。
  final List<QueuedMessage> messageQueue = [];
  int _queueSeq = 0;
  bool _drainingQueue = false;
  Timer? _queueTimer;

  bool get isBusy => snap.running || sending;

  /// 把一条消息放入队列（已在运行或正在提交时使用）。
  void enqueueMessage(String text, {List<String> uploadIds = const []}) {
    final trimmed = text.trim();
    if (trimmed.isEmpty && uploadIds.isEmpty) return;
    _queueSeq += 1;
    messageQueue.add(
      QueuedMessage(
        id: 'q$_queueSeq',
        text: trimmed,
        uploadIds: List<String>.unmodifiable(uploadIds),
        sessionId: snap.boundSessionId,
      ),
    );
    notifyListeners();
  }

  void removeQueuedMessage(String id) {
    final before = messageQueue.length;
    messageQueue.removeWhere((m) => m.id == id);
    if (messageQueue.length != before) notifyListeners();
  }

  void clearMessageQueue() {
    if (messageQueue.isEmpty) return;
    messageQueue.clear();
    notifyListeners();
  }

  void _scheduleQueueDrain() {
    if (_stateDisposed || messageQueue.isEmpty) return;
    _queueTimer?.cancel();
    // 给服务端状态落定和 UI 展示留一点缓冲，避免刚 reply 就抢在 running=false 前发送。
    _queueTimer = Timer(const Duration(milliseconds: 300), () {
      _queueTimer = null;
      unawaited(_drainMessageQueue());
    });
  }

  Future<void> _drainMessageQueue() async {
    if (_stateDisposed || _drainingQueue || sending || snap.running) return;
    if (pending.isNotEmpty || messageQueue.isEmpty) return;
    final item = messageQueue.first;
    final sid = snap.boundSessionId;
    if (item.sessionId != null &&
        item.sessionId!.isNotEmpty &&
        item.sessionId != sid) {
      return;
    }
    _drainingQueue = true;
    messageQueue.removeAt(0);
    notifyListeners();
    try {
      final ok = await _sendNow(item.text, uploadIds: item.uploadIds);
      if (!ok && !_stateDisposed) {
        // 发送失败不丢消息：放回队首，等用户重试或下一轮完成。
        messageQueue.insert(0, item);
        notifyListeners();
      }
    } finally {
      _drainingQueue = false;
    }
  }

  DateTime? get lastEventAt =>
      _lastEventAt.millisecondsSinceEpoch > 0 ? _lastEventAt : null;

  /// 端到端延迟：手机 → 公网隧道 → 电脑 → 回来的一个来回毫秒数。
  int? latencyMs;
  DateTime? latencyAt;
  bool latencyMeasuring = false;
  Timer? _latencyTimer;

  /// 流式 token 合并：SSE 一秒可能来几十条 delta，最多 16ms 通知一次 UI，
  /// 避免每个 token 都触发整页 build 把滚动/动画挤掉帧。
  Timer? _notifyTimer;
  bool _notifyPending = false;

  void _scheduleNotify() {
    if (_stateDisposed || _notifyPending) return;
    _notifyPending = true;
    _notifyTimer ??= Timer(const Duration(milliseconds: 16), () {
      _notifyTimer = null;
      _notifyPending = false;
      if (!_stateDisposed) notifyListeners();
    });
  }

  void _cancelScheduledNotify() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _notifyPending = false;
  }

  Future<void> measureLatency({bool notify = true}) async {
    final client = api;
    if (client == null || latencyMeasuring) return;
    latencyMeasuring = true;
    final sw = Stopwatch()..start();
    try {
      await client.streamState();
      sw.stop();
      latencyMs = sw.elapsedMilliseconds;
      latencyAt = DateTime.now();
    } catch (_) {
      sw.stop();
    } finally {
      latencyMeasuring = false;
      if (notify && !_stateDisposed) notifyListeners();
    }
  }

  LinkState link = LinkState.offline;
  String? linkDetail;
  String? lastError;
  bool booted = false;
  bool sending = false;

  /// 任务输出完成时用系统通知推出来（后台或不在对话页时）；可在设置里关。
  bool notifyOnDone = true;
  bool appForeground = true;
  bool chatVisible = false;
  DateTime? _backgroundedAt;
  String _lastNotifiedKey = '';

  /// 电脑那头正等着人拍板的事：工具审批、要人回答的问题。
  /// 这两样不接，手机就只是个「能说话但管不了事」的窗口——所以每次状态一变都跟一次。
  List<Map<String, dynamic>> pending = const [];

  /// SSE `question` / `approval` 事件带下来的题目原文、选项、工具名、命令原文。
  /// `/pending` 清单只有编号、没有正文（电脑端刻意不在清单里放题目内容）。
  final Map<String, Map<String, dynamic>> pendingDetail = {};
  DateTime _pendingAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 电脑那头这份会话的待办清单（/api/v1/todos）：总数、已完成、条目。
  List<Map<String, dynamic>> todoItems = const [];
  int todoTotal = 0;
  int todoDone = 0;
  String todoLine = '';
  DateTime _todoAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _heartbeat;
  Timer? _probe;
  Timer? _turnWatch;
  int _turnWatchTicks = 0;
  DateTime _openedAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastEventAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _resyncing = false;
  String? _hubEpoch;

  /// 斜杠指令（电脑自己的指令账本，不是我们写死的）。
  List<Map<String, dynamic>> commands = const [];

  /// 权限档位：电脑当前这条会话有哪几档、现在是哪一档。
  List<Map<String, dynamic>> permOptions = const [];
  String permCurrent = '';
  bool permAvailable = false;

  /// 会话没在电脑上打开时只能只读展示档位（见服务端 dormantPermissions）。
  bool permReadOnly = false;
  String permReason = '';

  /// 全机按模型汇总的 token 用量（设置页「各模型用量」）。
  ModelUsageReport? modelUsage;
  bool modelUsageLoading = false;
  String? modelUsageError;

  /// 纯 Chat 模式：只留对话，把命令、工具、轨迹这些过程气泡藏起来。
  bool pureChat = true;
  ThemeMode themeMode = ThemeMode.system;

  /// 本地锁：锁定的会话每次打开都要先过本机生物识别。
  String? chatLockSessionId;

  Future<void> setChatLock(String sessionId) async {
    if (sessionId.isEmpty) return;
    chatLockSessionId = sessionId;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('dsh.chatLockSession', sessionId);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> clearChatLock() async {
    chatLockSessionId = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('dsh.chatLockSession');
    } catch (_) {}
    notifyListeners();
  }

  // ---- 电脑上的全部会话（工作区 → 会话树）----
  // 以前抽屉只列 `snap.sessions`，那是插件进程起来之后在事件流里见过的会话，
  // 电脑一重启就只剩今天新开的几条。真正的「所有会话」在电脑的会话库里：
  // 先列工作区，再逐个工作区把会话取回来（含归档、不按日期过滤）。
  List<Map<String, dynamic>> navWorkspaces = const [];
  final Map<String, List<Map<String, dynamic>>> _wsSessions = {};
  final Map<String, int> _wsPending = {};
  bool sessionsLoading = false;
  bool sessionsLoaded = false;
  String? sessionsError;
  int _sessionsEpoch = 0;

  /// 会话列表的独立通知源（抽屉/搜索只订阅它，见 main.dart 的 SessionListScope）：
  /// 流式 token、live 文本这类每帧通知不再重建整个抽屉（审计 P1）。
  final ChangeNotifier sessionListNotifier = ChangeNotifier();

  /// 只通知会话列表订阅者（navWorkspaces/_wsSessions/加载态变化时调）。
  void _notifySessionList() {
    if (!_stateDisposed) sessionListNotifier.notifyListeners();
  }

  /// 电脑上全部会话摊平后的一份，带工作区名；置顶在前，归档沉底，其余按时间新→旧。
  List<Map<String, dynamic>> get allSessions {
    final out = <Map<String, dynamic>>[];
    for (final w in navWorkspaces) {
      final id = (w['id'] ?? '').toString();
      for (final s in _wsSessions[id] ?? const <Map<String, dynamic>>[]) {
        out.add({
          ...s,
          'workspaceId': id,
          'workspaceTitle': (w['title'] ?? '').toString(),
        });
      }
    }
    out.sort((a, b) {
      final aa = a['archived'] == true;
      final ab = b['archived'] == true;
      if (aa != ab) return aa ? 1 : -1;
      final pa = a['pinned'] == true;
      final pb = b['pinned'] == true;
      if (pa != pb) return pa ? -1 : 1;
      final ca = (a['createdAt'] as num?)?.toInt() ?? 0;
      final cb = (b['createdAt'] as num?)?.toInt() ?? 0;
      return cb.compareTo(ca);
    });
    return out;
  }

  /// 把电脑上所有工作区的所有会话取回来。`refresh` 绕过电脑那边 30 秒的缓存。
  Future<void> loadAllSessions({bool refresh = false}) async {
    final client = api;
    if (client == null) return;
    // single-flight：抽屉下拉/设置页/新建会话叠在一起时只跑一份。
    final inflight = _loadAllSessionsInflight;
    if (inflight != null) return inflight;
    final fut = _loadAllSessionsInner(refresh);
    _loadAllSessionsInflight = fut;
    try {
      await fut;
    } finally {
      _loadAllSessionsInflight = null;
    }
  }

  Future<void> _loadAllSessionsInner(bool refresh) async {
    final client = api;
    if (client == null) return;
    final epoch = ++_sessionsEpoch;
    sessionsLoading = true;
    sessionsError = null;
    notifyListeners();
    _notifySessionList();
    try {
      final data = await client.workspaces(refresh: refresh);
      if (epoch != _sessionsEpoch) return;
      navWorkspaces = ((data['workspaces'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
      _notifySessionList();
      final ids = navWorkspaces
          .map((w) => (w['id'] ?? '').toString())
          .where((e) => e.isNotEmpty)
          .toList();
      // 每批 4 个并发：工作区多的机器上几十个同时读日志会把电脑拖慢。
      for (var i = 0; i < ids.length; i += 4) {
        final batch = ids.sublist(i, i + 4 > ids.length ? ids.length : i + 4);
        final got = await Future.wait(
          batch.map((id) async {
            try {
              return MapEntry(
                id,
                await client.workspaceSessions(
                  id,
                  limit: 500,
                  refresh: refresh,
                ),
              );
            } catch (_) {
              return MapEntry(id, const <String, dynamic>{});
            }
          }),
        );
        if (epoch != _sessionsEpoch) return;
        for (final e in got) {
          _applyWsSessions(e.key, e.value);
        }
      }
      sessionsLoading = false;
      sessionsLoaded = true;
      // 落一份本地缓存：下次冷启动/断网，抽屉先铺这份（local-first）。
      unawaited(HistoryStore.instance.saveSessions(allSessions));
      notifyListeners();
      _pollTitles(epoch, client, ids, 0);
    } catch (e) {
      if (epoch != _sessionsEpoch) return;
      sessionsLoading = false;
      sessionsError = _humanize(e);
      notifyListeners();
      _notifySessionList();
    }
  }

  void _applyWsSessions(String id, Map<String, dynamic> data) {
    _wsSessions[id] = ((data['sessions'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    _wsPending[id] = data['pending'] is num
        ? (data['pending'] as num).toInt()
        : 0;
    _notifySessionList();
  }

  /// 电脑读完冷会话的标题需要几秒到十几秒（后台在扫日志）。有 pending 就隔 1.5 秒
  /// 再问一次，直到归零；最多补 20 次，之后不再打扰电脑。
  void _pollTitles(int epoch, DshApi client, List<String> ids, int attempt) {
    if (attempt >= 20) return;
    final waiting = ids.where((id) => (_wsPending[id] ?? 0) > 0).toList();
    if (waiting.isEmpty) return;
    Timer(const Duration(milliseconds: 1500), () async {
      if (epoch != _sessionsEpoch) return;
      for (final id in waiting) {
        try {
          final d = await client.workspaceSessions(id, limit: 500);
          if (epoch != _sessionsEpoch) return;
          _applyWsSessions(id, d);
        } catch (_) {
          _wsPending[id] = 0;
        }
      }
      notifyListeners();
      _pollTitles(epoch, client, ids, attempt + 1);
    });
  }

  void _patchSessionLocal(String sessionId, Map<String, dynamic> patch) {
    for (final rows in _wsSessions.values) {
      for (final s in rows) {
        if (s['id'] == sessionId) s.addAll(patch);
      }
    }
    _notifySessionList();
  }

  bool get paired => account != null;

  Future<void> boot() async {
    final prefs = await SharedPreferences.getInstance();
    pureChat = prefs.getBool('dsh.pureChat') ?? true;
    notifyOnDone = prefs.getBool('dsh.notifyOnDone') ?? true;
    themeMode = switch (prefs.getString('dsh.theme')) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    // 本地读并行化：用量和账号各读各的，别串行等两遍磁盘。
    final local = await Future.wait<Object?>([UsageMeter.load(), store.load()]);
    usage = local[0] as UsageMeter;
    account = local[1] as Account?;
    chatLockSessionId = prefs.getString('dsh.chatLockSession');
    if (account != null) _buildApi();
    // 先出首屏：账号和主题（本地 prefs）就绪就立刻渲染。缓存历史读库、
    // 网络刷新、连流全部放到首帧之后，冷启动不再被磁盘/HTTP 往返卡在转圈页。
    booted = true;
    notifyListeners();
    if (account != null) {
      final lastSid = prefs.getString('dsh.lastHistorySid') ?? '';
      // local-first：先把上次会话的缓存历史铺出来，再在后台把它重新绑回电脑端；
      // 这样对话页默认就是用户上次看的那个会话，不会被电脑端全局绑定抢走。
      unawaited(() async {
        if (lastSid.isNotEmpty) {
          await _restoreCachedHistory(lastSid);
          await _paintCachedSessions();
          await selectSession(lastSid, skipCacheLoad: true);
        } else {
          await _paintCachedSessions();
          await refresh(silent: true);
        }
      }());
      unawaited(loadAllSessions());
      _connect();
      if (notifyOnDone) {
        unawaited(
          Future<void>.delayed(
            const Duration(seconds: 2),
            NotificationService.requestPermission,
          ),
        );
      }
    }
  }

  /// 首帧之后再从 SQLite 铺上次会话的缓存历史，读完通知刷新。
  Future<void> _restoreCachedHistory(String lastSid) async {
    final cached = await HistoryStore.instance.load(lastSid);
    if (cached.isEmpty || _stateDisposed) return;
    _historySid = lastSid;
    _historyRev = '';
    final clean = _collapseAssistantDuplicates(cached);
    snap = snap.copyWith(
      boundSessionId: lastSid,
      history: clean,
      historyCount: clean.length,
    );
    notifyListeners();
  }

  /// 把 SQLite 里缓存的工作区/会话树铺进导航（冷启动第一屏、断网兜底）。
  Future<void> _paintCachedSessions() async {
    if (_stateDisposed) return;
    final cached = await HistoryStore.instance.loadSessions();
    if (cached.isEmpty || _stateDisposed) return;
    final byWs = <String, List<Map<String, dynamic>>>{};
    final wsOrder = <String>[];
    final wsTitles = <String, String>{};
    for (final s in cached) {
      final ws = (s['workspaceId'] ?? '').toString();
      final title = (s['workspaceTitle'] ?? '').toString();
      if (title.isNotEmpty) wsTitles[ws] = title;
      if (ws.isEmpty) continue;
      if (!byWs.containsKey(ws)) {
        byWs[ws] = [];
        wsOrder.add(ws);
      }
      byWs[ws]!.add(s);
    }
    if (wsOrder.isEmpty || _stateDisposed) return;
    navWorkspaces = [
      for (final id in wsOrder) {'id': id, 'title': wsTitles[id] ?? ''},
    ];
    _wsSessions.addAll(byWs.map((k, v) => MapEntry(k, v)));
    notifyListeners();
    _notifySessionList();
  }

  void _buildApi() {
    api?.close();
    api = DshApi(baseUrl: account!.baseUrl, credential: account!.credential);
  }

  Future<void> pair({
    required String baseUrl,
    required String grant,
    String? name,
  }) async {
    lastError = null;
    final candidate = DshApi(baseUrl: baseUrl);
    try {
      final result = await candidate.nativePair(
        grant,
        name: name ?? 'Flutter 客户端',
      );
      account = result.account;
      await store.save(result.account);
      _buildApi();
      await refresh();
      unawaited(loadAllSessions());
      _connect();
      if (notifyOnDone) unawaited(NotificationService.requestPermission());
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
      rethrow;
    } finally {
      candidate.close();
      notifyListeners();
    }
  }

  /// 快照进内存（refresh 与 SSE `state` 事件共用）。
  ///
  /// 服务端快照只带**最近一段**历史 + `historyRev` 指纹（每条广播都发整份的
  /// 代价太长，2026-12-27 改造）。本地维护合并好的完整历史：
  ///   - rev 没变 → **一行 SQLite 都不写**，快照的尾巴也不覆盖本地完整历史；
  ///   - rev 变了 → 尾巴对得上就增量续追；对不上（历史被重写/截断/换分支）→
  ///     清空本地、全量重拉；旧服务端（无 historyRev）→ 快照即全量，直接收下。
  void _applySnapshot(Snapshot incoming) {
    final sid = incoming.boundSessionId ?? '';
    if (sid.isNotEmpty && sid != _sessionStatsSid) {
      _sessionStatsSid = sid;
      _rawSessionStats = null;
      _statsTimer?.cancel();
      _statsTimer = null;
      _statsPending = false;
      _statsLastAt = null;
      // 上下文是会话级字段：换会话先丢掉上一个会话的百分比，等新快照补回来。
      models = ModelsInfo(
        available: models.available,
        current: models.current,
        groups: models.groups,
      );
      _publishSessionStats();
    }
    final rev = incoming.historyRev;
    if (sid.isEmpty) {
      snap = incoming;
      return;
    }

    // 旧服务端（无 historyRev）：快照里就是完整历史，直接收下并全量落库。
    if (rev.isEmpty) {
      if (sid != _historySid) {
        _historyEpoch++;
        _historyInflight = null;
        _historySid = sid;
      }
      _historyRev = _revOf(incoming.history);
      _historyTargetRev = _historyRev;
      _historyTargetCount = incoming.history.length;
      _historyDirty = false;
      snap = incoming;
      unawaited(
        HistoryStore.instance.save(sid, incoming.history, rev: _historyRev),
      );
      _rememberLastSid(sid);
      return;
    }

    // 旧服务端连增量接口都没有（降级模式）：只信快照，等回前台/升级后再重试。
    if (_historyApiBroken) {
      snap = incoming;
      return;
    }

    final targetCount = incoming.historyCount > 0
        ? incoming.historyCount
        : incoming.history.length;
    final oldSid = _historySid;
    final sameSid = sid == oldSid;
    // 换会话时绝不能把上一个会话的历史混进来；只有同一会话才做本地合并。
    final localBefore = sameSid
        ? List<Map<String, dynamic>>.from(snap.history)
        : <Map<String, dynamic>>[];
    final oldLastTs = localBefore.isEmpty ? null : _tsOf(localBefore.last);

    if (sid != oldSid) {
      _historyEpoch++;
      _historyInflight = null;
      _historyDirty = false;
      _historySid = sid;
      _historyRev = '';
    }

    // rev 没变且上一轮对账已完成：保留本地完整历史，快照尾巴不覆盖它。
    if (sid == _historySid &&
        rev == _historyRev &&
        _historyInflight == null &&
        localBefore.length >= targetCount) {
      snap = incoming.copyWith(
        history: localBefore,
        historyCount: localBefore.length,
      );
      return;
    }

    final merged = _mergeHistory(localBefore, incoming.history);
    // 本地比当前服务端还多：最常见的是电脑端刚醒、完整记录 replay 还在加载（快照先只带
    // 内存里那几条），也可能是电脑端历史真的被改写。无论哪种都**保留本地完整历史**，
    // 只把快照尾巴增量 upsert 落库；等服务端条数追上来 rev 变化后再正常对账。
    if (sameSid && targetCount > 0 && merged.length > targetCount) {
      _historyTargetRev = rev;
      _historyTargetCount = merged.length;
      _historyForwardFromTs = oldLastTs;
      _historyDirty = false;
      _historyRev = rev;
      snap = incoming.copyWith(history: merged, historyCount: merged.length);
      unawaited(
        HistoryStore.instance.saveDelta(sid, incoming.history, rev: rev),
      );
      return;
    }

    _historyTargetRev = rev;
    _historyTargetCount = targetCount;
    _historyForwardFromTs = oldLastTs;
    _historyDirty = true;
    if (!sameSid) _historySid = sid;
    snap = incoming.copyWith(history: merged, historyCount: targetCount);
    _kickHistoryReconcile();
  }

  int? _tsOf(Map<String, dynamic> e) {
    final t = e['timestamp'];
    if (t is num) return t.toInt();
    return int.tryParse('${t ?? ''}');
  }

  /// 把 incoming 合并进 local：按 role+正文+时间戳去重，按时间戳插到正确位置。
  ///
  /// 服务端历史里的回复用事件时间，SSE reply 可能用广播时间（Date.now），
  /// 两边差几毫秒但正文相同；只按时戳去重会漏，所以相邻的 assistant 同文再兜一层。
  List<Map<String, dynamic>> _mergeHistory(
    List<Map<String, dynamic>> local,
    List<Map<String, dynamic>> incoming,
  ) {
    final merged = _collapseAssistantDuplicates(local);
    final seen = <String>{for (final m in merged) _historyKey(m)};
    for (final e in incoming) {
      final key = _historyKey(e);
      if (seen.contains(key)) continue;
      seen.add(key);
      final ts = _tsOf(e);
      final idx = ts == null ? merged.length : _insertionIndex(merged, ts);
      if (_isAssistant(e)) {
        if (idx > 0 && _sameAssistantText(merged[idx - 1], e)) {
          _syncAssistantTimestamp(merged[idx - 1], e);
          continue;
        }
        if (idx < merged.length && _sameAssistantText(merged[idx], e)) {
          _syncAssistantTimestamp(merged[idx], e);
          continue;
        }
      }
      merged.insert(idx, e);
    }
    return merged;
  }

  static bool _isAssistant(Map<String, dynamic> e) =>
      (e['role'] ?? '').toString() == 'assistant';

  static String _textOf(Map<String, dynamic> e) => (e['text'] ?? '').toString();

  static bool _sameAssistantText(
    Map<String, dynamic> a,
    Map<String, dynamic> b,
  ) {
    if (!_isAssistant(a) || !_isAssistant(b)) return false;
    final ta = _textOf(a).trim();
    return ta.isNotEmpty && ta == _textOf(b).trim();
  }

  static void _syncAssistantTimestamp(
    Map<String, dynamic> local,
    Map<String, dynamic> incoming,
  ) {
    final ts = incoming['timestamp'];
    if (ts != null) local['timestamp'] = ts;
  }

  /// 把同一条回复从「实时事件 + 快照/历史」各来一次留下的相邻重复压成一条。
  static List<Map<String, dynamic>> _collapseAssistantDuplicates(
    List<Map<String, dynamic>> list,
  ) {
    final out = <Map<String, dynamic>>[];
    for (final e in list) {
      if (out.isNotEmpty && _sameAssistantText(out.last, e)) continue;
      out.add(e);
    }
    return out;
  }

  void _kickHistoryReconcile() {
    if (_stateDisposed || _historyInflight != null) return;
    final fut = _runHistoryReconcile();
    _historyInflight = fut;
    unawaited(
      fut.whenComplete(() {
        if (identical(_historyInflight, fut)) _historyInflight = null;
        if (!_stateDisposed && _historyDirty) {
          _historyDirty = false;
          _kickHistoryReconcile();
        }
      }),
    );
  }

  /// 对账：先补本地缺失的新消息（sinceTs 向后），再从当前最早一条往前翻页补
  /// 冷启动缺的旧消息（beforeTs 向前），直到条数和服务端 historyCount 对齐。
  /// 两端翻页都走 /api/v1/history；不把整份历史重新下载一遍。
  Future<void> _runHistoryReconcile() async {
    final epoch = _historyEpoch;
    final sid = _historySid;
    final targetRev = _historyTargetRev;
    final targetCount = _historyTargetCount;
    if (sid.isEmpty || api == null || _stateDisposed) return;

    var merged = _collapseAssistantDuplicates(
      List<Map<String, dynamic>>.from(snap.history),
    );
    final newEntries = <Map<String, dynamic>>[];
    final seen = <String>{for (final m in merged) _historyKey(m)};

    bool addEntries(List<Map<String, dynamic>> entries) {
      var added = false;
      for (final e in entries) {
        final key = _historyKey(e);
        if (seen.contains(key)) continue;
        seen.add(key);
        final ts = _tsOf(e);
        final idx = ts == null ? merged.length : _insertionIndex(merged, ts);
        if (_isAssistant(e)) {
          if (idx > 0 && _sameAssistantText(merged[idx - 1], e)) {
            _syncAssistantTimestamp(merged[idx - 1], e);
            continue;
          }
          if (idx < merged.length && _sameAssistantText(merged[idx], e)) {
            _syncAssistantTimestamp(merged[idx], e);
            continue;
          }
        }
        merged.insert(idx, e);
        newEntries.add(e);
        added = true;
      }
      return added;
    }

    var failed = false;
    // 1) 向后增量：从上一份本地历史的最后时间戳开始，补上快照尾巴之前漏掉的条目。
    var forwardTs = _historyForwardFromTs;
    if (forwardTs != null) {
      for (var round = 0; round < 80 && merged.length < targetCount; round++) {
        Map<String, dynamic> data;
        try {
          data = await api!.history(
            sessionId: sid,
            sinceTs: forwardTs!,
            limit: 1000,
          );
        } catch (e) {
          failed = true;
          if (_historyEndpointMissing(e)) _historyApiBroken = true;
          break;
        }
        if (epoch != _historyEpoch || sid != _historySid) return;
        final entries = _entriesOf(data);
        if (entries.isEmpty) break;
        addEntries(entries);
        if (data['truncated'] != true) break;
        final nextTs = entries
            .map(_tsOf)
            .whereType<int>()
            .fold<int?>(null, (a, b) => a == null || b > a ? b : a);
        if (nextTs == null || nextTs <= forwardTs) break;
        forwardTs = nextTs;
      }
    }

    // 2) 向前补旧：冷启动/重置时本地只有快照尾巴，用 beforeTs 一页页往前翻。
    for (
      var round = 0;
      !failed && round < 100 && merged.length < targetCount;
      round++
    ) {
      final earliest = merged
          .map(_tsOf)
          .whereType<int>()
          .fold<int?>(null, (a, b) => a == null || b < a ? b : a);
      final beforeTs = earliest ?? 9007199254740991;
      Map<String, dynamic> data;
      try {
        data = await api!.history(
          sessionId: sid,
          beforeTs: beforeTs,
          limit: 1000,
        );
      } catch (e) {
        failed = true;
        if (_historyEndpointMissing(e)) _historyApiBroken = true;
        break;
      }
      if (epoch != _historyEpoch || sid != _historySid) return;
      final entries = _entriesOf(data);
      if (entries.isEmpty) break;
      final added = addEntries(entries);
      if (data['truncated'] != true) break;
      final nextEarliest = entries
          .map(_tsOf)
          .whereType<int>()
          .fold<int?>(null, (a, b) => a == null || b < a ? b : a);
      if (!added || nextEarliest == null || nextEarliest >= beforeTs) break;
    }

    if (epoch != _historyEpoch || sid != _historySid || _stateDisposed) return;

    final complete = !failed && merged.length >= targetCount;
    // 日常增量只 upsert 新增条目；重置那一步已经整表重建过。
    await HistoryStore.instance.saveDelta(
      sid,
      newEntries,
      rev: complete ? targetRev : '',
    );
    if (complete) {
      _historyRev = targetRev;
      if (_historyTargetRev == targetRev) _historyDirty = false;
    } else if (_historyTargetRev == targetRev) {
      // 条数没对齐（极端：同一毫秒多条/服务端还在写入）或网络临时失败：
      // 本页已落库，等下一份快照/刷新再续，不在这里空转重试。
      _historyDirty = false;
    }
    snap = snap.copyWith(
      history: merged,
      historyCount: targetCount > 0 ? targetCount : merged.length,
    );
    _rememberLastSid(sid);
    if (!_stateDisposed) notifyListeners();
  }

  static bool _historyEndpointMissing(Object e) {
    if (e is! DshException) return false;
    final st = e.status;
    return st == 404 ||
        st == 405 ||
        st == 501 ||
        e.code == 'NOT_FOUND' ||
        e.code == 'UNSUPPORTED';
  }

  List<Map<String, dynamic>> _entriesOf(Map<String, dynamic> data) {
    return ((data['entries'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
  }

  /// 历史条目去重键：role + 正文 + 时间戳（和服务端 mergeHistory/reply 去重同口径）。
  static String _historyKey(Map<String, dynamic> e) {
    return '${(e['role'] ?? '').toString()}|'
        '${(e['text'] ?? '').toString()}|'
        '${e['timestamp'] ?? ''}';
  }

  /// 本地指纹：`长度:首条时间戳:末条时间戳`（和服务端 historyRev 同口径）。
  String _revOf(List<Map<String, dynamic>> history) {
    if (history.isEmpty) return '0:0:0';
    final first = _tsOf(history.first) ?? 0;
    final last = _tsOf(history.last) ?? 0;
    return '${history.length}:$first:$last';
  }

  /// 按时间戳找插入位（从尾部往前扫；历史绝大多数按时间递增）。
  static int _insertionIndex(List<Map<String, dynamic>> list, int ts) {
    for (var i = list.length - 1; i >= 0; i--) {
      final t = list[i]['timestamp'];
      if (t is num && t.toInt() <= ts) return i + 1;
    }
    return 0;
  }

  Future<void> _rememberLastSid(String sid) async {
    if (sid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('dsh.lastHistorySid', sid);
    } catch (_) {}
  }

  Future<void> refresh({bool silent = false}) async {
    final client = api;
    if (client == null) return;
    // single-flight：同一会话的并发 refresh 只跑一份（设置页/切会话/重连叠在一起时）。
    final expectedSid = snap.boundSessionId;
    final inflight = expectedSid == null ? null : _refreshInflight[expectedSid];
    if (inflight != null) return inflight;
    final fut = _refreshInner(silent, expectedSid);
    if (expectedSid != null) _refreshInflight[expectedSid] = fut;
    try {
      await fut;
    } finally {
      if (expectedSid != null) _refreshInflight.remove(expectedSid);
    }
  }

  Future<void> _refreshInner(bool silent, String? expectedSid) async {
    final client = api;
    if (client == null) return;
    try {
      final prevRunning = snap.running;
      final incoming = await client.state();
      // 快速切会话防串：这份快照是上一个会话的（期间已经切走了），直接丢。
      if (expectedSid != null && incoming.boundSessionId != expectedSid) return;
      _applySnapshot(incoming);
      if (snap.running) {
        _startTurnWatch();
      } else if (prevRunning || _turnWatch != null) {
        liveToolName = '';
        liveToolArgs = '';
        _turnWatch?.cancel();
        _turnWatch = null;
      }
      models = await client.models();
      if (models.current == null &&
          (snap.boundSessionId ?? '').isNotEmpty &&
          models.available) {
        unawaited(_ensureDefaultAccountModel());
      }
      _publishSessionStats();
      unawaited(refreshSessionStats());
      if (turnGroups.isEmpty || _turnsSid != (snap.boundSessionId ?? '')) {
        // 不强制重拉：single-flight + 5 秒节流已够；refresh() 也会在下一份快照补齐。
        unawaited(loadTurns());
      }
      await _loadPending(client);
      await _loadTodos(client);
      await loadPermissions();
      if (commands.isEmpty) await loadCommands();
      if (!silent) lastError = null;
      notifyListeners();
      if (prevRunning && !snap.running) _scheduleQueueDrain();
    } catch (e) {
      if (e is DshException && e.code == 'UNAUTHORIZED') {
        await unpair();
        lastError = '这台设备已被电脑端移除，请重新配对。';
        notifyListeners();
        return;
      }
      if (!silent) {
        lastError = _humanize(e);
        notifyListeners();
      }
    }
  }

  void _connect() {
    final client = api;
    if (client == null) return;
    final last = _sse?.lastEventId;
    _sse?.close();
    _sse = SseConnection(
      uri: Uri.parse(
        '${client.baseUrl.replaceAll(RegExp(r'/+$'), '')}/api/v1/events',
      ),
      headers: {
        'Authorization': 'Bearer ${account!.credential}',
        'x-mini-device': account!.credential,
      },
      lastEventId: last,
      onEvent: _onEvent,
      onServerSeq: _onServerSeq,
      onStatus: (status, {detail}) {
        switch (status) {
          case 'connecting':
            link = LinkState.connecting;
            break;
          case 'open':
            link = LinkState.open;
            linkDetail = null;
            _openedAt = DateTime.now();
            _lastEventAt = DateTime.now();
            break;
          case 'reconnecting':
            link = LinkState.reconnecting;
            break;
          case 'error':
            link = LinkState.error;
            linkDetail = detail;
            break;
          case 'closed':
            link = LinkState.reconnecting;
            break;
        }
        notifyListeners();
        // 连接状态变化也推给会话列表订阅者（低频事件）：抽屉据此刷新连接点，
        // 而不必订阅每帧几十次的 AppState 通知（流式时抽屉零重建）。
        _notifySessionList();
      },
    )..start();

    unawaited(measureLatency());
    _latencyTimer?.cancel();
    _latencyTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (link == LinkState.open) unawaited(measureLatency());
    });

    // 心跳：电脑端靠它判断「手机还在不在场」，不在场就不往这边推通知。
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(const Duration(seconds: 45), (_) async {
      final c = api;
      if (c == null) return;
      try {
        await c.heartbeat();
      } catch (_) {
        // 心跳失败交给 SSE 的重连去暴露，别在这里反复弹错。
      }
    });

    // 探针：只看电脑端事件账本的 head / subscribers（响应只有百来字节）。
    // 半开的 SSE 不会报错，但「服务端已没有我的订阅」或「head 跑到我前面了」
    // 在 10 秒内一定会被抓到，随后拆流重连 + 补一次快照。
    _probe?.cancel();
    _probe = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(_probeLink());
    });
  }

  /// 服务端 ping / connected 行里带的事件号。比本地游标大 = 中间漏了事件。
  void _onServerSeq(int seq) {
    final local = int.tryParse(_sse?.lastEventId ?? '');
    if (local != null && seq > local) {
      unawaited(_resync('seq-ahead'));
    }
  }

  Future<void> _probeLink() async {
    final c = api;
    if (c == null || _resyncing) return;
    try {
      final data = await c.streamState();
      final ev = data['events'] is Map
          ? (data['events'] as Map)
          : const <String, dynamic>{};
      final headRaw = data['head'] ?? ev['seq'];
      final head = headRaw is num ? headRaw.toInt() : null;
      final subsRaw = ev['subscribers'];
      final subs = subsRaw is num ? subsRaw.toInt() : null;
      final epoch = (data['epoch'] ?? '').toString();
      if (epoch.isNotEmpty && _hubEpoch == null) _hubEpoch = epoch;

      if (link == LinkState.open) {
        final grace =
            DateTime.now().difference(_openedAt) < const Duration(seconds: 4);
        final local = int.tryParse(_sse?.lastEventId ?? '');
        if (!grace && head != null && local != null && head > local) {
          await _resync('head-ahead');
          return;
        }
        if (!grace && subs != null && subs == 0) {
          await _resync('no-subscriber');
          return;
        }
      }
      if (epoch.isNotEmpty && _hubEpoch != null && epoch != _hubEpoch) {
        // 电脑端插件重启过：旧事件号作废，重新拉快照 + 建新流。
        _hubEpoch = epoch;
        await _resync('epoch-changed');
      }
    } catch (_) {
      // 探针失败不弹错：真断网会由 SSE 的重连状态条暴露。
    }
  }

  /// 发现假在线/漏事件时：拆掉旧流重连（带 Last-Event-ID 补发）+ 拉一次快照兜底。
  Future<void> _resync(String reason) async {
    if (_resyncing) return;
    _resyncing = true;
    try {
      link = LinkState.reconnecting;
      notifyListeners();
      _sse?.forceReconnect();
      await refresh(silent: true);
    } finally {
      _resyncing = false;
    }
  }

  /// 发完一句话后的兜底：只要电脑还在跑、且 SSE 这边连续 3 秒没任何事件，
  /// 就主动拉一次快照。就算 SSE 刚巧在发送瞬间死了，几秒内也能看到结果。
  void _startTurnWatch() {
    if (_turnWatch?.isActive == true) return;
    _turnWatchTicks = 0;
    _turnWatch = Timer.periodic(const Duration(seconds: 3), (t) async {
      _turnWatchTicks += 1;
      if (api == null || !snap.running) {
        t.cancel();
        _turnWatch = null;
        return;
      }
      final quiet = DateTime.now().difference(_lastEventAt);
      // 连续 3 秒没有当前会话的新事件就兜底拉一次；即使当前会话一直有事件，
      // 每 6 秒也强制对一次快照，防止收尾的 reply/status 丢了一直停在“正在思考”。
      if (quiet >= const Duration(seconds: 3) || _turnWatchTicks % 2 == 0) {
        await refresh(silent: true);
      }
      // 长任务（1 小时甚至更久）不提前放弃兜底；上限 2 小时防失控。
      if (!snap.running || _turnWatchTicks >= 2400) {
        t.cancel();
        _turnWatch = null;
      }
    });
  }

  void setChatVisible(bool v) {
    chatVisible = v;
  }

  void setAppForeground(bool v) {
    appForeground = v;
  }

  Future<void> setNotifyOnDone(bool value) async {
    notifyOnDone = value;
    notifyListeners();
    if (value) unawaited(NotificationService.requestPermission());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('dsh.notifyOnDone', value);
  }

  String _titleForSession(String? sessionId) {
    final id = sessionId ?? snap.boundSessionId ?? '';
    if (id.isNotEmpty) {
      for (final s in allSessions) {
        if ((s['id'] ?? '').toString() == id) {
          final t = (s['title'] ?? '').toString().trim();
          if (t.isNotEmpty) return t;
        }
      }
    }
    final t = snap.boundSession?.title.trim() ?? '';
    return t.isEmpty ? 'DSH' : t;
  }

  /// 一轮任务输出完成：App 在后台 / 不在对话页时，发一条安卓系统通知。
  /// 正在看着这条对话时不重复弹，免得遮挡回复。
  void _maybeNotifyTaskDone({
    String? sessionId,
    required String text,
    Object? ts,
  }) {
    if (!notifyOnDone) return;
    if (appForeground && chatVisible) return;
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.isEmpty) return;
    final sid = sessionId ?? snap.boundSessionId ?? '';
    final key = '$sid|${ts ?? ''}|${clean.length}|${clean.hashCode}';
    if (key == _lastNotifiedKey) return;
    _lastNotifiedKey = key;
    final title = _titleForSession(sid);
    unawaited(
      NotificationService.showTaskDone(
        title: '任务输出完成 · $title',
        body: clean,
        sessionId: sid,
      ),
    );
  }

  /// 记下退后台的时刻，用来判断回来时这条 SSE 流是否还值得直接复用。
  void markAppBackgrounded() {
    _backgroundedAt = DateTime.now();
  }

  /// App 从后台回到前台：只有离开较久或连接已断才换流，快速切回不把状态闪成重连中；
  /// 快照刷新始终静默进行，不重置当前页面、路由或历史。
  Future<void> onAppResumed() async {
    if (api == null) return;
    final pausedAt = _backgroundedAt;
    _backgroundedAt = null;
    final away = pausedAt == null ? null : DateTime.now().difference(pausedAt);
    final quickReturn =
        link == LinkState.open &&
        away != null &&
        away < const Duration(seconds: 20);
    if (quickReturn) {
      // 快速切回：SSE 没断、内存里的会话/历史/滚动状态都还在，直接保留现有界面。
      // 不重拉快照和会话数据，避免恢复瞬间无意义地重建整页。
      if (snap.running) _startTurnWatch();
      return;
    }
    _sse?.forceReconnect();
    // 插件可能在这期间升级过：增量接口再试一次，别把降级模式锁死一整个进程。
    _historyApiBroken = false;
    _statsUnsupported = false;
    await refresh(silent: true);
    unawaited(refreshSessionStats());
    if (snap.running) _startTurnWatch();
  }

  // ---- 会话操作（老接口 /mini/api/session/* 收进 v1 后接进界面）----
  Future<void> renameSession(String sessionId, String title) async {
    final client = api;
    if (client == null) return;
    try {
      await client.renameSession(sessionId, title);
      _patchSessionLocal(sessionId, {'title': title});
      await refresh(silent: true);
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
    }
  }

  Future<void> pinSession(String sessionId, {required bool pinned}) async {
    final client = api;
    if (client == null) return;
    try {
      await client.pinSession(sessionId, pinned: pinned);
      _patchSessionLocal(sessionId, {'pinned': pinned});
      await refresh(silent: true);
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
    }
  }

  Future<void> archiveSession(
    String sessionId, {
    required bool archived,
    bool stop = false,
  }) async {
    final client = api;
    if (client == null) return;
    try {
      await client.archiveSession(sessionId, archived: archived, stop: stop);
      _patchSessionLocal(sessionId, {'archived': archived});
      await refresh(silent: true);
    } catch (e) {
      // 还有活没干完（v1 信封里是 409/BAD_REQUEST + data.reason=active）交给界面弹确认，不在这里吞掉
      if (_isSessionBusy(e)) rethrow;
      lastError = _humanize(e);
      notifyListeners();
    }
  }

  Future<void> unarchiveSession(String sessionId) async {
    final client = api;
    if (client == null) return;
    try {
      await client.unarchiveSession(sessionId);
      _patchSessionLocal(sessionId, {'archived': false});
      await refresh(silent: true);
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
    }
  }

  /// 测试用：让单测能直接喂一条 SSE 事件给状态机。
  @visibleForTesting
  void debugOnEvent(SseEvent event) => _onEvent(event);

  void _onEvent(SseEvent event) {
    if (event.event == 'state') {
      _lastEventAt = DateTime.now();
      final data = event.json;
      if (data is Map) {
        final wasRunning = snap.running;
        _applySnapshot(Snapshot.from(data.cast<String, dynamic>()));
        if (snap.running) {
          _startTurnWatch();
        } else if (wasRunning || _turnWatch != null) {
          liveToolName = '';
          liveToolArgs = '';
          _turnWatch?.cancel();
          _turnWatch = null;
        }
        if (wasRunning && !snap.running) {
          if (snap.history.isNotEmpty &&
              (snap.history.last['role'] ?? '').toString() == 'assistant') {
            final last = snap.history.last;
            _maybeNotifyTaskDone(
              sessionId: snap.boundSessionId,
              text: (last['text'] ?? '').toString(),
              ts: last['timestamp'],
            );
          }
          unawaited(loadTurns());
        }
        notifyListeners();
        _scheduleStatsRefresh();
        // 一轮跑起来/停下来之后，待办可能刚冒出来或者刚被消费掉。
        unawaited(_refreshPendingThrottled());
        if (wasRunning && !snap.running) _scheduleQueueDrain();
      }
      return;
    }
    // 审批与提问：事件里带着正文（题目、选项、工具名、命令原文），先存下来再对一遍清单。
    if (event.event == 'question' || event.event == 'approval') {
      _lastEventAt = DateTime.now();
      final d = event.json;
      if (d is Map) {
        final m = d.cast<String, dynamic>();
        final id = (m['id'] ?? '').toString();
        if (id.isNotEmpty) pendingDetail[id] = m;
        notifyListeners();
      }
      unawaited(_refreshPendingThrottled(force: true));
      return;
    }
    if (event.event == 'question-done' || event.event == 'approval-done') {
      _lastEventAt = DateTime.now();
      final d = event.json;
      if (d is Map) pendingDetail.remove((d['id'] ?? '').toString());
      notifyListeners();
      unawaited(_refreshPendingThrottled(force: true));
      return;
    }
    if (event.event == 'stream.gap') {
      _lastEventAt = DateTime.now();
      final d = event.json;
      if (d is Map && d['head'] is num) {
        // 缺口控制事件没带 id，把游标推到 head，免得下次重连又反复报同一个缺口。
        _sse?.lastEventId = '${(d['head'] as num).toInt()}';
      }
      refresh(silent: true);
      return;
    }
    final raw = event.json;
    if (raw is! Map) return;
    final data = raw.cast<String, dynamic>();
    // 轨迹/回复/状态这三路只认当前绑定的会话；没有 sessionId 的状态帧按全局处理。
    final sid = (data['sessionId'] ?? '').toString();
    final bound = snap.boundSessionId;
    if (sid.isNotEmpty && bound != null && bound.isNotEmpty && sid != bound)
      return;
    // 只把当前会话（或全局状态帧）的到达算成活跃：别的会话/心跳/导航刷新
    // 不能把兜底轮询一直往后推，否则当前会话收尾事件丢了就会一直转圈。
    _lastEventAt = DateTime.now();

    if (event.event == 'status') {
      final running = data['running'] == true;
      final wasRunning = snap.running;
      snap = snap.copyWith(running: running);
      if (running) {
        _startTurnWatch();
      } else {
        liveToolName = '';
        liveToolArgs = '';
        _turnWatch?.cancel();
        _turnWatch = null;
        if (wasRunning) {
          if (snap.history.isNotEmpty &&
              (snap.history.last['role'] ?? '').toString() == 'assistant') {
            final last = snap.history.last;
            _maybeNotifyTaskDone(
              sessionId: snap.boundSessionId,
              text: (last['text'] ?? '').toString(),
              ts: last['timestamp'],
            );
          }
          unawaited(loadTurns());
          _scheduleQueueDrain();
        }
      }
      notifyListeners();
      _scheduleStatsRefresh(delayMs: running ? 700 : 120);
      return;
    }

    if (event.event == 'trajectory-live') {
      final kind = (data['kind'] ?? '').toString();
      if (kind == 'text') {
        final delta = (data['delta'] ?? '').toString();
        snap = snap.copyWith(live: delta.isEmpty ? '' : snap.live + delta);
      } else if (kind == 'tool') {
        final delta = (data['delta'] ?? '').toString();
        final name = (data['name'] ?? '').toString();
        if (delta.isEmpty) {
          liveToolName = '';
          liveToolArgs = '';
        } else {
          if (name.isNotEmpty) liveToolName = name;
          liveToolArgs += delta;
        }
      } else {
        // reasoning：服务端发的是压成一行的 detail 全量（不是增量）。
        final detail = (data['detail'] ?? '').toString();
        snap = snap.copyWith(thought: detail, clearThought: detail.isEmpty);
      }
      _scheduleNotify();
      return;
    }

    if (event.event == 'trajectory') {
      final state = (data['state'] ?? '').toString();
      if (state.isNotEmpty) {
        trajectoryState = state;
        trajectoryReason = data['reason']?.toString();
        snap = snap.copyWith(running: state == 'running');
      }
      final add = (data['add'] as List?) ?? const [];
      for (final item in add) {
        if (item is Map) {
          trajectory.add(item.cast<String, dynamic>());
        }
      }
      final updates = (data['update'] as List?) ?? const [];
      for (final item in updates) {
        if (item is! Map) continue;
        final patch = item.cast<String, dynamic>();
        final id = (patch['id'] ?? '').toString();
        if (id.isEmpty) continue;
        for (var i = trajectory.length - 1; i >= 0; i--) {
          if ((trajectory[i]['id'] ?? '').toString() == id) {
            trajectory[i] = {...trajectory[i], ...patch};
            break;
          }
        }
      }
      if (trajectory.length > 120) {
        trajectory = trajectory.sublist(trajectory.length - 120);
      }
      if (add.isNotEmpty) {
        // 真条目落定后，活影子让位给落定内容。
        snap = snap.copyWith(live: '', clearThought: true);
        _scheduleStatsRefresh();
      }
      notifyListeners();
      return;
    }

    if (event.event == 'reply') {
      final text = (data['text'] ?? '').toString();
      final ts = data['timestamp'];
      final interrupted = data['interrupted'] == true;
      final history = List<Map<String, dynamic>>.from(snap.history);
      // 同一份回复可能从 state 快照和 reply 事件各来一次：按正文+时间戳去重。
      final last = history.isEmpty ? null : history.last;
      final dup =
          last != null &&
          (last['role'] ?? '').toString() == 'assistant' &&
          (last['text'] ?? '').toString() == text;
      if (!dup && text.isNotEmpty) {
        history.add({
          'role': 'assistant',
          'text': text,
          'timestamp': ts,
          'interrupted': interrupted,
          if (sid.isNotEmpty) 'sessionId': sid,
        });
      }
      snap = snap.copyWith(
        history: history,
        live: '',
        clearThought: true,
        running: false,
      );
      liveToolName = '';
      liveToolArgs = '';
      _turnWatch?.cancel();
      _turnWatch = null;
      _maybeNotifyTaskDone(
        sessionId: sid.isEmpty ? (snap.boundSessionId ?? '') : sid,
        text: text,
        ts: ts,
      );
      unawaited(_persistAppendedReply());
      unawaited(loadTurns());
      notifyListeners();
      _scheduleStatsRefresh(delayMs: 150);
      unawaited(_refreshPendingThrottled(force: true));
      _scheduleQueueDrain();
      return;
    }
  }

  /// reply 事件追加的这条回复**立刻**落库：别等下一次 state 快照——期间进程被杀，
  /// 这条回复就丢了（审计指出的「reply 只在内存、没 state 快照到达就可能晚落库」）。
  Future<void> _persistAppendedReply() async {
    final sid = snap.boundSessionId ?? '';
    if (sid.isEmpty || snap.history.isEmpty) return;
    final last = snap.history.last;
    if ((last['role'] ?? '').toString() != 'assistant') return;
    _historyRev = _revOf(snap.history);
    _historyTargetRev = _historyRev;
    _historyTargetCount = snap.history.length;
    await HistoryStore.instance.saveDelta(sid, [last], rev: _historyRev);
    _rememberLastSid(sid);
  }

  Future<void> _loadPending(DshApi client) async {
    try {
      final rows = await client.pending();
      pending = rows
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(growable: false);
      // 清单是「还挂着什么」的事实：已经从清单里消失的，明细也一起清掉。
      final alive = pending.map((e) => (e['id'] ?? '').toString()).toSet();
      pendingDetail.removeWhere((k, _) => !alive.contains(k));
    } catch (_) {
      // 待办取不到不该把整个刷新带崩：界面最多少一张卡片。
    }
    _pendingAt = DateTime.now();
  }

  Future<void> _refreshPendingThrottled({bool force = false}) async {
    final client = api;
    if (client == null) return;
    final now = DateTime.now();
    if (!force && now.difference(_pendingAt) < const Duration(seconds: 2))
      return;
    await _loadPending(client);
    // 待办跟着状态变，一起顺手刷（失败不影响待办卡片）。
    try {
      await _loadTodos(client);
    } catch (_) {}
    notifyListeners();
  }

  /// 取一次当前会话的待办清单。取不到就保持原样，不拿空列表覆盖。
  Future<void> _loadTodos(DshApi client) async {
    final now = DateTime.now();
    if (now.difference(_todoAt) < const Duration(milliseconds: 1200)) return;
    try {
      final data = await client.todos();
      final items = ((data['items'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(growable: false);
      todoItems = items;
      todoTotal = data['total'] is num
          ? (data['total'] as num).toInt()
          : items.length;
      todoDone = data['done'] is num
          ? (data['done'] as num).toInt()
          : items
                .where((e) => (e['status'] ?? '').toString() == 'completed')
                .length;
      todoLine = (data['line'] ?? '').toString();
    } catch (_) {
      // 拿不到待办不影响别的
    }
    _todoAt = DateTime.now();
  }

  /// 撤掉一条排队中的消息。电脑那边失败就记下来、重刷队列。
  Future<void> unqueue(String id) async {
    final client = api;
    if (client == null) return;
    try {
      await client.unqueue(id);
      await refresh(silent: true);
    } catch (e) {
      lastError = '撤不回来：${_humanize(e)}';
      notifyListeners();
      await refresh(silent: true);
    }
  }

  /// 手动刷一次待办（供界面下拉或按钮用）。
  Future<void> loadTodos() async {
    final client = api;
    if (client == null) return;
    _todoAt = DateTime.fromMillisecondsSinceEpoch(0);
    await _loadTodos(client);
    notifyListeners();
  }

  /// 回答电脑那头提的问题。nswers 每项 {id, selected:[选项文案...], custom?}。
  Future<void> answerPending(
    String id,
    List<Map<String, dynamic>> answers,
  ) async {
    final client = api;
    if (client == null) return;
    try {
      await client.answer(id, answers);
      pendingDetail.remove(id);
      await _refreshPendingThrottled(force: true);
      await refresh(silent: true);
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
      // 过期（电脑上已经答了/被别处答了）：立刻对一遍清单，别让这张卡僵在那。
      unawaited(_refreshPendingThrottled(force: true));
    }
  }

  /// 不答了，把这道题还给电脑。
  Future<void> cancelPending(String id) async {
    final client = api;
    if (client == null) return;
    try {
      await client.cancelAnswer(id);
      pendingDetail.remove(id);
      await _refreshPendingThrottled(force: true);
      await refresh(silent: true);
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
      unawaited(_refreshPendingThrottled(force: true));
    }
  }

  /// 归档时电脑说「这条会话还有活在跑」：老接口是 409 SESSION_BUSY，经 v1 转发后是 BAD_REQUEST + data.reason=active。
  bool isSessionBusy(Object e) => _isSessionBusy(e);

  bool _isSessionBusy(Object e) {
    if (e is! DshException) return false;
    if (e.code == 'SESSION_BUSY') return true;
    return e.data['reason'] == 'active';
  }

  /// 批准 / 拒绝一次工具调用。
  Future<void> decidePending(String id, {required bool allow}) async {
    final client = api;
    if (client == null) return;
    try {
      await client.approve(id, allow: allow);
      await _refreshPendingThrottled(force: true);
      await refresh(silent: true);
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
      unawaited(_refreshPendingThrottled(force: true));
    }
  }

  Future<bool> selectSession(
    String sessionId, {
    bool skipCacheLoad = false,
  }) async {
    final client = api;
    if (client == null) return false;
    if (chatLockSessionId == sessionId) {
      final ok = await NativeBridge.biometricAuthenticate(reason: '打开被锁定的聊天');
      if (!ok) {
        lastError = '验证未通过';
        notifyListeners();
        return false;
      }
    }
    // 快速连切（A→B→C）：每个 await 之后都校验「还是不是当前会话」，
    // 上一个会话的慢响应不许覆盖当前会话（审计补充 5）。
    final epoch = ++_selectEpoch;
    // 上一会话的在途请求全部作废：新会话的增量对账/轨迹/刷新重新起。
    _historyEpoch++;
    _historyInflight = null;
    _historyDirty = false;
    _historyTargetRev = '';
    _historyTargetCount = 0;
    _historyForwardFromTs = null;
    _turnsInflight.clear();
    _refreshInflight.clear();
    try {
      // 切会话时清掉上一轮的轨迹/活片段，等新会话的快照和事件重新填。
      trajectory = [];
      turnGroups = const [];
      _turnsSid = '';
      trajectoryState = '';
      trajectoryReason = null;
      liveToolName = '';
      liveToolArgs = '';
      messageQueue.clear();
      _queueTimer?.cancel();
      _queueTimer = null;
      snap = snap.copyWith(live: '', clearThought: true);
      models = ModelsInfo(
        available: models.available,
        current: models.current,
        groups: models.groups,
      );
      _resetSessionStats(sessionId);
      notifyListeners();
      // 先用手机上 SQLite 里的全量记录立刻铺出来，不等电脑端；网络回来后再用最新全量覆盖。
      // 启动时已经铺过缓存（skipCacheLoad）就不重复读一遍库。
      final cached = skipCacheLoad && snap.boundSessionId == sessionId
          ? List<Map<String, dynamic>>.from(snap.history)
          : await HistoryStore.instance.load(sessionId);
      if (epoch != _selectEpoch) return false; // 已经切到别的会话了，这份缓存作废
      _historySid = sessionId;
      _historyRev = '';
      // 有缓存铺缓存；没缓存立刻清掉旧会话历史——不许闪一帧上一个会话的内容。
      final clean = _collapseAssistantDuplicates(cached);
      snap = snap.copyWith(
        boundSessionId: sessionId,
        history: clean,
        historyCount: clean.isNotEmpty ? clean.length : 0,
      );
      notifyListeners();
      await client.bind(sessionId);
      if (epoch != _selectEpoch) return false;
      await refresh(silent: true);
      // refresh 内部已按「turnGroups 为空 / 会话换了」触发 loadTurns，
      // 这里不再重复 force 一次（审计 P1：同一会话 /trajectory 打两遍）。
      return true;
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
      return false;
    }
  }

  /// 发送一条消息；如果当前任务还在跑，就进入排队，等这一轮结束后自动发。
  /// 返回 true 表示已加入排队。
  Future<bool> send(String text, {List<String> uploadIds = const []}) async {
    final client = api;
    final trimmed = text.trim();
    if (client == null || (trimmed.isEmpty && uploadIds.isEmpty)) return false;
    if (snap.running || sending) {
      enqueueMessage(trimmed, uploadIds: uploadIds);
      return true;
    }
    await _sendNow(trimmed, uploadIds: uploadIds);
    return false;
  }

  Future<bool> _sendNow(
    String text, {
    List<String> uploadIds = const [],
  }) async {
    final client = api;
    final trimmed = text.trim();
    if (client == null || (trimmed.isEmpty && uploadIds.isEmpty) || sending)
      return false;
    sending = true;
    lastError = null;
    notifyListeners();
    try {
      // 斜杠指令走另一条路（电脑的指令账本），不能当普通消息发出去。
      if (trimmed.startsWith('/') && trimmed.length > 1 && uploadIds.isEmpty) {
        await client.command(trimmed);
        await usage.recordMessage(trimmed);
      } else {
        await client.sendMessage(trimmed, uploadIds: uploadIds);
        await usage.recordMessage(trimmed);
      }
      await refresh(silent: true);
      _startTurnWatch();
      return true;
    } catch (e) {
      lastError = _humanize(e);
      return false;
    } finally {
      sending = false;
      notifyListeners();
    }
  }

  /// 传一个附件上去，拿到 uploadId（随后跟着消息发出去）。
  Future<String?> upload(String name, List<int> bytes) async {
    final client = api;
    if (client == null) return null;
    try {
      return await client.uploadBytes(name, bytes);
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
      return null;
    }
  }

  Future<void> loadCommands() async {
    final client = api;
    if (client == null) return;
    try {
      final data = await client.commands();
      final list = data['commands'];
      if (list is List) {
        commands = list
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList(growable: false);
      }
    } catch (_) {
      // 拿不到就保持空——输入框里不弹，不装样子。
    }
  }

  Future<void> loadPermissions() async {
    final client = api;
    if (client == null) return;
    try {
      final data = await client.permissions();
      final options = data['options'];
      if (options is List && options.isNotEmpty) {
        permOptions = options
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList(growable: false);
        permCurrent = (data['currentValue'] ?? '').toString();
        permAvailable = true;
        permReadOnly = data['readOnly'] == true;
        permReason = '';
      } else {
        permOptions = const [];
        permCurrent = '';
        permAvailable = false;
        permReadOnly = false;
        permReason = (data['reason'] ?? '').toString();
      }
    } catch (_) {
      permOptions = const [];
      permCurrent = '';
      permAvailable = false;
      permReadOnly = false;
      permReason = 'unavailable';
    }
  }

  /// 切权限档位：成功返回 null，失败返回给人看的原因（界面弹提示，不静默吞掉）。
  Future<String?> setPermission(String value) async {
    final client = api;
    if (client == null) return '还没连上电脑。';
    try {
      final data = await client.setPermission(value);
      permCurrent = (data['currentValue'] ?? value).toString();
      permReadOnly = data['readOnly'] == true;
      lastError = null;
      notifyListeners();
      return null;
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
      return lastError;
    }
  }

  /// 全机按模型汇总的 token 用量。
  Future<void> loadModelUsage({bool force = false}) async {
    final client = api;
    if (client == null) return;
    if (modelUsageLoading && !force) return;
    modelUsageLoading = true;
    modelUsageError = null;
    notifyListeners();
    try {
      final data = await client.modelUsage(refresh: force);
      modelUsage = ModelUsageReport.fromJson(data);
      modelUsageError = null;
    } catch (e) {
      modelUsageError = _humanize(e);
    } finally {
      modelUsageLoading = false;
      notifyListeners();
    }
  }

  /// 当前模型支持不支持深度思考（有非 off 的思考强度档位）。
  bool get deepThinkingSupported {
    final cur = models.current;
    if (cur == null) return false;
    final choice = models.modelOf(cur.provider, cur.model);
    return choice != null && choice.efforts.any((e) => e.id != 'off');
  }

  /// 当前是否开着深度思考。
  bool get deepThinkingOn {
    final e = models.current?.reasoningEffort;
    return e != null && e.isNotEmpty && e != 'off';
  }

  /// 右下角菱形按钮：一键开关当前模型的深度思考。
  ///
  /// 开启时优先恢复这个模型上次开着的档位（如 max），否则用 high（官方默认），
  /// 再没有就挑最后一个可用的非 off 档；关闭时切到 off 档。
  Future<String?> toggleDeepThinking() async {
    final cur = models.current;
    final client = api;
    if (cur == null || client == null) return '模型还没就绪。';
    final choice = models.modelOf(cur.provider, cur.model);
    final efforts = choice?.efforts ?? const <ModelChoice>[];
    if (efforts.isEmpty) return '当前模型不支持深度思考。';
    final ids = efforts.map((e) => e.id).toList();
    final key = modelLimitCacheKey(cur.provider, cur.model);
    String target;
    if (deepThinkingOn) {
      if (!ids.contains('off')) return '这个模型的深度思考关不掉。';
      _lastThinkingEffort[key] = cur.reasoningEffort!;
      target = 'off';
    } else {
      final remembered = _lastThinkingEffort[key];
      if (remembered != null &&
          remembered != 'off' &&
          ids.contains(remembered)) {
        target = remembered;
      } else if (ids.contains('high')) {
        target = 'high';
      } else if (ids.contains('max')) {
        target = 'max';
      } else {
        final candidates = ids.where((id) => id != 'off').toList();
        if (candidates.isEmpty) return '当前模型不支持深度思考。';
        target = candidates.last;
      }
    }
    return chooseModel(
      provider: cur.provider,
      model: cur.model,
      reasoningEffort: target,
    );
  }

  /// 把一个电脑上的文件夹登记成工作区；成功回登记好的工作区（含 id/title/path）。
  /// 已经登记过的目录也会照常返回（created=false），不会当成失败。
  Future<Map<String, dynamic>?> registerWorkspace(String path) async {
    final client = api;
    if (client == null) return null;
    try {
      final data = await client.createWorkspace(path);
      lastError = null;
      final ws = data['workspace'];
      if (data['workspaces'] is List) {
        // 电脑把登记后的最新列表一起带回来了，先同步到导航，抽屉里立刻能看到。
        navWorkspaces = (data['workspaces'] as List)
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList();
      }
      unawaited(loadAllSessions(refresh: true));
      notifyListeners();
      _notifySessionList();
      return ws is Map ? ws.cast<String, dynamic>() : null;
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
      return null;
    }
  }

  /// 新建会话并切过去（电脑那边建完会把手机绑上）。
  ///
  /// 返回新会话 id；失败返回 null。**必须**先把 `snap.boundSessionId` 指到新会话
  /// 再 refresh——否则 refresh 的会话校验会把「新会话的快照」当过期丢掉，
  /// boundSessionId 仍是旧会话（项目页「新聊天」点了没反应的根因）。
  Future<String?> newSession(String workspaceId) async {
    final client = api;
    if (client == null) return null;
    // 清掉旧报错：新建失败由调用方弹一句人话，不把接口原文留在输入框上方。
    lastError = null;
    messageQueue.clear();
    _queueTimer?.cancel();
    _queueTimer = null;
    try {
      final created = await client.createSession(workspaceId);
      final sid = (created['sessionId'] ?? '').toString();
      if (sid.isEmpty) throw Exception('电脑没返回新会话 ID');
      // 先把绑定切到新会话、清掉旧会话历史显示，再 refresh——
      // 这样 refresh 拿到的快照就是「当前会话」的，不会被会话校验丢掉。
      _historySid = sid;
      _historyRev = '';
      trajectory = [];
      turnGroups = const [];
      _turnsSid = '';
      snap = snap.copyWith(
        boundSessionId: sid,
        history: const [],
        historyCount: 0,
        live: '',
        clearThought: true,
      );
      notifyListeners();
      await refresh(silent: true);
      // 新会话默认用 DeepSeek 账号里的默认模型（DSH 目录默认值可能是别的 provider）。
      await _ensureDefaultAccountModel(force: true);
      await loadAllSessions(refresh: true);
      lastError = null;
      notifyListeners();
      return sid;
    } catch (e) {
      // UI 只弹「新建失败」，不展示服务端内部错误原文。
      lastError = null;
      notifyListeners();
      return null;
    }
  }

  Future<void> stop() async {
    final client = api;
    if (client == null) return;
    try {
      await client.stop();
      await refresh(silent: true);
    } catch (e) {
      lastError = _humanize(e);
      notifyListeners();
    }
  }

  /// 切换当前会话的模型（可带思考强度）。
  ///
  /// 先乐观地把界面切过去（弹层一关顶部状态条立刻变），再等电脑确认：
  ///   · 成功 → 拉一次最新目录/上下文；
  ///   · 失败 → 退回原来的模型，并把错误文案返回给界面弹提示（不再悄悄吞掉）。
  /// 返回 null 表示成功，否则是给人看的失败原因。
  /// DeepSeek 账号分组里的默认模型：优先 V4-Pro，其次组内第一个模型。
  ({ModelGroup group, ModelChoice model})? get deepseekAccountDefaultModel {
    ModelGroup? group;
    for (final g in models.groups) {
      final id = g.id.toLowerCase();
      final name = g.name.toLowerCase();
      if (id == 'deepseek-account' || name.contains('deepseek account')) {
        group = g;
        break;
      }
    }
    if (group == null || group.models.isEmpty) return null;
    final model = group.models.firstWhere(
      (m) => m.id == 'deepseek-v4-pro',
      orElse: () => group!.models.first,
    );
    return (group: group, model: model);
  }

  /// 没有当前模型或新建会话时，把当前会话切到 DeepSeek 账号默认模型。
  Future<void> _ensureDefaultAccountModel({bool force = false}) async {
    if (!models.available) return;
    final cur = models.current;
    if (!force && cur != null) return;
    final picked = deepseekAccountDefaultModel;
    if (picked == null) return;
    if (cur != null &&
        cur.provider == picked.group.id &&
        cur.model == picked.model.id) {
      return;
    }
    final effort =
        picked.model.defaultEffort ??
        (picked.model.efforts.isNotEmpty
            ? picked.model.efforts.first.id
            : null);
    await chooseModel(
      provider: picked.group.id,
      model: picked.model.id,
      reasoningEffort: effort,
    );
  }

  Future<String?> chooseModel({
    required String provider,
    required String model,
    String? reasoningEffort,
  }) async {
    final client = api;
    if (client == null) return '还没连上电脑。';
    final prev = models;
    final picked = ModelRef(
      provider: provider,
      model: model,
      reasoningEffort: reasoningEffort,
    );
    models = _modelsWithCurrent(prev, picked);
    lastError = null;
    notifyListeners();
    try {
      await client.setModel(
        provider: provider,
        model: model,
        reasoningEffort: reasoningEffort,
      );
    } catch (e) {
      models = prev;
      lastError = _humanize(e);
      notifyListeners();
      return lastError;
    }
    try {
      final fresh = await client.models();
      final cur = fresh.current;
      if (cur != null && cur.provider == provider && cur.model == model) {
        models = fresh;
      } else {
        // 电脑端回了旧版（/models 还读旧请求头）时，别让刚切成功的界面自己倒回去。
        models = _modelsWithCurrent(
          fresh,
          ModelRef(
            provider: provider,
            model: model,
            reasoningEffort: reasoningEffort ?? cur?.reasoningEffort,
          ),
        );
      }
    } catch (_) {
      // 切换已经成功，目录刷新失败不再把它报成失败；保留乐观值。
    }
    lastError = null;
    notifyListeners();
    return null;
  }

  static ModelsInfo _modelsWithCurrent(ModelsInfo old, ModelRef? current) =>
      ModelsInfo(
        available: old.available,
        current: current,
        context: old.context,
        groups: old.groups,
      );

  Future<void> setPureChat(bool value) async {
    pureChat = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('dsh.pureChat', value);
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (themeMode == mode) return;
    // 先同步换主题并通知：界面当帧就响应，不等 SharedPreferences 磁盘写入。
    themeMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'dsh.theme',
      mode == ThemeMode.light
          ? 'light'
          : (mode == ThemeMode.dark ? 'dark' : 'auto'),
    );
  }

  bool _stateDisposed = false;
  bool get stateDisposed => _stateDisposed;

  /// 拉取当前会话按轮归好的过程数据（服务端限制条数、读内存很快）。
  /// single-flight：同一会话已有请求在飞时直接搭车（refresh 内部条件与
  /// selectSession/设置页的显式 force 不再重复打 /trajectory）。
  Future<void> loadTurns({bool force = false}) async {
    final client = api;
    final sid = snap.boundSessionId;
    if (client == null || sid == null || sid.isEmpty) return;
    final inflight = _turnsInflight[sid];
    if (inflight != null) return;
    final fut = _loadTurnsInner(force);
    _turnsInflight[sid] = fut;
    try {
      await fut;
    } finally {
      _turnsInflight.remove(sid);
    }
  }

  Future<void> _loadTurnsInner(bool force) async {
    final client = api;
    final sid = snap.boundSessionId;
    if (client == null || sid == null || sid.isEmpty) return;
    if (_turnsSid != sid) {
      _turnsSid = sid;
      turnGroups = const [];
    }
    final now = DateTime.now();
    if (!force && now.difference(_turnsFetchedAt).inSeconds < 5) return;
    _turnsFetchedAt = now;
    turnsLoading = true;
    try {
      final data = await client.trajectory(sessionId: sid);
      if (snap.boundSessionId != sid) return;
      final raw = (data['turns'] as List?) ?? const [];
      turnGroups = raw
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(growable: false);
      notifyListeners();
    } catch (_) {
      // 过程数据拿不到不影响正文聊天：静默保留现有分组。
    } finally {
      turnsLoading = false;
    }
  }

  /// 折叠条展开时按 turn 精确补一轮过程（不读整份日志，只让服务端筛该轮）。
  Future<List<Map<String, dynamic>>?> loadTurnEntries(int? turn) async {
    if (turn == null) return null;
    for (final g in turnGroups) {
      if (g['turn'] == turn) {
        final list = ((g['entries'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList();
        return list;
      }
    }
    final sid = snap.boundSessionId;
    final client = api;
    if (client == null || sid == null || sid.isEmpty) return null;
    final key = '$sid#$turn';
    final inflight = _turnDetailInflight[key];
    if (inflight != null) {
      await inflight;
      for (final g in turnGroups) {
        if (g['turn'] == turn) {
          return ((g['entries'] as List?) ?? const [])
              .whereType<Map>()
              .map((e) => e.cast<String, dynamic>())
              .toList();
        }
      }
      return null;
    }
    final future = _fetchTurnGroup(client, sid, turn);
    _turnDetailInflight[key] = future;
    try {
      await future;
    } finally {
      _turnDetailInflight.remove(key);
    }
    for (final g in turnGroups) {
      if (g['turn'] == turn) {
        return ((g['entries'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList();
      }
    }
    return null;
  }

  Future<void> _fetchTurnGroup(DshApi client, String sid, int turn) async {
    try {
      final data = await client.trajectory(sessionId: sid, turn: turn);
      if (snap.boundSessionId != sid) return;
      final groups = ((data['turns'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
      if (groups.isEmpty) return;
      final next = List<Map<String, dynamic>>.from(turnGroups);
      for (final g in groups) {
        final i = next.indexWhere((x) => x['turn'] == g['turn']);
        if (i >= 0) {
          next[i] = g;
        } else {
          next.add(g);
        }
      }
      next.sort(
        (a, b) =>
            ((a['turn'] as num?) ?? 0).compareTo((b['turn'] as num?) ?? 0),
      );
      turnGroups = next;
      notifyListeners();
    } catch (_) {
      // 拉不到时展开区给一句轻提示即可。
    }
  }

  Future<void> clearUsage() async {
    await usage.clear();
    notifyListeners();
  }

  // ---- 会话统计（底栏数据行 + 详情小窗）-----------------------------------
  SessionContextStats? _fallbackContext() {
    final c = models.context;
    if (c == null) return null;
    return SessionContextStats(used: c.used, window: c.window);
  }

  void _publishSessionStats() {
    if (_stateDisposed) return;
    final base = _rawSessionStats ?? SessionStats.empty;
    final fused = base.withFallbackContext(_fallbackContext());
    final next = fused.hasVisibleData ? fused : null;
    final current = sessionStatsNotifier.value;
    if (current?.signature == next?.signature) return;
    sessionStatsNotifier.value = next;
  }

  void _resetSessionStats(String? sessionId) {
    _statsTimer?.cancel();
    _statsTimer = null;
    _rawSessionStats = null;
    _sessionStatsSid = sessionId ?? '';
    _statsPending = false;
    _statsLastAt = null;
    _publishSessionStats();
  }

  /// 节流：流式期间每个状态事件都想要新数字，但最多约 1.7 秒问一次电脑。
  void _scheduleStatsRefresh({int delayMs = 700}) {
    if (_stateDisposed || _statsUnsupported) return;
    if (_statsTimer?.isActive == true) return;
    _statsTimer = Timer(Duration(milliseconds: delayMs), () {
      _statsTimer = null;
      unawaited(refreshSessionStats());
    });
  }

  /// 拉当前绑定会话的官方投影。旧服务端没有这条路由时静默降级（保留模型上下文兜底），
  /// 不弹错、不假装 0。切换会话后返回的旧响应直接丢弃，防串。
  Future<void> refreshSessionStats({bool force = false}) async {
    final client = api;
    if (client == null) return;
    final sid = snap.boundSessionId ?? '';
    if (sid.isEmpty) {
      if (_rawSessionStats != null || _sessionStatsSid.isNotEmpty) {
        _rawSessionStats = null;
        _sessionStatsSid = '';
        _publishSessionStats();
      }
      return;
    }
    if (_statsUnsupported && !force) return;
    if (_statsFetching) {
      _statsPending = true;
      return;
    }
    final now = DateTime.now();
    if (!force &&
        _sessionStatsSid == sid &&
        _statsLastAt != null &&
        now.difference(_statsLastAt!) < const Duration(milliseconds: 900)) {
      return;
    }
    _statsFetching = true;
    _statsLastAt = now;
    if (_sessionStatsSid != sid) {
      _sessionStatsSid = sid;
      _rawSessionStats = null;
      _statsPending = false;
      _publishSessionStats();
    }
    try {
      final data = await client.sessionStats(sessionId: sid);
      if (_stateDisposed || snap.boundSessionId != sid) return;
      _rawSessionStats = data;
      _statsUnsupported = false;
      _publishSessionStats();
    } catch (e) {
      if (e is DshException &&
          (e.status == 404 ||
              e.status == 405 ||
              e.status == 501 ||
              e.code == 'NOT_FOUND' ||
              e.code == 'UNAVAILABLE' ||
              e.code == 'UNSUPPORTED')) {
        // 老服务没有这条接口：底栏退回模型上下文兜底，不反复打扰。
        _statsUnsupported = true;
      }
      // 其他网络瞬断先留着上一份，refresh/重连后再取。
    } finally {
      _statsFetching = false;
      if (_stateDisposed) return;
      final currentSid = snap.boundSessionId ?? '';
      if (_statsPending) {
        _statsPending = false;
        _scheduleStatsRefresh(delayMs: 120);
      } else if (currentSid.isNotEmpty && currentSid != sid) {
        _scheduleStatsRefresh(delayMs: 0);
      }
    }
  }

  Future<void> unpair() async {
    _sessionsEpoch++;
    _statsTimer?.cancel();
    _statsTimer = null;
    _rawSessionStats = null;
    _sessionStatsSid = '';
    _statsPending = false;
    _statsUnsupported = false;
    _statsLastAt = null;
    sessionStatsNotifier.value = null;
    navWorkspaces = const [];
    _wsSessions.clear();
    _wsPending.clear();
    sessionsLoaded = false;
    sessionsLoading = false;
    _historyRev = '';
    _historySid = '';
    _historyInflight = null;
    _historyApiBroken = false;
    _refreshInflight.clear();
    _turnsInflight.clear();
    _sse?.close();
    _sse = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _probe?.cancel();
    _probe = null;
    _turnWatch?.cancel();
    _turnWatch = null;
    _latencyTimer?.cancel();
    _latencyTimer = null;
    _queueTimer?.cancel();
    _queueTimer = null;
    messageQueue.clear();
    _cancelScheduledNotify();
    latencyMs = null;
    latencyAt = null;
    latencyMeasuring = false;
    _hubEpoch = null;
    api?.close();
    api = null;
    account = null;
    snap = Snapshot.empty;
    trajectory = [];
    trajectoryState = '';
    trajectoryReason = null;
    liveToolName = '';
    liveToolArgs = '';
    models = ModelsInfo.unavailable;
    modelLimitCache.clear();
    _lastThinkingEffort.clear();
    modelUsage = null;
    modelUsageError = null;
    modelUsageLoading = false;
    permOptions = const [];
    permCurrent = '';
    permAvailable = false;
    permReadOnly = false;
    permReason = '';
    link = LinkState.offline;
    await store.clear();
    notifyListeners();
  }

  String _humanize(Object e) {
    if (e is DshException) {
      final msg = e.message.trim();
      // 服务端兜底文案不直接甩给用户（例如「内部错误」），统一成可行动的一句。
      if (msg.isEmpty ||
          msg == '内部错误' ||
          msg == 'internal error' ||
          msg == 'Internal Server Error') {
        return '操作失败，请重试';
      }
      final hint = e.hint == null ? '' : '（${e.hint}）';
      return '$msg$hint';
    }
    return '操作失败，请重试';
  }

  @override
  void dispose() {
    _stateDisposed = true;
    _sessionsEpoch++;
    _heartbeat?.cancel();
    _probe?.cancel();
    _turnWatch?.cancel();
    _latencyTimer?.cancel();
    _queueTimer?.cancel();
    _queueTimer = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    _statsFetching = false;
    _statsPending = false;
    _cancelScheduledNotify();
    sessionListNotifier.dispose();
    sessionStatsNotifier.dispose();
    _sse?.close();
    api?.close();
    super.dispose();
  }
}
