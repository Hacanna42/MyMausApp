import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/remote/computer_view.dart';
import 'package:mymausbot/remote/local_vm_control.dart';

class _PreviewApi extends MausApi {
  _PreviewApi(this.surface) : super(Uri.parse('https://qa.example'));

  final DesktopSurface surface;
  int captures = 0;

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    expect(method, 'POST');
    expect(path, '/api/bots/qa/${surface.route}/screenshot');
    expect(query, {'threadId': 'qa-thread'});
    expect(body, isEmpty);
    if (captures++ == 0) throw const ApiError(403, 'private server details');
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
        '/x8AAwMCAO+a16sAAAAASUVORK5CYII=';
    return surface == DesktopSurface.localVm
        ? {'image': 'data:image/png;base64,$png'}
        : {'png': png, 'format': 'png'};
  }
}

void main() {
  for (final surface in DesktopSurface.values) {
    testWidgets(
      '${surface.name} preview scopes capture to the open thread and retries',
      (tester) async {
        final api = _PreviewApi(surface);
        addTearDown(api.close);
        await tester.pumpWidget(
          MaterialApp(
            home: LocalVmViewPage(
              api: api,
              botId: 'qa',
              threadId: 'qa-thread',
              surface: surface,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('컴퓨터에서 이 휴대폰의 컴퓨터 접근을 허용해 주세요.'), findsOneWidget);
        expect(find.textContaining('private server details'), findsNothing);
        await tester.tap(find.byTooltip('화면 새로고침'));
        await tester.pumpAndSettle();
        expect(find.byType(Image), findsOneWidget);
        expect(api.captures, 2);
      },
    );
  }
}
