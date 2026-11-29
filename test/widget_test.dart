import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/my_maus.dart';

void main() {
  testWidgets('shows a confirmation before redeeming a pairing code', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    const channel = EventChannel('com.llfbandit.app_links/events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          MethodChannel(channel.name),
          (_) async => null,
        );
    await tester.pumpWidget(const MyMaus());
    await tester.pumpAndSettle();
    await tester.tap(find.text('컴퓨터 연결'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(EditableText).first,
      '192.168.10.5:8810',
    );
    await tester.enterText(find.byType(EditableText).last, '123456');
    await tester.tap(find.text('확인'));
    await tester.pumpAndSettle();
    expect(find.text('이 컴퓨터 연결'), findsOneWidget);
    expect(find.text('http://192.168.10.5:8810'), findsOneWidget);
    expect(find.text('123456'), findsNothing);
  });
}
