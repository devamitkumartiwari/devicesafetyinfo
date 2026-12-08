import 'dart:io';
import 'dart:typed_data';

/// A file inside a ZIP archive (APK, AAB, IPA).
final class ZipEntry {
  /// Creates an entry.
  const ZipEntry(this.name, this.bytes);

  /// Path inside the archive.
  final String name;

  /// Uncompressed contents.
  final Uint8List bytes;
}

/// Reads the files of a ZIP archive (stored and deflated entries; no ZIP64, no encryption).
/// Small and dependency-free, enough for app packages.
Iterable<ZipEntry> readZip(Uint8List data) sync* {
  final view = ByteData.sublistView(data);
  int u16(int o) => view.getUint16(o, Endian.little);
  int u32(int o) => view.getUint32(o, Endian.little);

  // End of central directory: scan back over a possible comment (max 64 KiB).
  var eocd = -1;
  for (
    var i = data.length - 22;
    i >= 0 && i >= data.length - 22 - 0xFFFF;
    i--
  ) {
    if (u32(i) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw const FormatException('Not a ZIP archive.');
  final count = u16(eocd + 10);
  var offset = u32(eocd + 16);
  if (offset == 0xFFFFFFFF || count == 0xFFFF) {
    throw const FormatException('ZIP64 archives are not supported.');
  }

  for (var n = 0; n < count; n++) {
    if (u32(offset) != 0x02014b50) {
      throw const FormatException('Corrupt ZIP central directory.');
    }
    final flags = u16(offset + 8);
    final method = u16(offset + 10);
    final compressed = u32(offset + 20);
    final nameLen = u16(offset + 28);
    final extraLen = u16(offset + 30);
    final commentLen = u16(offset + 32);
    final local = u32(offset + 42);
    final name = String.fromCharCodes(
      data.sublist(offset + 46, offset + 46 + nameLen),
    );
    offset += 46 + nameLen + extraLen + commentLen;

    if (name.endsWith('/')) continue;
    if (flags & 1 != 0) continue; // encrypted
    if (u32(local) != 0x04034b50) continue;
    final start = local + 30 + u16(local + 26) + u16(local + 28);
    final raw = Uint8List.sublistView(data, start, start + compressed);
    switch (method) {
      case 0:
        yield ZipEntry(name, raw);
      case 8:
        yield ZipEntry(
          name,
          Uint8List.fromList(ZLibDecoder(raw: true).convert(raw)),
        );
      default:
        continue; // unsupported compression; skipped
    }
  }
}
