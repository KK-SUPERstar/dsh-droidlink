import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class SseEvent {
  final int? id;
  final String event;
  final String data;

  SseEvent({this.id, required this.event, required this.data});

  Object? get json {
    if (data.isEmpty) return null;
    try {
      return jsonDecode(data);
    } catch (_) {
      return null;
    }
  }
}

/// 自写的 SSE 客户端。
///
/// 为什么要自己写：`/api/v1/events` 的续传靠 `Last-Event-ID`，而市面上的包装层
/// 大多把 `id:` 丢掉、或者自动重连时从零开始——那样一次锁屏就要整份重拉。
/// 这里做四件事：记最后一条 `id:`、断了带上它重连、`retry:` 说什么就等多久、
/// **盯住“多久没收到任何一行”**。
///
/// 最后这条是 10-25 真机踩出来的：手机切网/VPN 换出口后，旧 TCP 是**半开**的——
/// 电脑那头写失败已经把连接收摊了（服务端 subscribers=0），手机这头的 socket
/// 却既不报错也不 EOF，`open` 状态和界面上的「正在运行」能一直挂两分钟。
/// 服务端每 25 秒会发一行 `: ping <seq>`，所以只要超过 [staleAfter] 没收到
/// 任何一行（注释也算），就判定这条流已死，主动拆掉重连。
class SseConnection {
  final Uri uri;
  final Map<String, String> headers;
  final void Function(SseEvent event) onEvent;
  final void Function(String status, {String? detail}) onStatus;

  /// 服务端 `: connected ... head=N` 或 `: ping N` 里的最新事件号。
  /// 客户端拿它跟自己的 [lastEventId] 比对，能当场发现“漏事件了”。
  final void Function(int seq)? onServerSeq;

  /// 多久没收到任何一行就判定死链。服务端 ping 间隔 25s，这里留一次余量。
  final Duration staleAfter;
  final Duration watchdogEvery;

  http.Client? _client;
  StreamSubscription<String>? _sub;
  Timer? _retryTimer;
  Timer? _watchdog;
  DateTime? _lastLineAt;
  bool _closed = false;
  bool _everOpen = false;
  int _attempt = 0;
  int _generation = 0;
  int _retryMs = 3000;
  String? lastEventId;

  SseConnection({
    required this.uri,
    required this.headers,
    required this.onEvent,
    required this.onStatus,
    this.onServerSeq,
    this.lastEventId,
    this.staleAfter = const Duration(seconds: 45),
    this.watchdogEvery = const Duration(seconds: 5),
  });

  bool get connected => _sub != null;

  void start() {
    _closed = false;
    _connectOnce();
  }

