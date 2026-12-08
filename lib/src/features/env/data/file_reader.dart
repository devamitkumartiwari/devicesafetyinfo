// Reads env files from disk where `dart:io` exists, and reports "unsupported" elsewhere (web).
export 'file_reader_stub.dart' if (dart.library.io) 'file_reader_io.dart';
