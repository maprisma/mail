/// "My tone" (docs/proposal.md, AI features 3): greetings, sign-offs, typical length and the
/// form of address (Du/Sie, tu/vous, …) worked out **on this PC** from the user's sent mail, per
/// language, without any AI. Names in greetings become `{name}`; only these patterns and
/// numbers are kept, never the mails.
library;

import 'dart:convert';
import 'dart:math';

import 'sanitize.dart';

const toneLanguages = ['en', 'de', 'fr', 'es', 'it', 'pt', 'nl', 'pl'];

const _stopwords = <String, List<String>>{
  'en': ['the', 'and', 'you', 'is', 'to', 'for', 'that', 'with', 'have', 'this', 'thanks', 'please', 'are', 'will', 'can'],
  'de': ['und', 'ich', 'die', 'der', 'das', 'nicht', 'ist', 'mit', 'für', 'auf', 'sie', 'du', 'wir', 'gerne', 'danke', 'bitte', 'auch', 'ein', 'eine'],
  'fr': ['le', 'la', 'les', 'et', 'je', 'vous', 'est', 'pour', 'pas', 'que', 'une', 'merci', 'avec', 'bien', 'nous'],
  'es': ['el', 'la', 'que', 'y', 'de', 'los', 'por', 'para', 'con', 'una', 'gracias', 'es', 'muy', 'pero', 'usted'],
  'it': ['il', 'che', 'di', 'e', 'per', 'non', 'una', 'sono', 'con', 'grazie', 'ciao', 'della', 'anche', 'mi', 'lei'],
  'pt': ['o', 'que', 'de', 'e', 'não', 'para', 'com', 'uma', 'os', 'obrigado', 'obrigada', 'você', 'mais', 'muito', 'está'],
  'nl': ['de', 'het', 'een', 'en', 'ik', 'je', 'niet', 'van', 'is', 'met', 'voor', 'bedankt', 'dank', 'u', 'groet'],
  'pl': ['i', 'w', 'nie', 'na', 'się', 'że', 'jest', 'to', 'z', 'do', 'dziękuję', 'pozdrawiam', 'czy', 'jak', 'pan', 'pani'],
};

/// The language of [text] by its common words; null when too short to tell.
String? detectLanguage(String text) {
  final words = RegExp(r'[\p{L}]+', unicode: true).allMatches(text.toLowerCase()).map((m) => m[0]!).toList();
  if (words.length < 4) return null;
  String? best;
  var bestScore = 0;
  for (final e in _stopwords.entries) {
    final set = e.value.toSet();
    final score = words.where(set.contains).length;
    if (score > bestScore) {
      best = e.key;
      bestScore = score;
    }
  }
  return bestScore >= 2 ? best : null;
}

const _greetingWords = [
  'hi', 'hello', 'hey', 'dear', 'good morning', 'good afternoon', 'hallo', 'hi', 'liebe', 'lieber', 'sehr geehrte', 'sehr geehrter', 'guten morgen', 'guten tag', 'moin', 'servus',
  'bonjour', 'salut', 'cher', 'chère', 'madame', 'monsieur', 'hola', 'estimado', 'estimada', 'buenos días', 'ciao', 'caro', 'cara', 'gentile', 'buongiorno', 'salve',
  'olá', 'ola', 'oi', 'prezado', 'prezada', 'caro', 'cara', 'bom dia', 'hoi', 'beste', 'geachte', 'goedemorgen', 'dag', 'cześć', 'witam', 'dzień dobry', 'szanowny', 'szanowna', 'drogi', 'droga',
];
const _signoffWords = [
  'best', 'regards', 'cheers', 'thanks', 'thank you', 'kind regards', 'best regards', 'sincerely', 'all the best', 'talk soon',
  'viele grüße', 'liebe grüße', 'beste grüße', 'freundliche grüße', 'mit freundlichen grüßen', 'grüße', 'lg', 'vg', 'gruß', 'danke', 'herzliche grüße', 'bis bald', 'ciao',
  'cordialement', 'bien à vous', 'bonne journée', 'merci', 'à bientôt', 'amicalement', 'bises',
  'saludos', 'un saludo', 'atentamente', 'gracias', 'un abrazo', 'cordiali saluti', 'saluti', 'grazie', 'a presto', 'un abbraccio',
  'atenciosamente', 'abraços', 'abraço', 'obrigado', 'obrigada', 'cumprimentos', 'met vriendelijke groet', 'groet', 'groeten', 'hartelijke groet', 'bedankt',
  'pozdrawiam', 'z poważaniem', 'dziękuję', 'serdecznie pozdrawiam', 'pozdrowienia',
];

