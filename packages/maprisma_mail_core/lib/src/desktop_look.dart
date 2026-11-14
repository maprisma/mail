/// The desktop's palette and window corners (Maprisma layout rule 1), read as Maprisma Settings
/// reads them (maprisma_manager_core desktop_look.dart): COSMIC's theme files, Maprisma
/// Shell's scheme.json on Hyprland (written by Maprisma Theme), KDE's kdeglobals; nothing on
/// other desktops (the toolkit's default then).
/// `{desktop, colors: {accent, background, foreground, muted, selection, red, yellow, orange, green}, rounding, is_dark,
/// fonts: {ui, mono}}` (fonts: the desktop's interface and monospace families, each left out when unknown).
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

enum DesktopId { cosmic, kde, hyprland, other }

/// COSMIC / KDE / Hyprland / other from XDG_CURRENT_DESKTOP; MAPRISMA_MAIL_DESKTOP overrides it.
/// Only when XDG_CURRENT_DESKTOP is unset or empty: the session's name (XDG_SESSION_DESKTOP,
/// DESKTOP_SESSION), then a live Hyprland ([hyprlandSocketLive]) or Plasma's own variable; anything
/// unclear stays other.
DesktopId detectDesktop(Map<String, String> env) {
  final forced = env['MAPRISMA_MAIL_DESKTOP']?.toLowerCase();
  for (final d in DesktopId.values) {
    if (d.name == forced) return d;
  }
  DesktopId? named(String? value) {
    final names = (value ?? '').toUpperCase().split(':');
    if (names.contains('COSMIC')) return DesktopId.cosmic;
    if (names.contains('KDE') || names.contains('PLASMA') || names.contains('PLASMAWAYLAND')) return DesktopId.kde;
    if (names.contains('HYPRLAND')) return DesktopId.hyprland;
    return null;
  }

  final current = env['XDG_CURRENT_DESKTOP'] ?? '';
  if (current.isNotEmpty) return named(current) ?? DesktopId.other;
  final session = named(env['XDG_SESSION_DESKTOP']) ?? named(env['DESKTOP_SESSION'] == null ? null : p.basename(env['DESKTOP_SESSION']!));
  if (session != null) return session;
  if (hyprlandSocketLive(env)) return DesktopId.hyprland;
  if (env['KDE_FULL_SESSION'] == 'true') return DesktopId.kde;
  return DesktopId.other;
}

/// HYPRLAND_INSTANCE_SIGNATURE names a Hyprland whose socket is there
/// (`$XDG_RUNTIME_DIR/hypr/<signature>/.socket.sock`). The variable alone proves nothing: after a
/// Hyprland session it stays in the systemd user environment, so COSMIC and KDE apps see it too.
bool hyprlandSocketLive(Map<String, String> env) {
  final signature = env['HYPRLAND_INSTANCE_SIGNATURE'] ?? '', runtime = env['XDG_RUNTIME_DIR'] ?? '';
  if (signature.isEmpty || signature.contains('/') || signature.startsWith('.') || !runtime.startsWith('/')) return false;
  return FileSystemEntity.typeSync(p.join(runtime, 'hypr', signature, '.socket.sock')) != FileSystemEntityType.notFound;
}

/// What the reader needs: the environment, the home and config folders, and a way to ask
/// hyprctl (tests give fakes).
final class LookContext {
  LookContext({Map<String, String>? environment, String? home, Future<String?> Function(List<String> command)? run, DateTime Function()? clock, this.cosmicSystem = '/usr/share/cosmic'})
      : environment = environment ?? Platform.environment,
        home = home ?? (environment ?? Platform.environment)['HOME'] ?? '/',
        run = run ?? _run,
        clock = clock ?? DateTime.now;
  final Map<String, String> environment;
  final String home;
  final Future<String?> Function(List<String> command) run;
  final DateTime Function() clock;

  /// COSMIC's system defaults (tests give a temp folder).
  final String cosmicSystem;
  DesktopId get desktop => detectDesktop(environment);
  String get config {
    final x = environment['XDG_CONFIG_HOME'];
    return x != null && p.isAbsolute(x) ? x : p.join(home, '.config');
  }
}

Future<String?> _run(List<String> command) async {
  try {
    final r = await Process.run(command.first, command.sublist(1)).timeout(const Duration(seconds: 3));
    return r.exitCode == 0 ? '${r.stdout}' : null;
  } on Object {
    return null;
  }
}

