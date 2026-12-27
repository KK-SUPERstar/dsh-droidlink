import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'config.dart';
import 'model_limits.dart';
import 'session_stats.dart';

/// 服务端按 `code` 分支的错误。文案只用来给人看，判断一律看 [code]。
class DshException implements Exception {
  final String code;
  final String message;
  final String? hint;
  final int? status;
  final Map<String, dynamic> data;

  DshException(
    this.code,
    this.message, {
    this.hint,
    this.status,
    this.data = const {},
  });

  @override
  String toString() => '$code: $message';
}

class HelloInfo {
  final String plugin;
  final int minClient;
  final int eventBuffer;
  final String? boundSessionId;
  final Map<String, dynamic> features;

  HelloInfo({
    required this.plugin,
    required this.minClient,
    required this.eventBuffer,
    required this.boundSessionId,
    required this.features,
  });

  factory HelloInfo.from(Map<String, dynamic> d) {
    final server = (d['server'] as Map?)?.cast<String, dynamic>() ?? {};
    final limits = (d['limits'] as Map?)?.cast<String, dynamic>() ?? {};
    final session = (d['session'] as Map?)?.cast<String, dynamic>();
    return HelloInfo(
      plugin: (server['plugin'] ?? '?').toString(),
      minClient: (d['minClient'] as num?)?.toInt() ?? 0,
      eventBuffer: (limits['eventBuffer'] as num?)?.toInt() ?? 0,
      boundSessionId: session?['boundSessionId'] as String?,
      features: (d['features'] as Map?)?.cast<String, dynamic>() ?? {},
    );
  }
}

class PairResult {
  final Account account;
  final List<String> addresses;
  PairResult(this.account, this.addresses);
}

class SessionInfo {
  final String id;
  final String title;
  final bool running;
  final DateTime lastActivity;
  final int seq;

  SessionInfo({
    required this.id,
    required this.title,
    required this.running,
    required this.lastActivity,
    required this.seq,
  });

  factory SessionInfo.from(Map<String, dynamic> d) => SessionInfo(
    id: (d['id'] ?? '').toString(),
    title: (d['title'] ?? '').toString(),
    running: d['running'] == true,
    lastActivity: DateTime.fromMillisecondsSinceEpoch(
      (d['lastActivity'] as num?)?.toInt() ?? 0,
    ),
    seq: (d['seq'] as num?)?.toInt() ?? 0,
  );
}

/// `/mini/api/state` 的那一份快照（= 机身上的真状态，不是客户端自己攒的）。
class Snapshot {
  final String? boundSessionId;
  final List<SessionInfo> sessions;
  final List<Map<String, dynamic>> history;
  final String historyRev;
  final int historyCount;
  final String live;
  final String? thought;
  final bool running;
  final List<dynamic> queued;
  final bool subagentsRunning;
  final bool loading;
  final bool truncated;
  final String? note;

  Snapshot({
    required this.boundSessionId,
    required this.sessions,
    required this.history,
    required this.historyRev,
    required this.historyCount,
    required this.live,
    required this.thought,
    required this.running,
    required this.queued,
    required this.subagentsRunning,
    required this.loading,
    required this.truncated,
    required this.note,
  });

  static final empty = Snapshot(
    boundSessionId: null,
    sessions: [],
    history: [],
    historyRev: '',
    historyCount: 0,
    live: '',
    thought: null,
    running: false,
    queued: [],
    subagentsRunning: false,
    loading: false,
    truncated: false,
    note: null,
  );