/// What one language's mails look like.
final class ToneStats {
  ToneStats();
  int mails = 0;
  final greetings = <String, int>{};
  final signoffs = <String, int>{};
  final lengths = <int>[];
  int formal = 0, informal = 0;

  Map<String, dynamic> toJson() => {
        'mails': mails,
        'greetings': _top(greetings),
        'signoffs': _top(signoffs),
        'median_words': median,
        if (formal + informal > 0) 'formal_share': (formal / (formal + informal) * 100).round(),
      };

  int get median {
    if (lengths.isEmpty) return 0;
    final s = [...lengths]..sort();
    return s[s.length ~/ 2];
  }

  static List<String> _top(Map<String, int> m) {
    final e = m.entries.where((x) => x.value >= 2).toList()..sort((a, b) => b.value.compareTo(a.value));
    return [for (final x in e.take(3)) x.key];
  }
}

/// A greeting line as a pattern: the greeting words kept, a following name made `{name}`;
/// null when [line] isn't one.
String? greetingPattern(String line) {
  final t = line.trim();
  if (t.isEmpty || t.length > 60 || t.split(RegExp(r'\s+')).length > 6) return null;
  final lower = t.toLowerCase();
  final word = _greetingWords.where((g) => lower == g || lower.startsWith('$g ') || lower.startsWith('$g,') || lower.startsWith('$g!')).fold<String?>(null, (best, g) => best == null || g.length > best.length ? g : best);
  if (word == null) return null;
  final head = t.substring(0, word.length);
  final rest = t.substring(word.length);
  final end = RegExp(r'[,!:.]?\s*$').firstMatch(rest)?[0]?.trim() ?? '';
  final middle = rest.substring(0, rest.length - (RegExp(r'[,!:.]?\s*$').firstMatch(rest)?[0]?.length ?? 0)).trim();
  if (middle.isEmpty) return '$head$end';
  // Formal titles stay ("Sehr geehrte Frau {name}").
  final title = RegExp(r'^(Frau|Herr|Mr\.?|Mrs\.?|Ms\.?|Dr\.?|Madame|Monsieur|Señor|Señora|Signor|Signora|Sr\.?|Sra\.?|Mevrouw|Meneer|Pan|Pani)\b', caseSensitive: false).firstMatch(middle)?[0];
  return '$head ${title != null ? '$title ' : ''}{name}$end';
}

/// A sign-off line (the words before the name), or null.
String? signoffPattern(String line) {
  final t = line.trim().replaceFirst(RegExp(r'[,!.]+$'), '');
  if (t.isEmpty || t.length > 40) return null;
  final lower = t.toLowerCase();
  for (final s in [..._signoffWords]..sort((a, b) => b.length.compareTo(a.length))) {
    if (lower == s || lower.startsWith('$s ')) {
      final extra = lower.substring(s.length).trim();
      if (extra.split(' ').where((w) => w.isNotEmpty).length > 2) return null;
      return line.trim().substring(0, s.length) + (line.trim().endsWith(',') ? ',' : '');
    }
  }
  return null;
}

final _formalDe = RegExp(r'(?<=\S\s+)(Sie|Ihnen|Ihr|Ihre|Ihrem|Ihren|Ihrer)\b');
final _informalDe = RegExp(r'\b(du|dich|dir|dein|deine|deinem|deinen|euch|ihr seid|Du|Dich|Dir|Dein|Deine)\b');
final _formal = <String, RegExp>{
  'fr': RegExp(r'\bvous\b', caseSensitive: false),
  'es': RegExp(r'\busted(es)?\b', caseSensitive: false),
  'it': RegExp(r'(?<=\S\s+)(Lei|La|Le|Suo|Sua)\b'),
  'pt': RegExp(r'\b(o senhor|a senhora|vossa)\b', caseSensitive: false),
  'nl': RegExp(r'\b(u|uw)\b', caseSensitive: false),
  'pl': RegExp(r'\b(pan|pani|państwo|pana|panu|panią)\b', caseSensitive: false),
};
final _informal = <String, RegExp>{
  'fr': RegExp(r'\b(tu|te|toi|ton|ta|tes)\b', caseSensitive: false),
  'es': RegExp(r'\b(tú|te|ti|tu|tus)\b', caseSensitive: false),
  'it': RegExp(r'\b(tu|ti|te|tuo|tua)\b', caseSensitive: false),
  'pt': RegExp(r'\b(você|tu|te|teu|tua)\b', caseSensitive: false),
  'nl': RegExp(r'\b(je|jij|jou|jouw)\b', caseSensitive: false),
  'pl': RegExp(r'\b(ty|ciebie|cię|tobie|twój|twoja)\b', caseSensitive: false),
};