Future<Map<String, dynamic>> desktopLook(LookContext ctx) async {
  final colors = switch (ctx.desktop) {
    DesktopId.cosmic => _cosmicColors(ctx),
    DesktopId.kde => _kdeColors(ctx),
    DesktopId.hyprland => _shellColors(ctx),
    DesktopId.other => <String, String>{},
  };
  final bg = colors['background'];
  return {
    'desktop': ctx.desktop.name,
    'colors': colors,
    'rounding': switch (ctx.desktop) {
      DesktopId.cosmic => _cosmicRounding(ctx),
      DesktopId.kde => 8,
      DesktopId.hyprland => await hyprRounding(ctx),
      DesktopId.other => null,
    },
    'is_dark': bg == null ? null : _dark(bg),
    'fonts': await desktopFonts(ctx),
  };
}

// --- fonts (the same in every Maprisma app; Maprisma Theme's Font & effects sets them) ------

/// The desktop's interface and monospace font families, `{ui, mono}`, each left out when it
/// can't be read: COSMIC's CosmicTk interface_font / monospace_font, KDE's kdeglobals font /
/// fixed, elsewhere (Hyprland, GNOME) GTK's gsettings font-name / monospace-font-name, asked at
/// most every 30 s.
Future<Map<String, String>> desktopFonts(LookContext ctx) async {
  String? clean(String? v) {
    final t = v?.trim();
    return t == null || t.isEmpty || t.length > 100 ? null : t;
  }

  final (String? ui, String? mono) = switch (ctx.desktop) {
    DesktopId.cosmic => (
      _ronFamily(_cosmicConfig(ctx, 'com.system76.CosmicTk', 'interface_font')),
      _ronFamily(_cosmicConfig(ctx, 'com.system76.CosmicTk', 'monospace_font')),
    ),
    DesktopId.kde => () {
      final text = _read(p.join(ctx.config, 'kdeglobals'), 1024 * 1024) ?? '';
      return (_kdeIni(text, 'General', 'font')?.split(',').first, _kdeIni(text, 'General', 'fixed')?.split(',').first);
    }(),
    _ => await _gtkFonts(ctx),
  };
  return {'ui': ?clean(ui), 'mono': ?clean(mono)};
}

String? _ronFamily(String? text) {
  final v = text == null ? null : ronField(text, 'family');
  return v?.replaceAll('"', '');
}

/// A Pango font ("Noto Sans  10", "Hack, 10") without its size.
String pangoFamily(String font) => font.trim().replaceFirst(RegExp(r',?\s+\d+(\.\d+)?$'), '').trim();

({DateTime at, (String?, String?) value})? _gtkFontCache;

Future<(String?, String?)> _gtkFonts(LookContext ctx) async {
  final now = ctx.clock();
  final cached = _gtkFontCache;
  if (cached != null && now.difference(cached.at).abs() < const Duration(seconds: 30)) return cached.value;
  Future<String?> get(String key) async {
    final out = (await ctx.run(['gsettings', 'get', 'org.gnome.desktop.interface', key]))?.trim() ?? '';
    return out.length > 2 && out.startsWith("'") && out.endsWith("'") ? pangoFamily(out.substring(1, out.length - 1)) : null;
  }

  final value = (await get('font-name'), await get('monospace-font-name'));
  _gtkFontCache = (at: now, value: value);
  return value;
}

({DateTime at, int? value})? _roundingCache;

/// Hyprland's window rounding (`hyprctl -j getoption decoration:rounding` → `.int`, 0–64),
/// asked at most every 30 s.
Future<int?> hyprRounding(LookContext ctx) async {
  final now = ctx.clock();
  final cached = _roundingCache;
  if (cached != null && now.difference(cached.at).abs() < const Duration(seconds: 30)) return cached.value;
  int? value;
  final out = await ctx.run(['hyprctl', '-j', 'getoption', 'decoration:rounding']);
  if (out != null) {
    try {
      final data = jsonDecode(out);
      final v = data is Map ? data['int'] : null;
      if (v is int) value = v.clamp(0, 64);
    } on FormatException {
      value = null;
    }
  }
  _roundingCache = (at: now, value: value);
  return value;
}

