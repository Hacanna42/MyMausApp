import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/desede_engine.dart';

import 'zrle.dart';

typedef DesktopFrame = ({int width, int height, Uint8List pixels});

const _protocolError = FormatException('Invalid remote desktop messages');
const _maxPixels = 8 * 1024 * 1024;
final _version = RegExp(r'^RFB 003\.([0-9]{3})\n$');

/// RFB over a single authenticated, binary WebSocket. The framebuffer uses
/// little-endian RGBX on the wire and RGBA when handed to the renderer.
class RfbClient {
  RfbClient(this._socket) : _messages = StreamIterator(_socket);

  final WebSocket _socket;
  final StreamIterator<Object?> _messages;
  Uint8List _chunk = Uint8List(0);
  int _offset = 0;
  int _width = 0;
  int _height = 0;
  Uint8List _pixels = Uint8List(0);
  ZrleDecoder? _zrle;
  bool _closed = false;

  Stream<DesktopFrame> frames(String? password) async* {
    await _initialize(password).timeout(const Duration(seconds: 15));
    _request(incremental: false);
    while (!_closed) {
      final type = (await _read(1))[0];
      switch (type) {
        case 0:
          final changedSize = await _update();
          yield (
            width: _width,
            height: _height,
            pixels: Uint8List.fromList(_pixels),
          );
          if (!_closed) _request(incremental: !changedSize);
        case 2:
          // The desktop bell has no data.
          break;
        case 3:
          // The remote clipboard stays on the remote computer.
          final header = ByteData.sublistView(await _read(7));
          final length = header.getUint32(3);
          if (length > 256 * 1024) throw _protocolError;
          await _read(length);
        default:
          throw _protocolError;
      }
    }
  }

  Future<void> _initialize(String? password) async {
    final banner = ascii.decode(await _read(12));
    final minor = int.tryParse(_version.firstMatch(banner)?[1] ?? '') ?? 0;
    if (minor < 3) throw _protocolError;
    final version = minor >= 8 ? 8 : (minor >= 7 ? 7 : 3);
    _socket.add(ascii.encode('RFB 003.00$version\n'));

    final int security;
    if (version == 3) {
      security = ByteData.sublistView(await _read(4)).getUint32(0);
    } else {
      final count = (await _read(1))[0];
      final choices = await _read(count);
      security = password?.isNotEmpty == true && choices.contains(2)
          ? 2
          : (password?.isNotEmpty != true && choices.contains(1) ? 1 : 0);
      if (security == 0) throw _protocolError;
      _socket.add(Uint8List.fromList([security]));
    }
    switch (security) {
      case 1 when password?.isNotEmpty != true:
        if (version == 8) await _checkSecurity();
      case 2 when password?.isNotEmpty == true:
        _socket.add(vncChallengeResponse(password!, await _read(16)));
        await _checkSecurity();
      default:
        throw _protocolError;
    }

    _socket.add(Uint8List.fromList([1]));
    final info = ByteData.sublistView(await _read(24));
    _resize(info.getUint16(0), info.getUint16(2));
    final nameLength = info.getUint32(20);
    if (nameLength > 4096) throw _protocolError;
    await _read(nameLength);

    _socket.add(
      Uint8List.fromList([
        0, 0, 0, 0, // SetPixelFormat
        32, 24, 0, 1, // Bits per pixel, depth, little endian, true colour.
        0, 255, 0, 255, 0, 255, 0, 8, 16, 0, 0, 0,
      ]),
    );
    const encodings = [
      1,
      16,
      0,
      -223,
      -224,
    ]; // CopyRect, ZRLE, Raw, DesktopSize, LastRect.
    final selection = ByteData(4 + encodings.length * 4)
      ..setUint8(0, 2)
      ..setUint16(2, encodings.length);
    for (final (index, encoding) in encodings.indexed) {
      selection.setInt32(4 + index * 4, encoding);
    }
    _socket.add(selection.buffer.asUint8List());
  }

  Future<void> _checkSecurity() async {
    if (ByteData.sublistView(await _read(4)).getUint32(0) != 0) {
      throw const FormatException('Remote desktop authentication failed');
    }
  }

  void _resize(int width, int height) {
    if (width < 1 ||
        height < 1 ||
        width > 8192 ||
        height > 8192 ||
        width * height > _maxPixels) {
      throw _protocolError;
    }
    _width = width;
    _height = height;
    _pixels = Uint8List(width * height * 4);
  }

