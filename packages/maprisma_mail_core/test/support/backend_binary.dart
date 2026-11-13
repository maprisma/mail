import 'dart:io';

/// The backend tools/build-backend made ($MAPRISMA_MAIL_BACKEND first), or null (tests skip).
String? backendBinary() {
  final explicit = Platform.environment['MAPRISMA_MAIL_BACKEND'];
  if (explicit != null && File(explicit).existsSync()) return File(explicit).absolute.path;
  final built = File('../../build/backend/omamail');
  return built.existsSync() ? built.absolute.path : null;
}

/// A 64-bit FNV-1a digest of [bytes] (a file's content in a storage snapshot).
String fnv1a(List<int> bytes) {
  var hash = 0xcbf29ce484222325;
  for (final b in bytes) {
    hash ^= b;
    hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return hash.toRadixString(16);
}
