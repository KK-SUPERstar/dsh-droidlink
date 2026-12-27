import 'dart:io';

import 'package:dsh_remote/core/sse.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  HttpOverrides? saved;
  setUp(() {
    saved = HttpOverrides.current;
    HttpOverrides.global = null; // 放行 loopback 真实连接
  });
  tearDown(() {
    HttpOverrides.global = saved;
  });

  test('半开连接：超过 staleAfter 没收到任何一行会主动拆流重连', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var conns = 0;
    final responses = <HttpResponse>[];
    server.listen((req) {
      conns++;
      req.response.bufferOutput = false;
      req.response.headers.set('content-type', 'text/event-stream');
      req.response.write('retry: 3000\n\n: connected epoch=t head=1\n\n');
      // 之后故意什么都不写：模拟服务端已经收摊、但这条 TCP 在手机这头没报错
      responses.add(req.response);
    });
    final statuses = <String>[];
    final conn = SseConnection(
      uri: Uri.parse('http://127.0.0.1:${server.port}/events'),
      headers: const {},
      onEvent: (_) {},
      onStatus: (s, {detail}) => statuses.add(s),
      staleAfter: const Duration(milliseconds: 350),
      watchdogEvery: const Duration(milliseconds: 80),
    )..start();
    await Future.delayed(const Duration(milliseconds: 1300));
    conn.close();
    for (final r in responses) {
      try {
        await r.close();
      } catch (_) {}
    }
    await server.close(force: true);
    expect(conns, greaterThanOrEqualTo(2));
    expect(statuses.where((s) => s == 'open').length, greaterThanOrEqualTo(2));
  });

  test('ping 里的 seq 会回调 onServerSeq，且不污染本地游标', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    HttpRequest? held;
    server.listen((req) async {
      held = req;
      req.response.bufferOutput = false;
      req.response.headers.set('content-type', 'text/event-stream');
      req.response.write('retry: 3000\n\n: connected epoch=t head=1\n\n');
      await req.response.flush();
      await Future.delayed(const Duration(milliseconds: 150));
      req.response.write(': ping 5\n\n');
      await req.response.flush();
    });
    final seqs = <int>[];
    final conn = SseConnection(
      uri: Uri.parse('http://127.0.0.1:${server.port}/events'),
      headers: const {},
      onEvent: (_) {},
      onStatus: (_, {detail}) {},
      onServerSeq: seqs.add,
      staleAfter: const Duration(seconds: 30),
    )..start();
    await Future.delayed(const Duration(milliseconds: 500));
    conn.close();
    try {
      await held?.response.close();
    } catch (_) {}
    await server.close(force: true);
    // connected 行只用来立基线（1），不报漏；ping 行的 5 才报——说明中间的事件没在这条流上。
    expect(seqs, <int>[5]);
    expect(conn.lastEventId, '1');
  });

  test('重连带 Last-Event-ID 补发时，connected 的 head 不会误报漏事件', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      req.response.bufferOutput = false;
      req.response.headers.set('content-type', 'text/event-stream');
      req.response.write('retry: 3000\n\n: connected epoch=t head=7\n\n');
      await req.response.flush();
      await Future.delayed(const Duration(milliseconds: 120));
      // 服务端补发的中间事件（id 6、7）
      req.response.write('id: 6\nevent: state\ndata: {"n":1}\n\n');
      req.response.write('id: 7\nevent: state\ndata: {"n":2}\n\n');
      await req.response.flush();
    });
    final seqs = <int>[];
    final conn = SseConnection(
      uri: Uri.parse('http://127.0.0.1:${server.port}/events'),
      headers: const {},
      onEvent: (_) {},
      onStatus: (_, {detail}) {},
      onServerSeq: seqs.add,
      lastEventId: '5',
      staleAfter: const Duration(seconds: 30),
    )..start();
    await Future.delayed(const Duration(milliseconds: 500));
    conn.close();
    await server.close(force: true);
    expect(seqs, isEmpty);
    expect(conn.lastEventId, '7');
  });
}