  Future<void> _connectOnce() async {
    if (_closed) return;
    final gen = ++_generation;
    _watchdog?.cancel();
    _watchdog = null;
    await _sub?.cancel();
    _sub = null;
    _client?.close();
    _client = null;

    final client = http.Client();
    _client = client;
    final request = http.Request('GET', uri);
    request.headers.addAll({
      'Accept': 'text/event-stream',
      'Cache-Control': 'no-cache',
      ...headers,
    });
    if (lastEventId != null) request.headers['Last-Event-ID'] = lastEventId!;

    onStatus(_everOpen ? 'reconnecting' : 'connecting');

    try {
      final response = await client.send(request).timeout(const Duration(seconds: 20));
      if (gen != _generation || _closed) return;
      if (response.statusCode >= 400) {
        final body = await response.stream.bytesToString();
        onStatus('error', detail: 'HTTP ${response.statusCode} ${body.trim()}');
        _scheduleReconnect();
        return;
      }
      _attempt = 0;
      _everOpen = true;
      _lastLineAt = DateTime.now();
      _startWatchdog(gen);
      onStatus('open');

      String? eventName;
      int? eventId;
      final buffer = StringBuffer();

      _sub = response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (gen != _generation) return;
          // 任何一行（包括 `: ping` 这种注释）都算“这条流还活着”。
          _lastLineAt = DateTime.now();
          if (line.isEmpty) {
            // 空行 = 一条事件结束
            final data = buffer.toString();
            buffer.clear();
            if (data.isNotEmpty || eventName != null) {
              onEvent(SseEvent(
                id: eventId,
                event: eventName ?? 'message',
                data: data.endsWith('\n') ? data.substring(0, data.length - 1) : data,
              ));
            }
            eventName = null;
            eventId = null;
            return;
          }
          if (line.startsWith(':')) {
            // 注释行：`: connected epoch=... head=N` / `: ping N`
            final m = RegExp(r'^(?::\s*connected[^\n]*\bhead=(\d+))|(?:^:\s*ping\s+(\d+))')
                .firstMatch(line);
            final raw = m?.group(1) ?? m?.group(2);
            final seq = raw == null ? null : int.tryParse(raw);
            if (line.startsWith(': connected')) {
              // 首次连上、本地还没有游标时，把 head 记成游标基线：
              // 之后重连带 Last-Event-ID 就能从这一刻往后补。
              // 注意：已有游标时不能拿 connected 的 head 报「漏事件」——
              // 服务端紧接着就会把中间的事件一条条补发过来。
              if (lastEventId == null && seq != null) lastEventId = '$seq';
            } else if (seq != null) {
              // `: ping N` 时，N 之前的事件一定已经写在这条流上了。
              onServerSeq?.call(seq);
            }
            return;
          }
          final idx = line.indexOf(':');
          final field = idx < 0 ? line : line.substring(0, idx);
          var value = idx < 0 ? '' : line.substring(idx + 1);
          if (value.startsWith(' ')) value = value.substring(1);
          switch (field) {
            case 'id':
              final seq = int.tryParse(value);
              if (seq != null) {
                eventId = seq;
                lastEventId = value;
              }
              break;
            case 'event':
              eventName = value;
              break;
            case 'data':
              buffer.write(value);
              buffer.write('\n');
              break;
            case 'retry':
              final ms = int.tryParse(value);
              if (ms != null && ms >= 500 && ms <= 60000) _retryMs = ms;
              break;
            default:
              break;
          }
        },
        onError: (Object err) {
          if (gen != _generation) return;
          _detach();
          onStatus('error', detail: '$err');
          _scheduleReconnect();
        },
        onDone: () {
          if (gen != _generation || _closed) return;
          _detach();
          onStatus('closed');
          _scheduleReconnect();
        },
        cancelOnError: true,
      );
    } catch (err) {
      if (gen != _generation || _closed) return;
      _detach();
      onStatus('error', detail: '$err');
      _scheduleReconnect();
    }
  }

  void _startWatchdog(int gen) {
    _watchdog?.cancel();
    _watchdog = Timer.periodic(watchdogEvery, (_) {
      if (_closed || gen != _generation || _sub == null) return;
      final at = _lastLineAt;
      if (at == null) return;
      if (DateTime.now().difference(at) > staleAfter) {
        // 半开连接：没报错也没 EOF，但服务端的 ping 早就不来了。
        forceReconnect();
      }
    });
  }

  /// 丢掉当前连接立刻重连（不等退避）。用于看门狗判死、回到前台、探测发现漏事件。
  void forceReconnect() {
    if (_closed) return;
    final wasConnected = _sub != null || _client != null;
    _generation++;
    _detach();
    _retryTimer?.cancel();
    _attempt = 0;
    if (wasConnected || _everOpen) onStatus('reconnecting');
    _retryTimer = Timer(const Duration(milliseconds: 250), () {
      if (!_closed) _connectOnce();
    });
  }

  void _detach() {
    _watchdog?.cancel();
    _watchdog = null;
    _lastLineAt = null;
    final sub = _sub;
    _sub = null;
    sub?.cancel();
    _client?.close();
    _client = null;
  }

  void _scheduleReconnect() {
    if (_closed) return;
    _detach();
    _attempt += 1;
    // 退避，但有上限：手机上切一次网不该等半分钟
    final delay = (_retryMs * (1 << (_attempt - 1).clamp(0, 3))).clamp(1000, 15000);
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(milliseconds: delay), () {
      if (!_closed) _connectOnce();
    });
  }

  void close() {
    _closed = true;
    _generation++;
    _retryTimer?.cancel();
    _watchdog?.cancel();
    _watchdog = null;
    _sub?.cancel();
    _sub = null;
    _client?.close();
    _client = null;
  }
}