/// The user's tone from their sent mails' texts (raw bodies: quotes and signatures are cut
/// here, the sign-off is read before the signature).
Map<String, dynamic> learnTone(Iterable<String> sentTexts) {
  final stats = <String, ToneStats>{};
  for (final raw in sentTexts) {
    final own = stripQuotedAndSignature(dropInvisible(raw));
    final lang = detectLanguage(own);
    if (lang == null) continue;
    final st = stats.putIfAbsent(lang, ToneStats.new);
    st.mails++;
    final lines = own.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    if (lines.isEmpty) continue;
    final g = greetingPattern(lines.first);
    if (g != null) st.greetings[g] = (st.greetings[g] ?? 0) + 1;
    for (final line in lines.reversed.take(3)) {
      final s = signoffPattern(line);
      if (s != null) {
        st.signoffs[s] = (st.signoffs[s] ?? 0) + 1;
        break;
      }
    }
    st.lengths.add(RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(own).length);
    if (lang == 'de') {
      final body = lines.skip(1).join(' ');
      st.formal += _formalDe.allMatches(body).length;
      st.informal += _informalDe.allMatches(body).length;
    } else if (_formal.containsKey(lang)) {
      final body = lines.join(' ');
      st.formal += _formal[lang]!.allMatches(body).length;
      st.informal += _informal[lang]!.allMatches(body).length;
    }
  }
  return {
    'version': 1,
    'languages': {
      for (final e in stats.entries)
        if (e.value.mails >= 2) e.key: e.value.toJson(),
    },
  };
}

/// The profile as prompt lines for [language] (or the most used one); '' without data.
String toneHint(Map<String, dynamic>? profile, String? language) {
  final langs = profile?['languages'];
  if (langs is! Map || langs.isEmpty) return '';
  Map? pick = language != null ? langs[language] as Map? : null;
  var lang = language;
  if (pick == null) {
    final sorted = langs.entries.toList()..sort((a, b) => ((b.value as Map)['mails'] as int? ?? 0).compareTo((a.value as Map)['mails'] as int? ?? 0));
    lang = '${sorted.first.key}';
    pick = sorted.first.value as Map;
  }
  final out = <String>['The user writes like this in "$lang" (worked out from their own sent mail):'];
  final g = pick['greetings'], s = pick['signoffs'];
  if (g is List && g.isNotEmpty) out.add('- greetings: ${g.map(jsonEncode).join(', ')}');
  if (s is List && s.isNotEmpty) out.add('- sign-offs: ${s.map(jsonEncode).join(', ')}');
  final words = pick['median_words'];
  if (words is int && words > 0) out.add('- typical length: about $words words');
  final formal = pick['formal_share'];
  if (formal is int) {
    out.add(formal >= 70 ? '- usually the formal form of address' : formal <= 30 ? '- usually the informal form of address' : '- formal or informal depending on the person: follow the thread');
  }
  return out.length > 1 ? out.join('\n') : '';
}

/// Up to [count] short snippets of sent mail for an optional AI refinement: names in greetings
/// masked, secrets masked, at most 300 characters each. The user previews and unticks them.
List<String> toneSnippets(Iterable<String> sentTexts, {int count = 25}) {
  final out = <String>[];
  for (final raw in sentTexts) {
    var own = maskSecrets(stripQuotedAndSignature(dropInvisible(raw)));
    final lines = own.split('\n');
    if (lines.isNotEmpty) {
      final g = greetingPattern(lines.first);
      if (g != null) lines[0] = g;
    }
    own = lines.join('\n').replaceAll(RegExp(r'[\w.+-]+@[\w-]+(\.[\w-]+)+'), '[address]').replaceAll(RegExp(r'\+?\d[\d /()-]{7,}\d'), '[number]').trim();
    if (own.length < 40) continue;
    out.add(own.substring(0, min(300, own.length)));
    if (out.length >= count) break;
  }
  return out;
}
