import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';
import 'package:dsh_remote/ui/markdown.dart';

void main() {
  testWidgets('markdown：粗体里嵌行内代码不再露反引号', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MarkdownView(
              '默认会带上 **`xing4.1-preview` 报 400** 完\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```dart\nvoid main() {}\n```',
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final texts = <String>[];
    for (final w in tester.widgetList<Text>(find.byType(Text))) {
      texts.add(w.textSpan?.toPlainText() ?? w.data ?? '');
    }
    final all = texts.join('\n');
    expect(all.contains('`'), isFalse, reason: all);
    expect(all.contains('xing4.1-preview 报 400'), isTrue, reason: all);
  });

  testWidgets('聊天页：窄屏不溢出，待办卡片能认出审批与提问的真实字段', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = AppState();
    state.models = const ModelsInfo(
      available: true,
      current: ModelRef(
        provider: 'tele',
        model: 'xing4.1-preview-with-a-very-long-model-name',
      ),
    );
    state.permOptions = const [
      {'value': 'workspace-write', 'name': '工作区内修改'},
    ];
    state.permCurrent = 'workspace-write';
    state.permAvailable = true;
    state.snap = Snapshot.from({
      'boundSessionId': 'session-x',
      'history': [
        {'role': 'user', 'text': '你好'},
        {'role': 'assistant', 'text': '## 标题\n\n**`x` 报错** 完'},
      ],
      'sessions': [],
    });
    state.pending = [
      {
        'id': 'q1',
        'kind': 'question',
        'questionId': 'qid1',
        'options': ['方案A', '方案B'],
      },
      {'id': 'a1', 'kind': 'approval', 'toolName': 'bash', 'reason': '要执行一条命令'},
    ];
    state.pendingDetail['a1'] = {
      'id': 'a1',
      'toolName': 'bash',
      'reason': '要执行一条命令',
      'command': 'rm -rf /tmp/x',
    };
    state.pendingDetail['q1'] = {
      'id': 'q1',
      'questions': [
        {
          'id': 'qid1',
          'question': '选哪个方案？',
          'options': [
            {'label': '方案A', 'description': '快'},
            {'label': '方案B', 'description': '稳'},
          ],
          'multiSelect': false,
        },
      ],
    };

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: const ChatHomePage(),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('「bash」请求权限'), findsOneWidget);
    expect(find.text('rm -rf /tmp/x'), findsOneWidget);
    expect(find.text('选哪个方案？'), findsOneWidget);
    expect(find.text('方案A'), findsOneWidget);
    expect(find.text('允许一次'), findsOneWidget);

    // 点一个选项，「发回电脑」按钮应变为可点
    await tester.tap(find.text('方案A'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final send = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '发回电脑'),
    );
    expect(send.onPressed, isNotNull);
  });
}
