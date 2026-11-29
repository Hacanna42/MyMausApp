import 'dart:io';
import 'dart:math' show min;
import 'dart:typed_data';

const _tileSize = 64;
const _invalid = FormatException('Invalid ZRLE desktop rectangle');

/// RFC 6143 §7.7.6. Each connection keeps one zlib stream for its rectangles.
/// The negotiated pixel format packs red, green and blue into three bytes.
class ZrleDecoder {
  final _filter = RawZLibFilter.inflateFilter();

  static int maxDecodedBytes(int width, int height) {
    final columns = (width + _tileSize - 1) ~/ _tileSize;
    final rows = (height + _tileSize - 1) ~/ _tileSize;
    // Plain RLE can need four bytes per pixel. Allow a full palette and the
    // subencoding byte in each tile as well.
    return 4 * width * height + (1 + 127 * 3) * columns * rows;
  }

  void paint(
    Uint8List compressed,
    Uint8List pixels,
    int stride, {
    required int x,
    required int y,
    required int width,
    required int height,
  }) {
    final output = BytesBuilder(copy: false);
    final limit = maxDecodedBytes(width, height);
    _filter.process(compressed, 0, compressed.length);
    for (
      var chunk = _filter.processed();
      chunk != null;
      chunk = _filter.processed()
    ) {
      if (output.length + chunk.length > limit) throw _invalid;
      output.add(chunk);
    }
    final input = _ZrleInput(output.takeBytes());
    final image = ByteData.sublistView(pixels);
    for (var row = 0; row < height; row += _tileSize) {
      for (var column = 0; column < width; column += _tileSize) {
        final tile = _Tile(
          image,
          (y + row) * stride + x + column,
          stride,
          min(_tileSize, width - column),
          min(_tileSize, height - row),
        );
        tile.paint(input);
      }
    }
    if (!input.done) throw _invalid;
  }
}

class _ZrleInput {
  _ZrleInput(this._bytes);

  final Uint8List _bytes;
  int _offset = 0;

  bool get done => _offset == _bytes.length;

  int byte() {
    if (done) throw _invalid;
    return _bytes[_offset++];
  }

  int color() => 0xff000000 | byte() | (byte() << 8) | (byte() << 16);

  int runLength(int remaining) {
    var length = 1;
    int next;
    do {
      next = byte();
      length += next;
      if (length > remaining) throw _invalid;
    } while (next == 255);
    return length;
  }
}

class _Tile {
  _Tile(this.image, this.start, this.stride, this.width, this.height);

  final ByteData image;
  final int start;
  final int stride;
  final int width;
  final int height;
  int _position = 0;

  void _write(int color, [int count = 1]) {
    for (var index = 0; index < count; index++, _position++) {
      final pixel = start + (_position ~/ width) * stride + _position % width;
      image.setUint32(pixel * 4, color, Endian.little);
    }
  }

  void paint(_ZrleInput input) {
    final mode = input.byte();
    final size = width * height;
    switch (mode) {
      case 0:
        while (_position < size) {
          _write(input.color());
        }
      case 1:
        _write(input.color(), size);
      case >= 2 && <= 16:
        final palette = List.generate(mode, (_) => input.color());
        final bits = mode == 2 ? 1 : (mode <= 4 ? 2 : 4);
        final mask = (1 << bits) - 1;
        for (var row = 0; row < height; row++) {
          var packed = 0;
          var shift = 0;
          for (var column = 0; column < width; column++) {
            if (shift == 0) {
              packed = input.byte();
              shift = 8;
            }
            shift -= bits;
            final index = (packed >> shift) & mask;
            if (index >= palette.length) throw _invalid;
            _write(palette[index]);
          }
        }
      case 128:
        while (_position < size) {
          final color = input.color();
          _write(color, input.runLength(size - _position));
        }
      case >= 130:
        final palette = List.generate(mode - 128, (_) => input.color());
        while (_position < size) {
          final entry = input.byte();
          final index = entry & 127;
          if (index >= palette.length) throw _invalid;
          final count = entry >= 128 ? input.runLength(size - _position) : 1;
          _write(palette[index], count);
        }
      default:
        throw _invalid;
    }
  }
}