  factory Snapshot.from(Map<String, dynamic> d) => Snapshot(
    boundSessionId: d['boundSessionId'] as String?,
    sessions: ((d['sessions'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => SessionInfo.from(e.cast<String, dynamic>()))
        .toList(),
    history: ((d['history'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList(),
    // 历史指纹（长度:末条时间戳）：rev 没变客户端就不必重拉/重写本地库。
    historyRev: (d['historyRev'] ?? '').toString(),
    historyCount: (d['historyCount'] as num?)?.toInt() ?? 0,
    live: (d['live'] ?? '').toString(),
    thought: (d['thought'] ?? '').toString().isEmpty
        ? null
        : d['thought'].toString(),
    running: d['running'] == true,
    queued: (d['queued'] as List?) ?? const [],
    subagentsRunning: d['subagentsRunning'] == true,
    loading: d['historyLoading'] == true,
    truncated: d['historyTruncated'] == true,
    note: d['historyNote'] as String?,
  );

  SessionInfo? get boundSession {
    for (final s in sessions) {
      if (s.id == boundSessionId) return s;
    }
    return null;
  }

  Snapshot copyWith({
    String? boundSessionId,
    List<SessionInfo>? sessions,
    List<Map<String, dynamic>>? history,
    String? historyRev,
    int? historyCount,
    String? live,
    String? thought,
    bool clearThought = false,
    bool? running,
    List<dynamic>? queued,
    bool? subagentsRunning,
    bool? loading,
    bool? truncated,
    String? note,
  }) => Snapshot(
    boundSessionId: boundSessionId ?? this.boundSessionId,
    sessions: sessions ?? this.sessions,
    history: history ?? this.history,
    historyRev: historyRev ?? this.historyRev,
    historyCount: historyCount ?? this.historyCount,
    live: live ?? this.live,
    thought: clearThought ? null : (thought ?? this.thought),
    running: running ?? this.running,
    queued: queued ?? this.queued,
    subagentsRunning: subagentsRunning ?? this.subagentsRunning,
    loading: loading ?? this.loading,
    truncated: truncated ?? this.truncated,
    note: note ?? this.note,
  );
}

class ModelRef {
  final String provider;
  final String model;
  final String? reasoningEffort;
  const ModelRef({
    required this.provider,
    required this.model,
    this.reasoningEffort,
  });
}

class ModelChoice {
  final String id;
  final String name;
  final String? defaultEffort;
  final List<ModelChoice> efforts;
  const ModelChoice({
    required this.id,
    required this.name,
    this.defaultEffort,
    this.efforts = const [],
  });

  factory ModelChoice.fromEffort(Map<String, dynamic> d) => ModelChoice(
    id: (d['id'] ?? '').toString(),
    name: (d['name'] ?? d['id'] ?? '').toString(),
  );

  factory ModelChoice.fromModel(Map<String, dynamic> d) {
    final reasoning = (d['reasoning'] as Map?)?.cast<String, dynamic>();
    final defEffort = (reasoning?['defaultEffort'] ?? '').toString().trim();
    return ModelChoice(
      id: (d['id'] ?? '').toString(),
      name: (d['name'] ?? d['id'] ?? '').toString(),
      defaultEffort: defEffort.isEmpty ? null : defEffort,
      efforts: ((reasoning?['efforts'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => ModelChoice.fromEffort(e.cast<String, dynamic>()))
          .toList(),
    );
  }
}

class ModelGroup {
  final String id;
  final String name;
  final List<ModelChoice> models;
  const ModelGroup({
    required this.id,
    required this.name,
    this.models = const [],
  });

  factory ModelGroup.from(Map<String, dynamic> d) => ModelGroup(
    id: (d['id'] ?? '').toString(),
    name: (d['name'] ?? d['id'] ?? '').toString(),
    models: ((d['models'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => ModelChoice.fromModel(e.cast<String, dynamic>()))
        .toList(),
  );
}

/// 上下文用量：分子分母缺任何一半就是 null —— 不知道就说不知道。
class ContextUsage {
  final int used;
  final int window;
  const ContextUsage(this.used, this.window);

  int get percent {
    if (window <= 0) return 0;
    final p = (used / window * 100).round();
    return p > 100 ? 100 : p;
  }
}

class ModelsInfo {
  final bool available;
  final ModelRef? current;
  final ContextUsage? context;
  final List<ModelGroup> groups;

  const ModelsInfo({
    required this.available,
    this.current,
    this.context,
    this.groups = const [],
  });

  static const unavailable = ModelsInfo(available: false);

  factory ModelsInfo.from(Map<String, dynamic> d) {
    final cur = (d['current'] as Map?)?.cast<String, dynamic>();
    final ctx = (d['context'] as Map?)?.cast<String, dynamic>();
    final used = (ctx?['used'] as num?)?.toInt();
    final window = (ctx?['window'] as num?)?.toInt();
    return ModelsInfo(
      available: d['ok'] == true,
      current: cur == null || (cur['model'] ?? '') == ''
          ? null
          : ModelRef(
              provider: (cur['provider'] ?? '').toString(),
              model: cur['model'].toString(),
              reasoningEffort: cur['reasoningEffort'] as String?,
            ),
      context: (used != null && window != null && used > 0 && window > 0)
          ? ContextUsage(used, window)
          : null,
      groups: ((d['groups'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => ModelGroup.from(e.cast<String, dynamic>()))
          .toList(),
    );
  }

  String groupNameOf(String providerId) {
    for (final g in groups) {
      if (g.id == providerId) return g.name;
    }
    return providerId;
  }

  ModelChoice? modelOf(String providerId, String modelId) {
    for (final g in groups) {
      if (g.id != providerId) continue;
      for (final m in g.models) {
        if (m.id == modelId) return m;
      }
    }
    return null;
  }
}

/// 一条通路两种出口的客户端：新契约 `/api/v1/*`（只认 Bearer）+ 配对与快照仍在的老接口。

Map<String, dynamic> _decodeJsonObject(String text, int status) {
  try {
    final v = jsonDecode(text);
    if (v is Map) return v.cast<String, dynamic>();
    throw DshException(
      'BAD_RESPONSE',
      '服务端返回的 JSON 不是对象（HTTP $status）。',
      status: status,
    );
  } on DshException {
    rethrow;
  } catch (_) {
    throw DshException(
      'BAD_RESPONSE',
      '服务端回了个读不懂的东西（HTTP $status）。',
      status: status,
    );
  }
}

/// 解析 v1 统一信封。兼容旧服务或网关直接回 `{error: "字符串"}` 的形状，
/// 绝不把 String 当 Map 强转。
Map<String, dynamic> parseV1Body(String text, int status) {
  final env = _decodeJsonObject(text, status);
  final data = env['data'] is Map
      ? (env['data'] as Map).cast<String, dynamic>()
      : <String, dynamic>{};
  if (env['ok'] == true && status < 400) {
    return data;
  }
  final rawErr = env['error'];
  String code = 'HTTP_${status}';
  String message = '请求失败（HTTP $status）';
  String? hint;
  if (rawErr is Map) {
    code = (rawErr['code'] ?? code).toString();
    message = (rawErr['message'] ?? message).toString();
    hint = rawErr['hint']?.toString();
  } else if (rawErr != null && rawErr.toString().isNotEmpty) {
    message = rawErr.toString();
    if (status == 404) code = 'NOT_FOUND';
  }
  if (code == 'UNAUTHORIZED' || code == 'INVALID_DEVICE') status = 401;
  if (status == 401 || status == 403 || code == 'UNAUTHORIZED')
    code = 'UNAUTHORIZED';
  throw DshException(code, message, hint: hint, status: status, data: data);
}

class DshApi {
  String baseUrl;
  String? credential;
  final http.Client _client = http.Client();

  DshApi({required this.baseUrl, this.credential});

  String get _base => baseUrl.endsWith('/')
      ? baseUrl.substring(0, baseUrl.length - 1)
      : baseUrl;

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$_base$path').replace(queryParameters: query);

  Map<String, String> _headers({bool json = true, Map<String, String>? extra}) {
    final h = <String, String>{'Accept': 'application/json'};
    if (json) h['Content-Type'] = 'application/json; charset=utf-8';
    if (credential != null && credential!.isNotEmpty) {
      // 新契约 `/api/v1/*` 认 Bearer；老接口 `/mini/api/*` 认 `x-mini-device`。
      // 两个都带上：一套凭据，两种门。
      h['Authorization'] = 'Bearer $credential';
      h['x-mini-device'] = credential!;
    }
    if (extra != null) h.addAll(extra);
    return h;
  }

  /// 新契约统一信封。
  Future<Map<String, dynamic>> _v1(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    Map<String, String>? headers,
  }) async {
    final uri = _uri(path, query);
    http.Response res;
    try {
      if (method == 'GET') {
        res = await _client
            .get(uri, headers: _headers(json: false, extra: headers))
            .timeout(const Duration(seconds: 20));
      } else {
        res = await _client
            .post(
              uri,
              headers: _headers(extra: headers),
              body: body == null ? null : jsonEncode(body),
            )
            .timeout(const Duration(seconds: 30));
      }
    } on TimeoutException {
      throw DshException('TIMEOUT', '连不上这台电脑（超时）。');
    } catch (e) {
      throw DshException('NETWORK', '网络不通：$e');
    }
    return parseV1Body(utf8.decode(res.bodyBytes), res.statusCode);
  }

  /// 老接口：直接回 JSON 对象，错误用 HTTP 状态码 + `{error}`。
  Future<Map<String, dynamic>> _legacy(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
  }) async {
    final uri = _uri(path, query);
    http.Response res;
    try {
      if (method == 'GET') {
        res = await _client
            .get(uri, headers: _headers(json: false))
            .timeout(const Duration(seconds: 20));
      } else {
        res = await _client
            .post(
              uri,
              headers: _headers(),
              body: body == null ? null : jsonEncode(body),
            )
            .timeout(const Duration(seconds: 30));
      }
    } on TimeoutException {
      throw DshException('TIMEOUT', '连不上这台电脑（超时）。');
    } catch (e) {
      throw DshException('NETWORK', '网络不通：$e');
    }
    final decoded = _decodeJsonObject(
      utf8.decode(res.bodyBytes),
      res.statusCode,
    );
    if (res.statusCode >= 400) {
      final rawErr = decoded['error'];
      final msg = rawErr is Map
          ? (rawErr['message'] ?? rawErr['code'] ?? 'HTTP ${res.statusCode}')
                .toString()
          : (rawErr ?? 'HTTP ${res.statusCode}').toString();
      throw DshException(
        res.statusCode == 401 || res.statusCode == 403
            ? 'UNAUTHORIZED'
            : (res.statusCode == 429 ? 'RATE_LIMITED' : 'BAD_REQUEST'),
        msg,
        status: res.statusCode,
      );
    }
    return decoded;
  }

  Future<HelloInfo> hello() async {
    final data = await _v1('GET', '/api/v1/hello');
    return HelloInfo.from(data);
  }

  /// 用一次性 grant 换设备凭据。grant 来自电脑上二维码/配对链接。
  Future<PairResult> nativePair(
    String grant, {
    String name = 'Flutter 客户端',
  }) async {
    final saved = credential;
    credential = null; // 这条路本来就不该带旧凭据
    try {
      final map = await _legacy(
        'POST',
        '/mini/api/native-pair',
        body: {'grant': grant, 'name': name},
      );
      final id = (map['deviceId'] ?? '').toString();
      final secret = (map['deviceSecret'] ?? '').toString();
      if (id.isEmpty || secret.isEmpty) {
        throw DshException('PAIR_FAILED', '配对成功但没拿到凭据。');
      }
      final account = Account(
        baseUrl: _base,
        deviceId: id,
        deviceSecret: secret,
        machine: map['machine'] as String?,
        keyId: map['keyId'] as String?,
        keyFp: map['keyFp'] as String?,
      );
      credential = account.credential;
      final addresses = ((map['addresses'] as List?) ?? [])
          .map((e) => e.toString())
          .toList();
      return PairResult(account, addresses);
    } finally {
      if (credential == null) credential = saved;
    }
  }

  Future<Snapshot> state() async {
    final data = await _v1('GET', '/api/v1/snapshot');
    return Snapshot.from(data);
  }

  /// 增量历史：只回 `timestamp > sinceTs` 的那几条（服务端快照只带最近一段，
  /// 完整历史走这里）。`truncated=true` 时把 sinceTs 退到返回条目的最早时间再拉一次。
  Future<Map<String, dynamic>> history({
    String? sessionId,
    int sinceTs = 0,
    int? beforeTs,
    int limit = 400,
  }) async {
    return _v1(
      'GET',
      '/api/v1/history',
      query: {
        if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
        if (beforeTs != null) 'beforeTs': beforeTs.toString(),
        'sinceTs': sinceTs.toString(),
        'limit': limit.toString(),
      },
    );
  }

  /// 电脑端事件账本的轻量探针：最新事件号 head、当前 SSE 订阅数、epoch。
  /// 用来发现「手机以为连着、其实服务端早就没这条流了」的假在线。
  Future<Map<String, dynamic>> streamState() async {
    return _v1('GET', '/api/v1/state');
  }

  Future<void> bind(String sessionId) async {
    await _v1('POST', '/api/v1/bind', body: {'sessionId': sessionId});
  }

  /// 模型目录 + 上下文用量（这台电脑现在认哪几个模型、这条会话占了多少窗口）。
  Future<ModelsInfo> models() async {
    final data = await _v1('GET', '/api/v1/models');
    return ModelsInfo.from({...data, 'ok': true});
  }

  /// 改模型。作用在**当前绑定**的那条会话上（服务端就是这么定义的）。
  Future<void> setModel({
    required String provider,
    required String model,
    String? reasoningEffort,
  }) async {
    await _v1(
      'POST',
      '/api/v1/models',
      body: {
        'provider': provider,
        'model': model,
        if (reasoningEffort != null) 'reasoningEffort': reasoningEffort,
      },
    );
  }

  /// 一个模型的长度设置：上下文窗口 / 最大输出 token 数（模型目录级配置）。
  Future<ModelLimits> modelLimits({
    required String provider,
    required String model,
  }) async {
    final data = await _v1(
      'GET',
      '/api/v1/model-limits',
      query: {'provider': provider, 'model': model},
    );
    return ModelLimits.from(data);
  }

  /// 改模型长度。[patch] 里只放要改的字段：数字 = 设成这个数，null = 恢复默认。
  /// 返回改完后的最新值（以电脑端 settings 里的实际结果为准）。
  Future<ModelLimits> setModelLimits(
    String provider,
    String model,
    Map<String, dynamic> patch,
  ) async {
    final data = await _v1(
      'POST',
      '/api/v1/model-limits',
      body: {'provider': provider, 'model': model, ...patch},
    );
    return ModelLimits.from(data);
  }

  /// 全机按模型汇总的 token 用量（设置页「各模型用量」）。
  Future<Map<String, dynamic>> modelUsage({bool refresh = false}) async {
    return _v1(
      'GET',
      '/api/v1/model-usage',
      query: {if (refresh) 'refresh': '1'},
    );
  }

  /// 当前会话的实时统计：轮次/步数/速度、Token 用量与缓存命中、上下文组成。
  /// 旧服务端没有这条路由时会抛 NOT_FOUND，由 AppState 静默降级。
  Future<SessionStats> sessionStats({required String sessionId}) async {
    final data = await _v1(
      'GET',
      '/api/v1/session-stats',
      query: {'session': sessionId},
    );
    return SessionStats.from(data);
  }

  /// 发一句话。带幂等键：移动网络会重试，重试不能让 agent 跑两遍。
  Future<Map<String, dynamic>> sendMessage(
    String text, {
    String? clientMsgId,
    List<String> uploadIds = const [],
  }) async {
    final key = clientMsgId ?? DateTime.now().microsecondsSinceEpoch.toString();
    return _v1(
      'POST',
      '/api/v1/messages',
      body: {
        'text': text,
        'clientMsgId': key,
        if (uploadIds.isNotEmpty) 'uploadIds': uploadIds,
      },
      headers: {'Idempotency-Key': key},
    );
  }

  /// 停。走新契约（服务端把它转发给 `/mini/api/stop` 那一套实现）。
  Future<void> stop() async {
    await _v1('POST', '/api/v1/stop', body: const <String, dynamic>{});
  }

  /// 还挂着的待审批 / 待回答（锁屏后被唤醒时用它画按钮）。
  Future<List<dynamic>> pending() async {
    final data = await _v1('GET', '/api/v1/pending');
    final all = <dynamic>[];
    for (final key in ['questions', 'approvals']) {
      final list = data[key];
      if (list is List) all.addAll(list);
    }
    return all;
  }

  /// 回一道题。电脑端要的形状是 `answers: [{id: 题号, selected: [选中的选项文案...], custom?: 自己写的}]`
  /// ——不是一段纯文本。发错了电脑会回 400「答案格式不对」。
  Future<void> answer(String id, List<Map<String, dynamic>> answers) async {
    await _v1('POST', '/api/v1/answer', body: {'id': id, 'answers': answers});
  }

  /// 不答了，把这道题还给电脑（服务端按 cancel 处理，和手机断开同一条路）。
  Future<void> cancelAnswer(String id) async {
    await _v1('POST', '/api/v1/answer', body: {'id': id, 'cancel': true});
  }

  /// 批准 / 拒绝一次工具调用。
  Future<void> approve(String id, {required bool allow}) async {
    await _v1(
      'POST',
      '/api/v1/approval',
      body: {'id': id, 'decision': allow ? 'allow' : 'deny'},
    );
  }

  /// 本机版本与能力探测（确认跑的是不是新代码）。
  Future<Map<String, dynamic>> version() async {
    return _v1('GET', '/api/v1/version');
  }

  // ---- 下面这些是「电脑上的东西」，手机端逐条接进来（2026-12-26 补齐）----
  // 都是 v1 转发给老实现，所以形状跟 `/mini/api/*` 一致；这里只做取值，不改形状。

  /// 这一轮到底怎么干出来的：每轮的步骤、工具调用、产出。
  Future<Map<String, dynamic>> trajectory({
    String? sessionId,
    bool full = false,
    int? turn,
  }) async {
    return _v1(
      'GET',
      '/api/v1/trajectory',
      query: {
        if (sessionId != null) 'sessionId': sessionId,
        if (full) 'full': '1',
        if (turn != null) 'turn': '$turn',
      },
    );
  }

  /// 电脑上的工作区（左边导航那片树）。
  Future<Map<String, dynamic>> workspaces({bool refresh = false}) async {
    return _v1(
      'GET',
      '/api/v1/workspaces',
      query: refresh ? {'refresh': '1'} : null,
    );
  }

  /// 把一个电脑上的文件夹登记成工作区（新建会话时「换个文件夹」）。
  /// 返回里的 `workspace` 是登记好的那一个（已经登记过时 `created=false`，同样带回来）。
  Future<Map<String, dynamic>> createWorkspace(String path) async {
    return _v1('POST', '/api/v1/workspaces', body: {'path': path});
  }

  /// 挑工作区第一屏的常用位置：主目录、最近用过、盘符。
  Future<Map<String, dynamic>> browseRoots() async {
    return _v1('GET', '/api/v1/browse/roots');
  }

  /// 列一个目录下的子文件夹（只列文件夹，不读文件内容）。
  Future<Map<String, dynamic>> browse(String path) async {
    return _v1('GET', '/api/v1/browse', query: {'path': path});
  }

  /// 在指定目录下新建一个子文件夹。
  Future<Map<String, dynamic>> makeDirectory(String path, String name) async {
    return _v1(
      'POST',
      '/api/v1/browse/mkdir',
      body: {'path': path, 'name': name},
    );
  }

  /// 某个工作区下的全部会话（新的在前，已归档的也一起带上）。
  ///
  /// 返回里的 `pending` 是「还有几条标题电脑还在后台读日志」，不是失败：
  /// 过一会儿再问一次，标题就补齐了（读过的标题电脑会缓存）。
  Future<Map<String, dynamic>> workspaceSessions(
    String workspaceId, {
    int limit = 500,
    bool refresh = false,
  }) async {
    return _v1(
      'GET',
      '/api/v1/workspaces/$workspaceId/sessions',
      query: {'limit': '$limit', 'archived': '1', if (refresh) 'refresh': '1'},
    );
  }

  /// 斜杠指令名单。拿不到时服务端回 UNAVAILABLE，界面要说清原因，不能装空列表。
  Future<Map<String, dynamic>> commands() async {
    return _v1('GET', '/api/v1/commands');
  }

  /// 当前会话的权限档位。
  Future<Map<String, dynamic>> permissions() async {
    return _v1('GET', '/api/v1/permissions');
  }

  /// 切权限档位（`name` 取 `/permissions` 回来的 options[].value）。
  Future<Map<String, dynamic>> setPermission(String name) async {
    return _v1('POST', '/api/v1/permissions', body: {'name': name});
  }

  /// 正在跑的子智能体。
  Future<Map<String, dynamic>> subagents() async {
    return _v1('GET', '/api/v1/subagents');
  }

  /// 停掉一道子智能体当前这一轮（父会话由服务端自己取，不用传）。
  Future<Map<String, dynamic>> stopSubagent(
    String id, {
    String mode = '',
  }) async {
    return _v1(
      'POST',
      '/api/v1/subagent/stop',
      body: {'id': id, if (mode.isNotEmpty) 'mode': mode},
    );
  }

  Future<void> renameSession(String sessionId, String title) async {
    await _v1(
      'POST',
      '/api/v1/session/rename',
      body: {'sessionId': sessionId, 'title': title},
    );
  }

  Future<void> pinSession(String sessionId, {required bool pinned}) async {
    await _v1(
      'POST',
      '/api/v1/session/pin',
      body: {'sessionId': sessionId, 'pinned': pinned},
    );
  }

  Future<void> archiveSession(
    String sessionId, {
    required bool archived,
    bool stop = false,
  }) async {
    await _v1(
      'POST',
      '/api/v1/session/archive',
      body: {
        'sessionId': sessionId,
        'archived': archived,
        if (stop) 'stop': true,
      },
    );
  }

  Future<void> unarchiveSession(String sessionId) async {
    await _v1(
      'POST',
      '/api/v1/session/unarchive',
      body: {'sessionId': sessionId},
    );
  }

  /// 在一个工作区里新建会话，建完电脑那边会直接把手机绑过去。
  Future<Map<String, dynamic>> createSession(String workspaceId) async {
    return _v1(
      'POST',
      '/api/v1/workspaces/$workspaceId/sessions',
      body: const {},
    );
  }

  /// 执行一条斜杠指令（`/compact` 之类）。指令跑起来之后的结果在事件流里。
  Future<void> command(String line) async {
    await _v1('POST', '/api/v1/command', body: {'line': line});
  }

  /// 撤掉一条还在排队的指令。
  Future<void> unqueue(String id) async {
    await _v1('POST', '/api/v1/unqueue', body: {'id': id});
  }

  Future<Map<String, dynamic>> todos() async {
    return _v1('GET', '/api/v1/todos');
  }

  /// 电脑上的插件清单（只读：DSH 的插件管理在电脑端做）。
  Future<Map<String, dynamic>> plugins() async {
    return _v1('GET', '/api/v1/plugins');
  }

  /// 把字节直接 POST 上去当附件，拿到 `uploadId` 再随消息发。
  Future<String> uploadBytes(String name, List<int> bytes) async {
    final uri = _uri('/api/v1/upload', {'name': name});
    http.Response res;
    try {
      final req = http.Request('POST', uri)
        ..headers.addAll(_headers(json: false))
        ..headers['Content-Type'] = 'application/octet-stream'
        ..headers['Content-Length'] = '${bytes.length}'
        ..bodyBytes = bytes;
      final streamed = await _client
          .send(req)
          .timeout(const Duration(seconds: 120));
      res = await http.Response.fromStream(streamed);
    } on TimeoutException {
      throw DshException('TIMEOUT', '上传超时了。');
    } catch (e) {
      throw DshException('NETWORK', '上传失败：$e');
    }
    Map<String, dynamic> env;
    try {
      env = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw DshException(
        'BAD_RESPONSE',
        '上传回了读不懂的东西（HTTP ${res.statusCode}）。',
        status: res.statusCode,
      );
    }
    if (env['ok'] == true) {
      return ((env['data'] as Map?)?['uploadId'] ?? '').toString();
    }
    final err = (env['error'] as Map?)?.cast<String, dynamic>() ?? {};
    throw DshException(
      (err['code'] ?? 'UPLOAD_FAILED').toString(),
      (err['message'] ?? '上传失败').toString(),
      status: res.statusCode,
    );
  }

  Future<Map<String, dynamic>> forkSession(String sessionId) async {
    return _v1('POST', '/api/v1/session/fork', body: {'sessionId': sessionId});
  }

  /// 已安排（DSH 的 dsh-schedule 服务）：列表 / 新建 / 立即运行 / 暂停恢复删除。
  Future<Map<String, dynamic>> scheduleList({
    bool? active,
    int limit = 100,
    int offset = 0,
  }) async {
    return _v1(
      'GET',
      '/api/v1/schedule',
      query: {
        if (active != null) 'active': active ? 'true' : 'false',
        'limit': '$limit',
        'offset': '$offset',
      },
    );
  }

  Future<Map<String, dynamic>> scheduleCreate(
    Map<String, dynamic> request,
  ) async {
    return _v1('POST', '/api/v1/schedule', body: request);
  }

  Future<Map<String, dynamic>> scheduleRun(String id) async {
    return _v1('POST', '/api/v1/schedule/run', body: {'id': id});
  }

  Future<Map<String, dynamic>> scheduleEdit(
    Map<String, dynamic> request,
  ) async {
    return _v1('POST', '/api/v1/schedule/edit', body: request);
  }

  /// 生成 / 撤销限时只读分享链接。链接本身走公开的 /api/v1/share/view/<token>。
  Future<Map<String, dynamic>> shareCreate(
    String sessionId, {
    int ttlMinutes = 60,
  }) async {
    return _v1(
      'POST',
      '/api/v1/share/create',
      body: {'sessionId': sessionId, 'ttlMinutes': ttlMinutes},
    );
  }

  Future<Map<String, dynamic>> shareRevoke(String token) async {
    return _v1('POST', '/api/v1/share/revoke', body: {'token': token});
  }

  /// 在线心跳：让电脑端知道这台手机还连着（决定要不要把通知推过来）。
  Future<void> heartbeat({bool foreground = true}) async {
    await _v1('POST', '/api/v1/heartbeat', body: {'foreground': foreground});
  }

  void close() => _client.close();
}

/// 从一段粘贴进来的东西里捞出 grant：
/// 支持完整配对链接（`...?token=xxx` / `...&grant=xxx`）、`grant=xxx`、或者直接一串 grant。
///
/// **只粘到密钥段要能认出来**：链接里 `#e2ee=v1.<keyId>.<rk>` 那一段看起来也像一串
/// base64，但它不是配对码。手机复制长链接时很容易只复制到最后一截，那一下必须
/// 明确说「你只粘到了密钥段」，而不是回一句「配对链接已失效」让人以为码废了。
bool looksLikeE2eeFragment(String text) {
  final t = text.trim();
  if (t.isEmpty) return false;
  // 完整二维码链接里本来就会带 #e2ee=v1... 片段：只要 query 里能取出 grant/token，
  // 它就是有效配对链接，不能误杀成“密钥段”。
  final u = Uri.tryParse(t);
  if (u != null && u.hasQuery) {
    for (final k in ['grant', 'token', 'g']) {
      final v = u.queryParameters[k];
      if (v != null && v.isNotEmpty) return false;
    }
  }
  if (RegExp(r'(?:^|[?&#])(?:token|grant)=([A-Za-z0-9._\-]+)').hasMatch(t))
    return false;
  return t.startsWith('e2ee=') ||
      t.startsWith('#e2ee=') ||
      (t.startsWith('v1.') && t.split('.').length >= 3);
}

String? extractGrant(String input) {
  final text = input.trim();
  if (text.isEmpty) return null;
  final uri = Uri.tryParse(text);
  if (uri != null && uri.hasQuery) {
    for (final key in ['grant', 'token', 'g']) {
      final v = uri.queryParameters[key];
      if (v != null && v.isNotEmpty) return v;
    }
  }
  final qm = RegExp(r'(?:^|[?&#])(?:token|grant)=([A-Za-z0-9._\-]+)')
      .firstMatch(text);
  if (qm != null) return qm.group(1);
  // 到这里仍含 e2ee= 的，说明只有密钥段、没有配对 grant，不能拿它去配对。
  if (text.contains('e2ee=')) return null;
  // 6 位短配对码（服务端按 code 反查 grant，见 lib/index.js 的 pairCodeOf）
  if (RegExp(r'^[0-9A-Za-z]{6}$').hasMatch(text)) return text.toUpperCase();
  // 带点的多段（`v1.xxx.yyy`）是密钥，不是配对码
  if (text.contains('.') && text.split('.').length >= 3) return null;
  if (RegExp(r'^[A-Za-z0-9_\-]{16,}$').hasMatch(text)) return text;
  return null;
}

/// 从配对链接里捞基地址：`https://dsh.example.com/pair?token=...` → `https://dsh.example.com`
/// 是否属于局域网/回环地址（这类地址允许走 http 明文）
bool isLocalHostName(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' || h.endsWith('.local')) return true;
  final parts = h.split('.');
  if (parts.length != 4) return false;
  final nums = <int>[];
  for (final p in parts) {
    final v = int.tryParse(p);
    if (v == null || v < 0 || v > 255) return false;
    nums.add(v);
  }
  if (nums[0] == 10 || nums[0] == 127) return true;
  if (nums[0] == 192 && nums[1] == 168) return true;
  if (nums[0] == 172 && nums[1] >= 16 && nums[1] <= 31) return true;
  if (nums[0] == 169 && nums[1] == 254) return true;
  return false;
}

String? extractBaseUrl(String input) {
  final text = input.trim();
  final uri = Uri.tryParse(text);
  if (uri == null || !uri.hasScheme) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;
  // 防降级：公网地址必须走 https，只有局域网/回环才允许 http 明文。
  if (scheme == 'http' && !isLocalHostName(uri.host)) return null;
  final port = uri.hasPort ? ':${uri.port}' : '';
  return '${uri.scheme}://${uri.host}$port';
}
