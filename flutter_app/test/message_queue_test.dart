import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_remote/core/api.dart';
import 'package:dsh_remote/core/app_state.dart';
import 'package:dsh_remote/main.dart';
import 'package:dsh_remote/ui/chat_page.dart';

void main() {
  testWidgets('运行中发送进入排队，可单条移除或清空，且不会显示成已发送', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = AppState();
    addTearDown(state.dispose);
    state.booted = true;
    state.snap = Snapshot.from({
      'boundSessionId': 'session-q',
      'running': true,
      'history': [
        {'role': 'user', 'text': '先做第一件事'},
        {'role': 'assistant', 'text': '正在做'},
      ],
      'sessions': [],
    });
    state.enqueueMessage('等会儿做第二件事');
    state.enqueueMessage('最后做第三件事');
    expect(state.messageQueue.length, 2);
    expect(state.isBusy, isTrue);

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: AnimatedBuilder(
          animation: state,
          builder: (context, _) => MaterialApp(
            theme: buildTheme(Brightness.light),
            home: const ChatHomePage(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('message-queue')), findsOneWidget);
    expect(find.textContaining('排队中 · 2'), findsOneWidget);
    expect(find.text('等会儿做第二件事'), findsOneWidget);
    expect(find.text('最后做第三件事'), findsOneWidget);
    // 还在运行：发送按钮用于排队，输入条保留唯一停止按钮（顶栏不再重复）。
    expect(find.byTooltip('排队发送'), findsOneWidget);
    expect(find.byTooltip('加入排队'), findsOneWidget);
    expect(find.byTooltip('停止'), findsOneWidget);
    expect(find.byKey(const ValueKey('message-queue-entry')), findsOneWidget);

    final firstId = state.messageQueue.first.id;
    await tester.tap(find.byKey(ValueKey('queued-remove-$firstId')));
    await tester.pump();
    expect(state.messageQueue.length, 1);
    expect(find.text('等会儿做第二件事'), findsNothing);
    expect(find.textContaining('排队中 · 1'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('message-queue-clear')));
    await tester.pump();
    expect(state.messageQueue, isEmpty);
    expect(find.byKey(const ValueKey('message-queue')), findsNothing);
  });

  testWidgets('独立排队入口：输入条「加入排队」直接入队，顶栏可打开排队管理面板', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = AppState();
    addTearDown(state.dispose);
    state.booted = true;
    state.snap = Snapshot.from({
      'boundSessionId': 'session-q2',
      'running': true,
      'history': [
        {'role': 'user', 'text': '先跑着'},
        {'role': 'assistant', 'text': '运行中'},
      ],
      'sessions': [],
    });
    state.enqueueMessage('第一条排队');

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: AnimatedBuilder(
          animation: state,
          builder: (context, _) => MaterialApp(
            theme: buildTheme(Brightness.light),
            home: const ChatHomePage(),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.enterText(find.byType(TextField).first, '用独立入口排队');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('message-queue-add')));
    await tester.pump(const Duration(milliseconds: 350));
    expect(state.messageQueue.length, 2);
    expect(state.messageQueue.last.text, '用独立入口排队');

    await tester.tap(find.byKey(const ValueKey('message-queue-entry')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('message-queue-sheet')), findsOneWidget);
    expect(find.text('消息排队 2'), findsOneWidget);
    expect(find.text('用独立入口排队'), findsAtLeastNWidgets(1));

    final secondId = state.messageQueue.last.id;
    final removeBtn = find.byKey(ValueKey('queue-sheet-remove-$secondId'));
    await tester.ensureVisible(removeBtn);
    await tester.tap(removeBtn);
    await tester.pump(const Duration(milliseconds: 250));
    expect(state.messageQueue.length, 1);
    expect(find.text('消息排队 1'), findsOneWidget);
  });
}
