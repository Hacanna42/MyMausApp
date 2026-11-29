import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:webcrypto/webcrypto.dart';

import '../app_language.dart';

// MausBot wire v1 uses Noise NKpsk0 with P-256, AES-GCM and SHA-256.
// Curve-point validation and all cryptographic operations use WebCrypto.
const _protocol = 'Noise_NKpsk0_P256_AESGCM_SHA256';
final _random = Random.secure();

String wireBase64(List<int> bytes) => base64Url.encode(bytes).split('=').first;

Uint8List wireBytes(String input) {
  if (input.isEmpty || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(input)) {
    throw FormatException(
      tr('잘못된 암호화 연결 정보예요.', 'The encrypted connection details are invalid.'),
    );
  }
  final bytes = base64Url.decode(base64Url.normalize(input));
  if (wireBase64(bytes) != input) {
    throw FormatException(
      tr('잘못된 암호화 연결 정보예요.', 'The encrypted connection details are invalid.'),
    );
  }
  return bytes;
}

bool sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  var difference = 0;
  for (var index = 0; index < left.length; index++) {
    difference |= left[index] ^ right[index];
  }
  return difference == 0;
}

Future<Uint8List> _hmac(List<int> key, List<int> data) async =>
    (await HmacSecretKey.importRawKey(key, Hash.sha256)).signBytes(data);

Future<Uint8List> relayAdmission(String credential, List<int> hostId) async =>
    _hmac(await Hash.sha256.digestBytes(utf8.encode(credential)), [
      ...utf8.encode('omb-relay admission v1'),
      ...hostId,
    ]);

class RecordCipher {
  RecordCipher(this._key);

  final AesGcmSecretKey _key;
  int _counter = 0;

  Uint8List _nonce() {
    if (_counter >= 0x100000000) {
      throw FormatException(
        tr(
          '암호화 연결을 다시 열어야 해요.',
          'The encrypted connection needs to be reopened.',
        ),
      );
    }
    return (ByteData(12)..setUint64(4, _counter++)).buffer.asUint8List();
  }

  Future<Uint8List> seal(List<int> clear, [List<int>? aad]) =>
      _key.encryptBytes(clear, _nonce(), additionalData: aad);

  Future<Uint8List> open(List<int> sealed, [List<int>? aad]) =>
      _key.decryptBytes(sealed, _nonce(), additionalData: aad);
}

class NoiseInitiator {
  NoiseInitiator._(this._ephemeral, this._connection, this._hash, this._chain);

  final EcdhPrivateKey _ephemeral;
  final String _connection;
  Uint8List _hash;
  Uint8List _chain;
  late final Uint8List hello;

  static Future<NoiseInitiator> start(
    Uint8List pinnedKey,
    String credential, {
    required bool relayed,
  }) async {
    final peer = await EcdhPublicKey.importRawKey(
      pinnedKey,
      EllipticCurve.p256,
    );
    final ephemeral = await EcdhPrivateKey.generateKey(EllipticCurve.p256);
    final connection = wireBase64(
      List.generate(16, (_) => _random.nextInt(256)),
    );
    final name = Uint8List(32)..setAll(0, ascii.encode(_protocol));
    final noise = NoiseInitiator._(
      ephemeral.privateKey,
      connection,
      name,
      name,
    );
    await noise._mixHash([...ascii.encode('omb-e2e/1'), 0, relayed ? 1 : 2]);
    await noise._mixHash(pinnedKey);
    final keyHash = await Hash.sha256.digestBytes(pinnedKey);
    final psk = await _hmac(
      await Hash.sha256.digestBytes(utf8.encode(credential)),
      [...ascii.encode('omb-e2e psk v1'), ...keyHash.sublist(0, 16)],
    );
    final pre = await noise._derive(psk, 3);
    noise._chain = pre[0];
    await noise._mixHash(pre[1]);

    final public = await ephemeral.publicKey.exportRawKey();
    await noise._mixHash(public);
    await noise._mixKey(public);
    final cipher = await noise._mixKey(
      await ephemeral.privateKey.deriveBits(256, peer),
    );
    final sealed = await cipher.seal(
      utf8.encode(
        jsonEncode({'v': 1, 'conn': connection, 'app': 'MyMaus/Android'}),
      ),
      noise._hash,
    );
    await noise._mixHash(sealed);
    noise.hello = Uint8List.fromList([...public, ...sealed]);
    return noise;
  }

  Future<({RecordCipher send, RecordCipher receive})> finish(
    List<int> reply,
  ) async {
    if (reply.length < 81 || reply.length > 593 || reply[0] != 4) {
      throw FormatException(
        tr(
          '컴퓨터의 암호화 응답이 올바르지 않아요.',
          "Your computer's encrypted reply isn't valid.",
        ),
      );
    }
    final public = reply.sublist(0, 65);
    final peer = await EcdhPublicKey.importRawKey(public, EllipticCurve.p256);
    await _mixHash(public);
    await _mixKey(public);
    final cipher = await _mixKey(await _ephemeral.deriveBits(256, peer));
    final sealed = reply.sublist(65);
    final data = jsonDecode(utf8.decode(await cipher.open(sealed, _hash)));
    if (data is! Map || data['v'] != 1 || data['conn'] != _connection) {
      throw FormatException(
        tr(
          '컴퓨터의 암호화 응답이 일치하지 않아요.',
          "Your computer's encrypted reply doesn't match.",
        ),
      );
    }
    final keys = await _derive(const [], 2);
    return (send: await _cipher(keys[0]), receive: await _cipher(keys[1]));
  }

  Future<void> _mixHash(List<int> input) async =>
      _hash = await Hash.sha256.digestBytes([..._hash, ...input]);

  Future<List<Uint8List>> _derive(List<int> input, int count) async {
    final secret = await HmacSecretKey.importRawKey(
      await _hmac(_chain, input),
      Hash.sha256,
    );
    final keys = <Uint8List>[];
    for (var index = 1; index <= count; index++) {
      keys.add(
        await secret.signBytes([if (keys.isNotEmpty) ...keys.last, index]),
      );
    }
    return keys;
  }

  Future<RecordCipher> _mixKey(List<int> input) async {
    final keys = await _derive(input, 2);
    _chain = keys[0];
    return _cipher(keys[1]);
  }

  static Future<RecordCipher> _cipher(Uint8List key) async =>
      RecordCipher(await AesGcmSecretKey.importRawKey(key));
}
