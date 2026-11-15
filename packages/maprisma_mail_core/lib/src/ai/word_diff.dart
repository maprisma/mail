/// A word-level diff of a draft's text and the AI's version (docs/proposal.md, "Reply and
/// rewrite"): the text is split into words, spaces and punctuation; the changes between
/// them are grouped into [Hunk]s that are accepted or kept one by one.
library;

/// Words (letters, digits, apostrophes and joiners inside a word), runs of spaces (newlines
/// separate), and single other characters.
List<String> diffTokens(String text) {
  final out = <String>[];
  final re = RegExp(r"[\p{L}\p{N}\p{M}]+(?:['’\-][\p{L}\p{N}\p{M}]+)*|\n|[ \t ]+|.", unicode: true, dotAll: true);
  for (final m in re.allMatches(text)) {
    out.add(m[0]!);
  }
  return out;
}

enum DiffOp { equal, delete, insert }

typedef DiffPart = ({DiffOp op, String text});

/// The shortest edit script from [a] to [b] (Myers' O(ND) algorithm, with common prefix and
/// suffix trimmed first). Above [maxCost] edits the middle becomes one replace.
List<DiffPart> diffLists(List<String> a, List<String> b, {int maxCost = 4000}) {
  var start = 0;
  while (start < a.length && start < b.length && a[start] == b[start]) {
    start++;
  }
  var endA = a.length, endB = b.length;
  while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) {
    endA--;
    endB--;
  }
  final out = <DiffPart>[];
  void add(DiffOp op, String text) {
    if (text.isEmpty) return;
    if (out.isNotEmpty && out.last.op == op) {
      out[out.length - 1] = (op: op, text: out.last.text + text);
    } else {
      out.add((op: op, text: text));
    }
  }

  add(DiffOp.equal, a.sublist(0, start).join());
  final x = a.sublist(start, endA), y = b.sublist(start, endB);
  final n = x.length, m = y.length;
  if (n == 0 || m == 0 || n + m > 2 * maxCost) {
    add(DiffOp.delete, x.join());
    add(DiffOp.insert, y.join());
  } else {
    final max = n + m;
    final offset = max;
    var v = List<int>.filled(2 * max + 2, 0);
    final trace = <List<int>>[];
    var found = -1;
    for (var d = 0; d <= max && d <= maxCost; d++) {
      trace.add(List<int>.of(v));
      for (var k = -d; k <= d; k += 2) {
        int i;
        if (k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1])) {
          i = v[offset + k + 1];
        } else {
          i = v[offset + k - 1] + 1;
        }
        var j = i - k;
        while (i < n && j < m && x[i] == y[j]) {
          i++;
          j++;
        }
        v[offset + k] = i;
        if (i >= n && j >= m) {
          found = d;
          break;
        }
      }
      if (found >= 0) break;
    }
    if (found < 0) {
      add(DiffOp.delete, x.join());
      add(DiffOp.insert, y.join());
    } else {
      // Walk back through the saved states.
      final ops = <DiffPart>[];
      var i = n, j = m;
      for (var d = found; d > 0; d--) {
        final vv = trace[d];
        final k = i - j;
        final prevK = (k == -d || (k != d && vv[offset + k - 1] < vv[offset + k + 1])) ? k + 1 : k - 1;
        final prevI = vv[offset + prevK];
        final prevJ = prevI - prevK;
        while (i > prevI && j > prevJ) {
          ops.add((op: DiffOp.equal, text: x[--i]));
          j--;
        }
        if (i == prevI) {
          ops.add((op: DiffOp.insert, text: y[--j]));
        } else {
          ops.add((op: DiffOp.delete, text: x[--i]));
        }
      }
      while (i > 0 && j > 0) {
        ops.add((op: DiffOp.equal, text: x[--i]));
        j--;
      }
      for (final o in ops.reversed) {
        add(o.op, o.text);
      }
    }
  }
  add(DiffOp.equal, a.sublist(endA).join());
  return out;
}

/// One change: [before] (in the draft) becomes [after] (the AI's), between equal text.
final class Hunk {
  Hunk(this.before, this.after);
  final String before, after;

  /// null: not decided yet; true: the AI's text taken; false: the draft's kept.
  bool? accepted;
}

/// The diff as a sequence of equal strings and hunks.
final class WordDiff {
  WordDiff._(this.parts);

  /// Each part is a String (unchanged text) or a [Hunk].
  final List<Object> parts;

  factory WordDiff.of(String before, String after) {
    final raw = diffLists(diffTokens(before), diffTokens(after));
    final parts = <Object>[];
    var del = StringBuffer(), ins = StringBuffer();
    void flush() {
      if (del.isEmpty && ins.isEmpty) return;
      parts.add(Hunk(del.toString(), ins.toString()));
      del = StringBuffer();
      ins = StringBuffer();
    }

    for (var idx = 0; idx < raw.length; idx++) {
      final p = raw[idx];
      if (p.op == DiffOp.equal) {
        // A single space or punctuation mark between two changes joins them (one readable hunk).
        final joins = (del.isNotEmpty || ins.isNotEmpty) &&
            idx + 1 < raw.length &&
            raw[idx + 1].op != DiffOp.equal &&
            RegExp(r'^[ \t]{1,2}$').hasMatch(p.text);
        if (joins) {
          del.write(p.text);
          ins.write(p.text);
          continue;
        }
        flush();
        parts.add(p.text);
      } else if (p.op == DiffOp.delete) {
        del.write(p.text);
      } else {
        ins.write(p.text);
      }
    }
    flush();
    return WordDiff._(parts);
  }

  List<Hunk> get hunks => [for (final p in parts) if (p is Hunk) p];
  bool get unchanged => hunks.isEmpty;
  Hunk? get nextOpen => hunks.where((h) => h.accepted == null).firstOrNull;
  bool get decided => hunks.every((h) => h.accepted != null);

  /// The text with every decided hunk applied; open ones keep the draft's text ([openTakes]
  /// false) or take the AI's ([openTakes] true).
  String result({bool openTakes = false}) {
    final b = StringBuffer();
    for (final p in parts) {
      if (p is String) {
        b.write(p);
      } else if (p is Hunk) {
        b.write((p.accepted ?? openTakes) ? p.after : p.before);
      }
    }
    return b.toString();
  }

  void acceptAll() {
    for (final h in hunks) {
      h.accepted ??= true;
    }
  }

  void keepRest() {
    for (final h in hunks) {
      h.accepted ??= false;
    }
  }
}