/// Maprisma Shell's colour scheme (XDG_STATE_HOME/maprisma-shell/scheme.json, written by
/// Maprisma Theme; Material names, hex without '#'), as Maprisma Playground reads it; empty
/// without it.
Map<String, String> _shellColors(LookContext ctx) {
  final stateHome = ctx.environment['XDG_STATE_HOME'];
  final state = stateHome != null && p.isAbsolute(stateHome) ? stateHome : p.join(ctx.home, '.local', 'state');
  final text = _read(p.join(state, 'maprisma-shell', 'scheme.json'), 256 * 1024);
  if (text == null) return {};
  Object? data;
  try {
    data = jsonDecode(text);
  } on FormatException {
    return {};
  }
  final colours = data is Map ? data['colours'] : null;
  if (colours is! Map) return {};
  String? c(String key) {
    final v = colours[key];
    return v is String && RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(v) ? '#${v.toLowerCase()}' : null;
  }

  final out = {
    'accent': c('primary'),
    'background': c('surface') ?? c('background'),
    'foreground': c('onSurface'),
    'muted': c('outline'),
    'selection': c('surfaceContainerHighest'),
    'red': c('error') ?? c('red'),
    'yellow': c('yellow'),
    'orange': c('peach'),
    'green': c('green'),
  };
  return {for (final e in out.entries) if (e.value != null) e.key: e.value!};
}

const _light = {
  'background': '#fafafb', 'foreground': '#323233', 'muted': '#77767b',
  'selection': '#dedddf', 'red': '#e01b24', 'yellow': '#c88800',
  'orange': '#e66100', 'green': '#26a269',
};
const _darkColors = {
  'background': '#222226', 'foreground': '#ffffff', 'muted': '#9a9996',
  'selection': '#3a3a3e', 'red': '#ff7b63', 'yellow': '#f8e45c',
  'orange': '#ffa348', 'green': '#8ff0a4',
};

bool _dark(String hex) {
  final v = int.parse(hex.substring(1), radix: 16);
  final r = (v >> 16) & 255, g = (v >> 8) & 255, b = v & 255;
  return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 < 0.5;
}

String? _read(String path, int max) {
  try {
    final f = File(path);
    if (FileSystemEntity.typeSync(path) != FileSystemEntityType.file || f.lengthSync() > max) return null;
    return utf8.decode(f.readAsBytesSync(), allowMalformed: true);
  } on FileSystemException {
    return null;
  }
}

// --- COSMIC ----------------------------------------------------------------------------

/// The user's config, else the system's defaults; in each the newest schema first (COSMIC 1.x
/// keeps its themes in `v2` and leaves `v1` empty or stale; the Mode is still `v1`).
String? _cosmicConfig(LookContext ctx, String component, String key) {
  for (final base in [p.join(ctx.config, 'cosmic'), ctx.cosmicSystem]) {
    for (final version in const ['v2', 'v1']) {
      final text = _read(p.join(base, component, version, key), 256 * 1024);
      if (text != null) return text;
    }
  }
  return null;
}

bool _cosmicDark(LookContext ctx) => (_cosmicConfig(ctx, 'com.system76.CosmicTheme.Mode', 'is_dark') ?? 'true').trim() != 'false';

/// COSMIC's theme: accent, background (base and on), success/warning/destructive.
Map<String, String> _cosmicColors(LookContext ctx) {
  final dark = _cosmicDark(ctx);
  final theme = dark ? 'com.system76.CosmicTheme.Dark' : 'com.system76.CosmicTheme.Light';
  String? container(String key, String field) {
    final text = _cosmicConfig(ctx, theme, key);
    return text == null ? null : ronColor(ronField(text, field));
  }

  final accent = container('accent', 'base') ?? ronColor(_cosmicConfig(ctx, theme, 'accent'));
  return {
    ...(dark ? _darkColors : _light),
    'accent': accent ?? '#63d0df',
    'background': ?container('background', 'base'),
    'foreground': ?container('background', 'on'),
    'green': ?container('success', 'base'),
    'yellow': ?container('warning', 'base'),
    'red': ?container('destructive', 'base'),
  };
}

