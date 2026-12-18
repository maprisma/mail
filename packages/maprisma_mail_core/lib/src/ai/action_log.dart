/// The shared log of what Ask AI changed (Maprisma Settings' docs/ask-ai-rules.md, "The log"):
/// `$XDG_STATE_HOME/maprisma-ai/actions.jsonl` with its lock `actions.lock`. The same protocol as
/// Maprisma Theme's rules.dart: lock first, then open the data file; trim to the newest 500
/// above 1000 lines or 1 MiB. A failure to log never blocks or undoes a step. Targets carry no
/// mail content (only what kind of draft, how many messages).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:maprisma_core_kit/files.dart' show chmodPath;
import 'package:path/path.dart' as p;

import 'posix.dart';

const askAiLogMax = 1000, askAiLogKeep = 500, askAiLogBytes = 1 << 20;

final _random = Random.secure();

/// A new proposal id (one per executed step).
String newProposalId() => List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

/// Appends one entry for app "mail". [stateHome] is XDG_STATE_HOME (or ~/.local/state).
void appendMailAiLog(String stateHome, {required String op, required String action, required String target, required String result}) {
  if (!Platform.isLinux) return;
  final dir = p.join(stateHome, 'maprisma-ai');
  final path = p.join(dir, 'actions.jsonl');
  try {
    Directory(dir).createSync(recursive: true);
    if (FileSystemEntity.typeSync(dir, followLinks: false) != FileSystemEntityType.directory || Posix.instance.ownerOf(dir, follow: false) != Posix.instance.uid) {
      return;
    }
    chmodPath(dir, 0x1c0);
    Posix.instance.withFlock(p.join(dir, 'actions.lock'), () {
      if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.link) return;
      final entry = {
        'time': DateTime.now().toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+Z$'), 'Z'),
        'op': op,
        'app': 'mail',
        'action': action,
        'target': target.length > 200 ? target.substring(0, 200) : target,
        'result': result,
      };
      if (!Posix.instance.appendPrivate(path, utf8.encode('${jsonEncode(entry)}\n'), trimIncompleteLine: true)) return;
      final data = File(path);
      final size = data.lengthSync();
      final lines = data.readAsStringSync().split('\n');
      final complete = lines.sublist(0, lines.length - 1);
      if (complete.length > askAiLogMax || size > askAiLogBytes) {
        final keep = complete.length > askAiLogKeep ? complete.sublist(complete.length - askAiLogKeep) : complete;
        final tmp = p.join(dir, '.actions.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp');
        if (!Posix.instance.writeNewPrivate(tmp, utf8.encode('${keep.join('\n')}\n'))) return;
        File(tmp).renameSync(path);
      }
    });
  } on Object {
    // a record only
  }
}
