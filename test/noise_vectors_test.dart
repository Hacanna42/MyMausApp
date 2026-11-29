import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/connection/noise.dart';
import 'package:mymausbot/protocol.dart';
import 'package:webcrypto/webcrypto.dart';

Uint8List _hex(String input) => Uint8List.fromList([
  for (var i = 0; i < input.length; i += 2)
    int.parse(input.substring(i, i + 2), radix: 16),
]);

Future<RecordCipher> _cipher(String key) async =>
    RecordCipher(await AesGcmSecretKey.importRawKey(_hex(key)));

void main() {
  final vectors = object(
    jsonDecode(
      File('test/fixtures/openmausbot_e2e_v1.json').readAsStringSync(),
    ),
  )!;
  final records = objects(vectors['records']);

  for (final credential in objects(vectors['credentials'])) {
    test('upstream v1 relay admission for ${credential['name']}', () async {
      final admission = await relayAdmission(
        credential['token'],
        wireBytes(vectors['hostIdB64u']),
      );
      expect(wireBase64(admission), credential['admB64u']);
    });
  }

  for (final (direction, key) in [('pc', 'kPc'), ('cp', 'kCp')]) {
    test(
      'upstream v1 $direction records match bytes and nonce order',
      () async {
        final sender = await _cipher(vectors[key]);
        final receiver = await _cipher(vectors[key]);
        final directionRecords = records.where(
          (row) => row['direction'] == direction,
        );
        expect(directionRecords, hasLength(4));
        for (final row in directionRecords) {
          final frame = _hex(row['frame']);
          final record = _hex(row['record']);
          expect(
            await sender.seal(frame),
            record,
            reason: 'record ${row['n']}',
          );
          expect(
            await receiver.open(record),
            frame,
            reason: 'record ${row['n']}',
          );
        }
      },
    );
  }

  test(
    'a tampered record and a record at the wrong nonce fail to authenticate',
    () async {
      final first = _hex(records[0]['record']);
      final second = _hex(records[1]['record']);
      final tampered = Uint8List.fromList(first)..[first.length - 1] ^= 1;
      final original = await _cipher(vectors['kPc']);
      await expectLater(
        original.open(tampered),
        throwsA(isA<OperationError>()),
      );
      final outOfOrder = await _cipher(vectors['kPc']);
      await expectLater(
        outOfOrder.open(second),
        throwsA(isA<OperationError>()),
      );
    },
  );
}
