import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat/app_card.dart';

void main() {
  test(
    'app metadata shows domains without links, signed paths or user info',
    () {
      expect(
        appNetworkOrigins({
          'network': {
            'resources': [
              'https://docs.example/api/page-files/fixture-secret/?file=one',
              'https://name:fixture-secret@untrusted.example',
              'https://docs.example',
            ],
            'connect': [
              'wss://socket.example:8443/stream',
              'file:///local.txt',
            ],
          },
        }),
        ['https://docs.example', 'wss://socket.example:8443'],
      );
    },
  );

  test('the host page gets a nonce guard ahead of its script', () {
    final template = File('assets/app-frame/app-host.html').readAsStringSync();
    final html = appHostHtml(template, 'n0nce');
    final guard = html.indexOf('window.appHost={postMessage:');
    final host = html.indexOf('<script id="mausbot-app-host">');
    expect(guard, greaterThan(0));
    expect(guard, lessThan(host));
    expect(html, contains('k="n0nce"'));
  });

  test('only messages stamped with the nonce reach the app card', () {
    String wrap(String nonce, Object inner) =>
        jsonEncode({'k': nonce, 'm': jsonEncode(inner)});
    expect(readHostMessage(wrap('n0nce', {'v': 1, 'type': 'ready'}), 'n0nce'), {
      'v': 1,
      'type': 'ready',
    });
    expect(
      readHostMessage(wrap('other', {'v': 1, 'type': 'ready'}), 'n0nce'),
      isNull,
    );
    expect(
      readHostMessage(jsonEncode({'v': 1, 'type': 'call'}), 'n0nce'),
      isNull,
    );
    expect(readHostMessage(wrap('n0nce', {'v': 2}), 'n0nce'), isNull);
    expect(readHostMessage('not json', 'n0nce'), isNull);
  });
}
