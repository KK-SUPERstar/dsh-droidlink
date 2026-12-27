import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/pair_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const grant = 'Dfxi-MobuPZ0yQQeVVwyIrfj4BrkbHQ5Vu9ijyaT5aM';
  const qrUrl = 'https://dsh.iace.pw/mini/pair?grant=$grant#e2ee=v1.abc.def';

  test('完整二维码链接（带 #e2ee 片段）可以正常提取 grant 与电脑地址', () {
    expect(extractGrant(qrUrl), grant);
    expect(looksLikeE2eeFragment(qrUrl), isFalse);
    expect(extractBaseUrl(qrUrl), 'https://dsh.iace.pw');
  });

  test('只有 e2ee 密钥段时仍拒绝当作配对码', () {
    expect(extractGrant('#e2ee=v1.abc.def'), isNull);
    expect(extractGrant('e2ee=v1.abc.def'), isNull);
    expect(extractGrant('v1.abc.def'), isNull);
    expect(looksLikeE2eeFragment('v1.abc.def'), isTrue);
  });

  testWidgets('配对页提供扫码配对入口', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState();
    addTearDown(state.dispose);
    await tester.pumpWidget(
      AppScope(
        state: state,
        child: const MaterialApp(home: PairPage()),
      ),
    );
    await tester.pump();
    expect(find.text('扫码配对'), findsOneWidget);
    expect(find.byIcon(Icons.qr_code_scanner), findsOneWidget);
  });
}
