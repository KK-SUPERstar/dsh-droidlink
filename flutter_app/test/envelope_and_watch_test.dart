
import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/core/sse.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parseV1Body handles string error without Map cast crash', () {
    expect(
      () => parseV1Body('{"ok":false,"error":"Not found"}', 404),
      throwsA(isA<DshException>()
          .having((e) => e.code, 'code', 'NOT_FOUND')
          .having((e) => e.message, 'message', 'Not found')),
    );
  });

  test('parseV1Body handles structured error and ok data', () {
    expect(parseV1Body('{"ok":true,"data":{"head":3}}', 200)['head'], 3);
    expect(
      () => parseV1Body('{"ok":false,"error":{"code":"UNAUTHORIZED","message":"expired"}}', 401),
      throwsA(isA<DshException>()
          .having((e) => e.code, 'code', 'UNAUTHORIZED')
          .having((e) => e.status, 'status', 401)),
    );
  });

  test('parseV1Body handles non-object JSON without crashing', () {
    expect(() => parseV1Body('<html>404</html>', 404), throwsA(isA<DshException>()));
    expect(() => parseV1Body('[1,2]', 200), throwsA(isA<DshException>()));
  });

  test('state snapshot with running=false stops running state and clears tool shadow', () {
    final s = AppState();
    s.debugOnEvent(SseEvent(
      id: 1,
      event: 'status',
      data: '{"running":true}',
    ));
    expect(s.snap.running, isTrue);
    s.liveToolName = 'bash';
    s.liveToolArgs = 'echo hi';
    s.debugOnEvent(SseEvent(
      id: 2,
      event: 'state',
      data: '{"boundSessionId":null,"running":false,"live":"","sessions":[],"history":[],"queued":[]}',
    ));
    expect(s.snap.running, isFalse);
    expect(s.liveToolName, '');
    expect(s.liveToolArgs, '');
    s.dispose();
  });
}
