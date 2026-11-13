/// omamail's account-registry lock, taken from Dart: `flock(LOCK_EX | LOCK_NB)` on
/// `<config>/omamail/.accounts.lock`, the very lock `accounts.save` holds while it checks the
/// revision and replaces accounts.json (omamail src/account/storage.rs,
/// src/platform/private_fs/unix.rs). Holding it, no backend can write the registry; reads stay
/// possible (they take no lock), so the revision can be checked under it.
///
/// Why: omamail refuses to save a registry without accounts, so removing the last account
/// deletes the file — and that must be as safe as a save: under the lock, only when the
/// revision is still the one the removal was decided on.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Another writer holds the registry lock right now.
final class RegistryBusy implements Exception {
  @override
  String toString() => 'RegistryBusy';
}

typedef _OpenC = Int32 Function(Pointer<Uint8>, Int32, VarArgs<(Uint32,)>);
typedef _OpenDart = int Function(Pointer<Uint8>, int, int);

final _libc = DynamicLibrary.process();
final _open = _libc.lookupFunction<_OpenC, _OpenDart>('open');
final _flock = _libc.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('flock');
final _close = _libc.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
final _malloc = _libc.lookupFunction<Pointer<Uint8> Function(IntPtr), Pointer<Uint8> Function(int)>('malloc');
final _free = _libc.lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('free');

const _oRdwr = 0x2, _oCreat = 0x40, _oCloexec = 0x80000;
const _lockEx = 2, _lockNb = 4;

/// O_NOFOLLOW differs between the Linux ABIs.
int get _oNofollow => switch (Abi.current()) {
      Abi.linuxArm64 || Abi.linuxArm => 0x8000,
      _ => 0x20000,
    };

int _openLock(String path) {
  final bytes = Uint8List.fromList([...utf8.encode(path), 0]);
  final buffer = _malloc(bytes.length);
  if (buffer == nullptr) return -1;
  try {
    buffer.asTypedList(bytes.length).setAll(0, bytes);
    return _open(buffer, _oRdwr | _oCreat | _oCloexec | _oNofollow, 0x180 /* 0600 */);
  } finally {
    _free(buffer);
  }
}

/// Runs [body] holding omamail's registry lock in [backendConfig] (the folder of
/// accounts.json). Throws [RegistryBusy] when another writer holds it, [FileSystemException]
/// when it cannot be opened. Linux only (as the app).
Future<T> withRegistryLock<T>(String backendConfig, Future<T> Function() body) async {
  final fd = _openLock(p.join(backendConfig, '.accounts.lock'));
  if (fd < 0) throw FileSystemException('cannot open the registry lock', backendConfig);
  try {
    if (_flock(fd, _lockEx | _lockNb) != 0) throw RegistryBusy();
    return await body();
  } finally {
    _close(fd); // closing releases the lock
  }
}

/// Deletes accounts.json in [backendConfig] under the registry lock, only when [stillCurrent]
/// (checked under the lock) says the registry is still the one read before. Returns false when
/// it changed meanwhile (nothing deleted). Throws [RegistryBusy].
Future<bool> clearRegistryFile(String backendConfig, Future<bool> Function() stillCurrent) async {
  if (!Directory(backendConfig).existsSync()) return true; // no registry: nothing to clear
  return withRegistryLock(backendConfig, () async {
    if (!await stillCurrent()) return false;
    final file = File(p.join(backendConfig, 'accounts.json'));
    if (file.existsSync()) file.deleteSync();
    return true;
  });
}
