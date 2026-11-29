import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/connection/noise.dart';
import 'package:mymausbot/connection/phone_secret.dart';
import 'package:webcrypto/webcrypto.dart';

void main() {
  test('recipient key must be an uncompressed P-256 point', () async {
    final pair = await EcdhPrivateKey.generateKey(EllipticCurve.p256);
    final raw = wireBase64(await pair.publicKey.exportRawKey());
    expect(readSecretKey(raw), raw);
    expect(readSecretKey(raw.substring(1)), isNull);
    expect(readSecretKey(null), isNull);
    expect((await secretKeyId(raw)).length, 22);
  });

  test('seals for the upstream HPKE open', () async {
    final keyFile = Platform.environment['MYMAUS_HPKE_KEY'];
    final out = Platform.environment['MYMAUS_HPKE_OUT'];
    final recipient = keyFile == null
        ? wireBase64(
            await (await EcdhPrivateKey.generateKey(
              EllipticCurve.p256,
            )).publicKey.exportRawKey(),
          )
        : field(jsonDecode(File(keyFile).readAsStringSync()));
    final sealed = await sealSecret(
      recipient: recipient,
      value: 'sk-test-비밀',
      deviceId: 'dev_1',
      botId: 'bot_1',
      threadId: 'main',
      messageId: 'msg_1',
      target: 'openaiApiKey',
      requestKey: 'req_1',
    );
    expect(wireBytes(sealed.encapsulatedKey).length, 65);
    if (out != null) {
      final aad = utf8.decode(
        secretContext(
          keyId: sealed.keyId,
          deviceId: 'dev_1',
          botId: 'bot_1',
          threadId: 'main',
          messageId: 'msg_1',
          target: 'openaiApiKey',
          requestKey: 'req_1',
        ),
      );
      File(out).writeAsStringSync(
        jsonEncode({
          'enc': sealed.encapsulatedKey,
          'ct': sealed.ciphertext,
          'aad': aad,
        }),
      );
    }
  });
}

String field(Object? json) => (json as Map)['raw'] as String;
