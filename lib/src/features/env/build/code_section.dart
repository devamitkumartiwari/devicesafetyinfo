// Reads the hashed code section (src/dsi_env_section.h) out of a built library, so the build
// hook can bind the env key to the exact machine code that will run.
import 'dart:typed_data';

import 'secure_bundle.dart';

/// ELF section name (Android).
const String envElfSection = 'dsienv_text';

/// Mach-O segment and section (iOS).
const String envMachOSegment = '__TEXT';

/// Mach-O section name.
const String envMachOSection = '__dsienv';

/// The bytes of the env code section in an ELF (32/64-bit little-endian) or thin 64-bit Mach-O
/// file; `null` when the format isn't supported or the section is missing.
Uint8List? envCodeSection(Uint8List file) {
  if (file.length < 64) return null;
  final d = ByteData.sublistView(file);
  if (file[0] == 0x7F &&
      file[1] == 0x45 &&
      file[2] == 0x4C &&
      file[3] == 0x46) {
    return _elf(file, d);
  }
  if (d.getUint32(0, Endian.little) == 0xFEEDFACF) return _machO(file, d);
  return null;
}

/// BLAKE2b-256 of [section], as `code_hash` in src/dsi_env.c computes it in memory.
Uint8List envCodeHash(Uint8List section) => blake2bUnkeyed(section, 32);

Uint8List? _slice(Uint8List file, int offset, int size) {
  if (offset < 0 || size <= 0 || offset + size > file.length) return null;
  return Uint8List.sublistView(file, offset, offset + size);
}

Uint8List? _elf(Uint8List file, ByteData d) {
  final is64 = file[4] == 2;
  if (file[5] != 1) return null; // little-endian only
  const le = Endian.little;
  final shoff = is64 ? d.getUint64(0x28, le) : d.getUint32(0x20, le);
  final shentsize = d.getUint16(is64 ? 0x3A : 0x2E, le);
  final shnum = d.getUint16(is64 ? 0x3C : 0x30, le);
  final shstrndx = d.getUint16(is64 ? 0x3E : 0x32, le);
  if (shoff <= 0 ||
      shstrndx >= shnum ||
      shoff + shnum * shentsize > file.length) {
    return null;
  }
  (int, int, int) header(int i) {
    final h = shoff + i * shentsize;
    final name = d.getUint32(h, le);
    final offset = is64 ? d.getUint64(h + 0x18, le) : d.getUint32(h + 0x10, le);
    final size = is64 ? d.getUint64(h + 0x20, le) : d.getUint32(h + 0x14, le);
    return (name, offset, size);
  }

  final (_, strOff, strSize) = header(shstrndx);
  final strings = _slice(file, strOff, strSize);
  if (strings == null) return null;
  final wanted = envElfSection.codeUnits;
  for (var i = 0; i < shnum; i++) {
    final (name, offset, size) = header(i);
    if (name + wanted.length >= strings.length) continue;
    var match = strings[name + wanted.length] == 0;
    for (var k = 0; match && k < wanted.length; k++) {
      match = strings[name + k] == wanted[k];
    }
    if (match) return _slice(file, offset, size);
  }
  return null;
}

Uint8List? _machO(Uint8List file, ByteData d) {
  const le = Endian.little;
  final ncmds = d.getUint32(16, le);
  var off = 32;
  String name16(int at) {
    final b = file.sublist(at, at + 16);
    final end = b.indexOf(0);
    return String.fromCharCodes(end < 0 ? b : b.sublist(0, end));
  }

  for (var i = 0; i < ncmds; i++) {
    if (off + 8 > file.length) return null;
    final cmd = d.getUint32(off, le);
    final size = d.getUint32(off + 4, le);
    if (size < 8) return null;
    if (cmd == 0x19 && off + 72 <= file.length) {
      final nsects = d.getUint32(off + 64, le);
      for (var s = 0; s < nsects; s++) {
        final sect = off + 72 + s * 80;
        if (sect + 80 > file.length) return null;
        if (name16(sect) == envMachOSection &&
            name16(sect + 16) == envMachOSegment) {
          final size = d.getUint64(sect + 40, le);
          final offset = d.getUint32(sect + 48, le);
          return _slice(file, offset, size);
        }
      }
    }
    off += size;
  }
  return null;
}