  Future<bool> _update() async {
    final header = ByteData.sublistView(await _read(3));
    var changedSize = false;
    for (var index = 0; index < header.getUint16(1); index++) {
      final rect = ByteData.sublistView(await _read(12));
      final x = rect.getUint16(0);
      final y = rect.getUint16(2);
      final w = rect.getUint16(4);
      final h = rect.getUint16(6);
      final encoding = rect.getInt32(8);
      if (encoding == -224) break;
      if (encoding == -223) {
        _resize(w, h);
        changedSize = true;
        continue;
      }
      if (x + w > _width || y + h > _height) throw _protocolError;
      switch (encoding) {
        case 0:
          await _paint(x, y, w, h);
        case 1:
          final source = ByteData.sublistView(await _read(4));
          _copy(x, y, w, h, source.getUint16(0), source.getUint16(2));
        case 16:
          final length = ByteData.sublistView(await _read(4)).getUint32(0);
          if (w == 0 ||
              h == 0 ||
              length == 0 ||
              length > ZrleDecoder.maxDecodedBytes(w, h) + 65536) {
            throw _protocolError;
          }
          final compressed = await _read(length);
          (_zrle ??= ZrleDecoder()).paint(
            compressed,
            _pixels,
            _width,
            x: x,
            y: y,
            width: w,
            height: h,
          );
        default:
          throw _protocolError;
      }
    }
    return changedSize;
  }

  Future<void> _paint(int x, int y, int w, int h) async {
    final stride = w * 4;
    final raw = await _read(stride * h);
    for (var row = 0; row < h; row++) {
      final target = ((y + row) * _width + x) * 4;
      _pixels.setRange(target, target + stride, raw, row * stride);
      for (var alpha = target + 3; alpha < target + stride; alpha += 4) {
        _pixels[alpha] = 255;
      }
    }
  }

  void _copy(int x, int y, int w, int h, int fromX, int fromY) {
    if (fromX + w > _width || fromY + h > _height) throw _protocolError;
    for (var index = 0; index < h; index++) {
      final row = fromY < y ? h - index - 1 : index;
      final target = ((y + row) * _width + x) * 4;
      final source = ((fromY + row) * _width + fromX) * 4;
      _pixels.setRange(target, target + w * 4, _pixels, source);
    }
  }

  void _request({required bool incremental}) {
    final message = ByteData(10)
      ..setUint8(0, 3)
      ..setUint8(1, incremental ? 1 : 0)
      ..setUint16(6, _width)
      ..setUint16(8, _height);
    _socket.add(message.buffer.asUint8List());
  }

  void pointer(int x, int y, int buttons) {
    if (_closed || _width == 0 || _height == 0) return;
    final message = ByteData(6)
      ..setUint8(0, 5)
      ..setUint8(1, buttons)
      ..setUint16(2, x.clamp(0, _width - 1))
      ..setUint16(4, y.clamp(0, _height - 1));
    _socket.add(message.buffer.asUint8List());
  }

  void key(int keysym, {required bool down}) {
    if (_closed || _width == 0) return;
    final message = ByteData(8)
      ..setUint8(0, 4)
      ..setUint8(1, down ? 1 : 0)
      ..setUint32(4, keysym);
    _socket.add(message.buffer.asUint8List());
  }

  void pressKey(int keysym, {List<int> modifiers = const []}) {
    for (final modifier in modifiers) {
      key(modifier, down: true);
    }
    key(keysym, down: true);
    key(keysym, down: false);
    for (final modifier in modifiers.reversed) {
      key(modifier, down: false);
    }
  }

  Future<Uint8List> _read(int length) async {
    final bytes = Uint8List(length);
    var filled = 0;
    while (filled < length) {
      if (_closed) throw const SocketException('Remote desktop closed');
      if (_offset == _chunk.length) {
        if (!await _messages.moveNext()) {
          throw const SocketException('Remote desktop closed');
        }
        final message = _messages.current;
        if (message is! List<int> || message.length > 4 * _maxPixels + 65536) {
          throw _protocolError;
        }
        _chunk = message is Uint8List ? message : Uint8List.fromList(message);
        _offset = 0;
      }
      final count = (length - filled).clamp(0, _chunk.length - _offset);
      bytes.setRange(filled, filled + count, _chunk, _offset);
      _offset += count;
      filled += count;
    }
    return bytes;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _zrle = null;
    await _messages.cancel();
    await _socket.close();
  }
}

/// RFB type 2 uses one DES key with the bits of each password byte reversed.
/// DES-EDE with three identical keys is equivalent to a single DES operation.
Uint8List vncChallengeResponse(String password, Uint8List challenge) {
  if (challenge.length != 16) throw _protocolError;
  final key = Uint8List(24);
  for (final (index, byte) in password.codeUnits.take(8).indexed) {
    var reversed = 0;
    for (var shift = 0; shift < 8; shift++) {
      reversed = (reversed << 1) | ((byte >> shift) & 1);
    }
    key[index] = key[index + 8] = key[index + 16] = reversed;
  }
  final cipher = DESedeEngine()..init(true, KeyParameter(key));
  final response = Uint8List(16);
  cipher.processBlock(challenge, 0, response, 0);
  cipher.processBlock(challenge, 8, response, 8);
  return response;
}
