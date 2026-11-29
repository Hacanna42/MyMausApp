import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/workspace.dart';

void main() {
  Workspace dropped() => Workspace()
    ..current = Connection(Uri.parse('https://test.example'), 'QA', 'test')
    ..error = '테일스케일로 컴퓨터에 닿지 못했어요.';

  testWidgets('a dropped link warns only after the grace period', (
    tester,
  ) async {
    final store = dropped()..changed();
    addTearDown(store.dispose);

    await tester.pump(Workspace.linkGrace - const Duration(milliseconds: 1));
    expect(store.connectionWarning, isNull);
    await tester.pump(const Duration(milliseconds: 1));
    expect(store.connectionWarning, '테일스케일로 컴퓨터에 닿지 못했어요.');

    store.connected = true;
    store.changed();
    expect(store.connectionWarning, isNull);

    // A new drop waits out a fresh grace period.
    store.connected = false;
    store.changed();
    expect(store.connectionWarning, isNull);
    await tester.pump(Workspace.linkGrace);
    expect(store.connectionWarning, isNotNull);
  });

  testWidgets('coming back to the app restarts the grace period', (
    tester,
  ) async {
    final store = dropped()..changed();
    addTearDown(store.dispose);

    // The link stayed down the whole time the app was in the background.
    await tester.pump(Workspace.linkGrace);
    expect(store.connectionWarning, isNotNull);

    store.resumed();
    expect(store.connectionWarning, isNull);
    await tester.pump(Workspace.linkGrace);
    expect(store.connectionWarning, isNotNull);
  });

  testWidgets('a failed pairing warns right away', (tester) async {
    final store = dropped()
      ..pairingLinkFailure = PairingLinkFailure.revoked
      ..changed();
    addTearDown(store.dispose);
    expect(store.connectionWarning, '테일스케일로 컴퓨터에 닿지 못했어요.');
    await tester.pump(Workspace.linkGrace);
  });
}