int _cosmicRounding(LookContext ctx) {
  final theme = _cosmicDark(ctx) ? 'com.system76.CosmicTheme.Dark' : 'com.system76.CosmicTheme.Light';
  final radii = _cosmicConfig(ctx, theme, 'corner_radii');
  final small = radii == null ? null : ronField(radii, 'radius_s');
  final first = small == null ? null : RegExp(r'([0-9.]+)').firstMatch(small)?[1];
  return first == null ? 8 : double.tryParse(first)?.round() ?? 8;
}

/// The value after `key:` at the first nesting level of a RON struct, or null.
String? ronField(String text, String key) {
  var depth = 0;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (c == '(' || c == '[') {
      depth++;
    } else if (c == ')' || c == ']') {
      depth--;
    } else if (depth == 1 && text.startsWith(key, i) && (i == 0 || !RegExp(r'[\w]').hasMatch(text[i - 1]))) {
      var j = i + key.length;
      while (j < text.length && text[j] == ' ') {
        j++;
      }
      if (j >= text.length || text[j] != ':') continue;
      j++;
      final start = j;
      var d = 0;
      for (; j < text.length; j++) {
        final cj = text[j];
        if (cj == '(' || cj == '[') d++;
        if (cj == ')' || cj == ']') {
          if (d == 0) break;
          d--;
        }
        if (cj == ',' && d == 0) break;
      }
      return text.substring(start, j).trim();
    }
  }
  return null;
}

/// A RON colour `(red: 0.1, green: …, blue: …)` (schema v1) or `"#RRGGBBAA"` (v2) as #rrggbb, or
/// null.
String? ronColor(String? value) {
  if (value == null) return null;
  // COSMIC 1.x (schema v2) writes colours as "#RRGGBBAA" strings.
  final hexString = RegExp(r'^"?#([0-9a-fA-F]{6})(?:[0-9a-fA-F]{2})?"?$').firstMatch(value.trim());
  if (hexString != null) return '#${hexString[1]!.toLowerCase()}';
  int? part(String name) {
    final m = RegExp('$name:\\s*([0-9.eE+-]+)').firstMatch(value);
    final v = m == null ? null : double.tryParse(m[1]!);
    return v == null ? null : (v.clamp(0, 1) * 255).round();
  }

  final r = part('red'), g = part('green'), b = part('blue');
  if (r == null || g == null || b == null) return null;
  String hex(int v) => v.toRadixString(16).padLeft(2, '0');
  return '#${hex(r)}${hex(g)}${hex(b)}';
}

// --- KDE ---------------------------------------------------------------------------------

String? _kdeIni(String text, String group, String key) {
  String? current, found;
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.startsWith('[') && line.endsWith(']')) {
      current = line.substring(1, line.length - 1);
    } else if (current == group) {
      final eq = line.indexOf('=');
      if (eq > 0 && line.substring(0, eq).trim() == key) found = line.substring(eq + 1).trim();
    }
  }
  return found;
}

String? _kdeColor(String? value) {
  if (value == null) return null;
  final parts = value.split(',').map((v) => int.tryParse(v.trim())).toList();
  if ((parts.length != 3 && parts.length != 4) || parts.any((v) => v == null || v < 0 || v > 255)) return null;
  String hex(int v) => v.toRadixString(16).padLeft(2, '0');
  return '#${hex(parts[0]!)}${hex(parts[1]!)}${hex(parts[2]!)}';
}

/// Plasma's colour scheme from kdeglobals (as the Launcher reads it).
Map<String, String> _kdeColors(LookContext ctx) {
  final text = _read(p.join(ctx.config, 'kdeglobals'), 1024 * 1024) ?? '';
  String? c(String group, String key) => _kdeColor(_kdeIni(text, group, key));
  final bg = c('Colors:Window', 'BackgroundNormal');
  return {
    ...(bg == null || _dark(bg) ? _darkColors : _light),
    'accent': c('General', 'AccentColor') ?? c('Colors:View', 'DecorationFocus') ?? c('Colors:Selection', 'BackgroundNormal') ?? '#3daee9',
    'background': ?bg,
    'foreground': ?c('Colors:Window', 'ForegroundNormal'),
    'selection': ?c('Colors:Selection', 'BackgroundNormal'),
    'muted': ?c('Colors:Window', 'ForegroundInactive'),
    'red': ?c('Colors:View', 'ForegroundNegative'),
    'yellow': ?c('Colors:View', 'ForegroundNeutral'),
    'green': ?c('Colors:View', 'ForegroundPositive'),
  };
}
