import 'dart:convert';
import 'dart:typed_data';

import 'package:webcrypto/webcrypto.dart';

import '../app_language.dart';
import 'noise.dart';

/// The computer's credential recipient key from a camera QR: a 65-byte
/// uncompressed P-256 point, base64url without padding.
String? readSecretKey(String? value) {
  if (value == null || !RegExp(r'^[A-Za-z0-9_-]{87}$').hasMatch(value)) {
    return null;
  }
  try {
    final bytes = wireBytes(value);
    return bytes.length == 65 && bytes[0] == 4 ? value : null;
  } on FormatException {
    return null;
  }
}

/// One credential submission, sealed for the paired computer.
typedef SecretEnvelope = ({
  String keyId,
  String encapsulatedKey,
  String ciphertext,
});

const _info = 'OpenMausBot phone credential v1';
const maxSecretBytes = 4096;

Future<String> secretKeyId(String recipient) async => wireBase64(
  (await Hash.sha256.digestBytes(wireBytes(recipient))).sublist(0, 16),
);

/// The newline-separated context the computer authenticates, so a ciphertext
/// cannot be moved to another device, bot, task, card or credential.
Uint8List secretContext({
  required String keyId,
  required String deviceId,
  required String botId,
  required String threadId,
  required String messageId,
  required String target,
  required String requestKey,
}) => utf8.encode(
  [
    'openmausbot-phone-credential-v1',
    keyId,
    deviceId,
    botId,
    threadId,
    messageId,
    target,
    requestKey,
  ].join('\n'),
);

/// RFC 9180 base-mode HPKE seal with DHKEM(P-256, HKDF-SHA256),
/// HKDF-SHA256 and AES-256-GCM.
Future<SecretEnvelope> sealSecret({
  required String recipient,
  required String value,
  required String deviceId,
  required String botId,
  required String threadId,
  required String messageId,
  required String target,
  required String requestKey,
  KeyPair<EcdhPrivateKey, EcdhPublicKey>? ephemeral,
}) async {
  final plain = utf8.encode(value);
  if (plain.isEmpty || plain.length > maxSecretBytes) {
    throw FormatException(
      tr('값은 4KB까지 입력할 수 있어요.', 'You can enter up to 4 KB.'),
    );
  }
  final keyId = await secretKeyId(recipient);
  final aad = secretContext(
    keyId: keyId,
    deviceId: deviceId,
    botId: botId,
    threadId: threadId,
    messageId: messageId,
    target: target,
    requestKey: requestKey,
  );
  final sealed = await hpkeSeal(
    wireBytes(recipient),
    utf8.encode(_info),
    aad,
    plain,
    ephemeral: ephemeral,
  );
  return (
    keyId: keyId,
    encapsulatedKey: wireBase64(sealed.enc),
    ciphertext: wireBase64(sealed.ciphertext),
  );
}

final _kemSuite = [...ascii.encode('KEM'), 0x00, 0x10];
final _hpkeSuite = [
  ...ascii.encode('HPKE'),
  0x00,
  0x10,
  0x00,
  0x01,
  0x00,
  0x02,
];
final _version = ascii.encode('HPKE-v1');

Future<Uint8List> _hmac(List<int> key, List<int> data) async =>
    (await HmacSecretKey.importRawKey(
      key.isEmpty ? Uint8List(32) : key,
      Hash.sha256,
    )).signBytes(data);

Future<Uint8List> _extract(
  List<int> suite,
  List<int> salt,
  String label,
  List<int> ikm,
) => _hmac(salt, [..._version, ...suite, ...ascii.encode(label), ...ikm]);

Future<Uint8List> _expand(
  List<int> suite,
  List<int> prk,
  String label,
  List<int> info,
  int length,
) async {
  final labeled = [
    length >> 8,
    length & 0xff,
    ..._version,
    ...suite,
    ...ascii.encode(label),
    ...info,
  ];
  final out = <int>[];
  var block = <int>[];
  for (var i = 1; out.length < length; i++) {
    block = await _hmac(prk, [...block, ...labeled, i]);
    out.addAll(block);
  }
  return Uint8List.fromList(out.sublist(0, length));
}

Future<({Uint8List enc, Uint8List ciphertext})> hpkeSeal(
  Uint8List recipient,
  List<int> info,
  List<int> aad,
  List<int> plain, {
  KeyPair<EcdhPrivateKey, EcdhPublicKey>? ephemeral,
}) async {
  final peer = await EcdhPublicKey.importRawKey(recipient, EllipticCurve.p256);
  final pair =
      ephemeral ?? await EcdhPrivateKey.generateKey(EllipticCurve.p256);
  final enc = await pair.publicKey.exportRawKey();
  final dh = await pair.privateKey.deriveBits(256, peer);
  final prk = await _extract(_kemSuite, const [], 'eae_prk', dh);
  final shared = await _expand(_kemSuite, prk, 'shared_secret', [
    ...enc,
    ...recipient,
  ], 32);
  final pskHash = await _extract(_hpkeSuite, const [], 'psk_id_hash', const []);
  final infoHash = await _extract(_hpkeSuite, const [], 'info_hash', info);
  final context = [0, ...pskHash, ...infoHash];
  final secret = await _extract(_hpkeSuite, shared, 'secret', const []);
  final key = await _expand(_hpkeSuite, secret, 'key', context, 32);
  final nonce = await _expand(_hpkeSuite, secret, 'base_nonce', context, 12);
  final cipher = await AesGcmSecretKey.importRawKey(key);
  final ciphertext = await cipher.encryptBytes(
    plain,
    nonce,
    additionalData: aad,
  );
  return (enc: enc, ciphertext: ciphertext);
}
