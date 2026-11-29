import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat/quick_replies.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('new quick reply keeps both fields and its chosen icon', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => editQuickReplies(context, const []),
              child: const Text('답장 편집'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('답장 편집'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('추가'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '버튼 이름'), '다시 확인');
    await tester.enterText(
      find.widgetWithText(TextField, '보낼 메시지'),
      '다시 확인해 주세요.',
    );
    final dialog = find.byType(AlertDialog);
    await tester.tap(
      find.descendant(of: dialog, matching: find.byIcon(Icons.history)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: dialog, matching: find.text('저장')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('다시 확인'), findsOneWidget);
    await tester.tap(find.text('저장'));
    await tester.pumpAndSettle();
    final saved = (await loadQuickReplies()).single;
    expect(
      (saved.title, saved.prompt, saved.icon),
      ('다시 확인', '다시 확인해 주세요.', 'history'),
    );
  });

  testWidgets('restoring quick replies keeps the saved list until saving', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const custom = QuickReply('custom', '테스트 한 줄', '테스트 본문', 'send');
    await saveQuickReplies(const [custom]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                final replies = await loadQuickReplies();
                if (context.mounted) await editQuickReplies(context, replies);
              },
              child: const Text('답장 편집'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('답장 편집'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('기본값으로 되돌리기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('취소'));
    await tester.pumpAndSettle();
    expect(find.text(custom.title), findsOneWidget);

    await tester.tap(find.byTooltip('기본값으로 되돌리기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('기본값으로 복원'));
    await tester.pumpAndSettle();
    expect(find.text(defaultQuickReplies.first.title), findsOneWidget);
    expect((await loadQuickReplies()).map((reply) => reply.id), [custom.id]);
    await tester.tap(find.text('저장'));
    await tester.pumpAndSettle();
    expect(
      (await loadQuickReplies()).map((reply) => reply.id),
      defaultQuickReplies.map((reply) => reply.id),
    );
  });

  testWidgets('quick reply menu saves an order without requiring a drag', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => editQuickReplies(context, defaultQuickReplies),
              child: const Text('답장 편집'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('답장 편집'));
    await tester.pumpAndSettle();
    final [first, second, ...rest] = defaultQuickReplies;
    await tester.tap(find.byTooltip('${second.title} 옵션'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('위로 이동'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text(second.title)).dy,
      lessThan(tester.getTopLeft(find.text(first.title)).dy),
    );
    expect((await loadQuickReplies()).first.id, first.id);
    await tester.tap(find.text('저장'));
    await tester.pumpAndSettle();
    expect((await loadQuickReplies()).map((r) => r.id), [
      second.id,
      first.id,
      ...rest.map((r) => r.id),
    ]);
  });
}
