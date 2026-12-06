import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../app_language.dart';

/// One file inside a zip archive, read from its central directory.
class ZipEntry {
  const ZipEntry({
    required this.name,
    required this.size,
    required this.compressedSize,
    required this.method,
    required this.offset,
    required this.encrypted,
  });
  final String name;
  final int size;
  final int compressedSize;
  final int method;
  final int offset;
  final bool encrypted;

  bool get isFolder => name.endsWith('/');
  bool get readable => !encrypted && (method == 0 || method == 8);
}

const _maxEntries = 5000;

int _u16(ByteData data, int at) => data.getUint16(at, Endian.little);
int _u32(ByteData data, int at) => data.getUint32(at, Endian.little);
int _u64(ByteData data, int at) => data.getUint64(at, Endian.little);

Future<Uint8List> _read(RandomAccessFile file, int at, int length) async {
  await file.setPosition(at);
  final bytes = await file.read(length);
  if (bytes.length != length) {
    throw FormatException(
      tr('압축 파일의 일부가 빠져 있어요.', 'Part of this archive is missing.'),
    );
  }
  return bytes;
}

/// Lists a zip archive's files without unpacking it.
Future<List<ZipEntry>> readZipEntries(File archive) async {
  final file = await archive.open();
  try {
    final length = await file.length();
    if (length < 22) {
      throw FormatException(tr('zip 파일이 아니에요.', "This isn't a zip file."));
    }
    final tailLength = length < 65557 ? length : 65557;
    final tail = await _read(file, length - tailLength, tailLength);
    final view = ByteData.sublistView(tail);
    var end = -1;
    for (var at = tail.length - 22; at >= 0; at--) {
      if (_u32(view, at) == 0x06054b50) {
        end = at;
        break;
      }
    }
    if (end < 0) {
      throw FormatException(tr('zip 파일이 아니에요.', "This isn't a zip file."));
    }
    var count = _u16(view, end + 10);
    var size = _u32(view, end + 12);
    var start = _u32(view, end + 16);
    // Archives past 4 GB or 65535 files keep the real numbers in a Zip64 record.
    if ((count == 0xFFFF || size == 0xFFFFFFFF || start == 0xFFFFFFFF) &&
        end >= 20 &&
        _u32(view, end - 20) == 0x07064b50) {
      final record = ByteData.sublistView(
        await _read(file, _u64(view, end - 12), 56),
      );
      if (_u32(record, 0) == 0x06064b50) {
        count = _u64(record, 32);
        size = _u64(record, 40);
        start = _u64(record, 48);
      }
    }
    if (start + size > length) {
      throw FormatException(
        tr('압축 파일의 일부가 빠져 있어요.', 'Part of this archive is missing.'),
      );
    }
    final directory = await _read(file, start, size);
    final data = ByteData.sublistView(directory);
    final entries = <ZipEntry>[];
    var at = 0;
    while (entries.length < count &&
        entries.length < _maxEntries &&
        at + 46 <= directory.length &&
        _u32(data, at) == 0x02014b50) {
      final flags = _u16(data, at + 8);
      final nameLength = _u16(data, at + 28);
      final extraLength = _u16(data, at + 30);
      final commentLength = _u16(data, at + 32);
      if (at + 46 + nameLength + extraLength > directory.length) break;
      var compressed = _u32(data, at + 20);
      var plain = _u32(data, at + 24);
      var offset = _u32(data, at + 42);
      final nameBytes = directory.sublist(at + 46, at + 46 + nameLength);
      final name = utf8.decode(nameBytes, allowMalformed: true);
      var extra = at + 46 + nameLength;
      final extraEnd = extra + extraLength;
      while (extra + 4 <= extraEnd) {
        final id = _u16(data, extra);
        final fieldLength = _u16(data, extra + 2);
        if (id == 0x0001) {
          var value = extra + 4;
          if (plain == 0xFFFFFFFF && value + 8 <= extraEnd) {
            plain = _u64(data, value);
            value += 8;
          }
          if (compressed == 0xFFFFFFFF && value + 8 <= extraEnd) {
            compressed = _u64(data, value);
            value += 8;
          }
          if (offset == 0xFFFFFFFF && value + 8 <= extraEnd) {
            offset = _u64(data, value);
          }
        }
        extra += 4 + fieldLength;
      }
      entries.add(
        ZipEntry(
          name: name,
          size: plain,
          compressedSize: compressed,
          method: _u16(data, at + 10),
          offset: offset,
          encrypted: flags & 1 == 1,
        ),
      );
      at += 46 + nameLength + extraLength + commentLength;
    }
    return entries;
  } finally {
    await file.close();
  }
}

/// Unpacks one file from the archive into memory.
Future<Uint8List> readZipEntry(File archive, ZipEntry entry) async {
  if (!entry.readable) {
    throw FormatException(
      tr('이 파일은 휴대폰에서 풀 수 없어요.', "This file can't be unzipped on your phone."),
    );
  }
  final file = await archive.open();
  try {
    final header = ByteData.sublistView(await _read(file, entry.offset, 30));
    if (_u32(header, 0) != 0x04034b50) {
      throw FormatException(tr('압축 파일이 손상됐어요.', 'This archive is damaged.'));
    }
    final dataAt = entry.offset + 30 + _u16(header, 26) + _u16(header, 28);
    final packed = await _read(file, dataAt, entry.compressedSize);
    if (entry.method == 0) return packed;
    return Uint8List.fromList(ZLibDecoder(raw: true).convert(packed));
  } finally {
    await file.close();
  }
}
