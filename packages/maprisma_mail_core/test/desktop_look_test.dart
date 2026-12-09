import 'dart:io';

import 'package:maprisma_core_kit/desktop.dart';
import 'package:maprisma_core_kit/process.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:test/test.dart';

/// The desktop's look on COSMIC (v1 and v2 theme schemas), Plasma and Hyprland, and which
/// desktop it is when XDG_CURRENT_DESKTOP is missing. Never the real session.
void main() {
  test('desktop from XDG_CURRENT_DESKTOP, else the session, else other', () {
    expect(detectDesktop({'XDG_CURRENT_DESKTOP': 'COSMIC'}), DesktopId.cosmic);
    expect(detectDesktop({'XDG_CURRENT_DESKTOP': 'KDE'}), DesktopId.kde);
    expect(detectDesktop({'XDG_CURRENT_DESKTOP': 'Hyprland'}), DesktopId.hyprland);
    expect(detectDesktop({'XDG_CURRENT_DESKTOP': 'GNOME'}), DesktopId.other);
    // A named desktop is trusted over the other hints.
    expect(detectDesktop({'XDG_CURRENT_DESKTOP': 'GNOME', 'HYPRLAND_INSTANCE_SIGNATURE': 'x'}), DesktopId.other);
    expect(detectDesktop({'XDG_SESSION_DESKTOP': 'KDE'}), DesktopId.kde);
    expect(detectDesktop({'DESKTOP_SESSION': '/usr/share/wayland-sessions/plasma'}), DesktopId.kde);
    expect(detectDesktop({'XDG_SESSION_DESKTOP': 'COSMIC'}), DesktopId.cosmic);
    // the signature counts only with its socket (a stale one stays in systemd's environment)
    expect(detectDesktop({'XDG_CURRENT_DESKTOP': '', 'HYPRLAND_INSTANCE_SIGNATURE': 'abc'}), DesktopId.other);
    final runtime = Directory.systemTemp.createTempSync('mail-rt');
    addTearDown(() => runtime.deleteSync(recursive: true));
    final live = {'XDG_CURRENT_DESKTOP': '', 'HYPRLAND_INSTANCE_SIGNATURE': 'abc', 'XDG_RUNTIME_DIR': runtime.path};
    expect(detectDesktop(live), DesktopId.other);
    File('${runtime.path}/hypr/abc/.socket.sock').createSync(recursive: true);
    expect(detectDesktop(live), DesktopId.hyprland);
    expect(detectDesktop({...live, 'XDG_CURRENT_DESKTOP': 'KDE'}), DesktopId.kde);
    expect(detectDesktop({'KDE_FULL_SESSION': 'true'}), DesktopId.kde);
    expect(detectDesktop({'DESKTOP_SESSION': 'gnome'}), DesktopId.other);
    expect(detectDesktop({}), DesktopId.other);
    expect(detectDesktop({'MAPRISMA_MAIL_DESKTOP': 'kde', 'XDG_CURRENT_DESKTOP': 'COSMIC'}, 'MAPRISMA_MAIL_DESKTOP'), DesktopId.kde);
  });

  group('COSMIC theme', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('mail-look'));
    tearDown(() => home.deleteSync(recursive: true));

    LookPaths paths() => LookPaths(config: '${home.path}/.config', cosmicSystem: '${home.path}/system');
    void write(String path, String text) => File('${home.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
    const dark = '.config/cosmic/com.system76.CosmicTheme.Dark';
    const radii = '(\n    radius_0: (0.0, 0.0, 0.0, 0.0),\n    radius_s: (14.0, 14.0, 14.0, 14.0),\n)';

    test('the user theme in v2 wins over an empty v1 and the system defaults', () {
      write('system/com.system76.CosmicTheme.Dark/v1/accent', '(base: (red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0))');
      Directory('${home.path}/$dark/v1').createSync(recursive: true);
      write('$dark/v2/accent', '(base: (red: 0.302, green: 0.839, blue: 0.784, alpha: 1.0))');
      write('$dark/v2/background', '(base: (red: 0.102, green: 0.133, blue: 0.204, alpha: 1.0), on: (red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))');
      write('$dark/v2/corner_radii', radii);
      write('.config/cosmic/com.system76.CosmicTheme.Mode/v1/is_dark', 'true');
      final look = desktopLook(desktop: DesktopId.cosmic, paths: paths());
      expect(look['desktop'], 'cosmic');
      expect((look['colors'] as Map)['accent'], '#4dd6c8');
      expect((look['colors'] as Map)['background'], '#1a2234');
      expect(look['rounding'], 14);
      expect(look['is_dark'], isTrue);
    });

    test('v2 as COSMIC 1.0 writes it: colours as "#RRGGBBAA" strings', () {
      Directory('${home.path}/$dark/v1').createSync(recursive: true);
      write('$dark/v2/accent', '(\n    base: "#4DD6C8FF",\n    hover: "#4FBFB8FF",\n    on: "#000000FF",\n)');
      write('$dark/v2/background', '(\n    base: "#1A2234FF",\n    component: (\n        base: "#2D3649FF",\n        on: "#FFFFFFFF",\n    ),\n    on: "#CDD6EEFF",\n)');
      write('$dark/v2/success', '(\n    base: "#5EDB8CFF",\n)');
      write('$dark/v2/corner_radii', radii);
      write('.config/cosmic/com.system76.CosmicTheme.Mode/v1/is_dark', 'true');
      final colors = desktopLook(desktop: DesktopId.cosmic, paths: paths())['colors'] as Map;
      expect(colors['accent'], '#4dd6c8');
      expect(colors['background'], '#1a2234');
      expect(colors['foreground'], '#cdd6ee');
      expect(colors['green'], '#5edb8c');
      expect(ronColor('"#4DD6C880"'), '#4dd6c8');
      expect(ronColor('"#4DD6"'), isNull);
    });

    test('an older COSMIC with v1 only still reads', () {
      write('$dark/v1/accent', '(base: (red: 1.0, green: 0.5, blue: 0.0, alpha: 1.0))');
      final look = desktopLook(desktop: DesktopId.cosmic, paths: paths());
      expect((look['colors'] as Map)['accent'], '#ff8000');
      expect(look['rounding'], 8);
    });
  });

  group('fonts', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('mail-fonts'));
    tearDown(() => home.deleteSync(recursive: true));
    void write(String path, String text) => File('${home.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
    LookPaths paths() => LookPaths(config: '${home.path}/.config', cosmicSystem: '${home.path}/system');

    test('COSMIC: CosmicTk\'s interface and monospace families (v2 first)', () {
      expect(desktopLook(desktop: DesktopId.cosmic, paths: paths())['fonts'], isEmpty);
      const tk = '.config/cosmic/com.system76.CosmicTk';
      write('$tk/v1/interface_font', '(\n    family: "Open Sans",\n    weight: Normal,\n)');
      write('$tk/v1/monospace_font', '(\n    family: "Hack",\n    weight: Normal,\n)');
      expect(desktopLook(desktop: DesktopId.cosmic, paths: paths())['fonts'], {'ui': 'Open Sans', 'mono': 'Hack'});
      write('$tk/v2/interface_font', '(family: "Inter")');
      expect(desktopFonts(desktop: DesktopId.cosmic, paths: paths()), {'ui': 'Inter', 'mono': 'Hack'});
    });

    test('KDE: kdeglobals\' font and fixed, the first field', () {
      expect(desktopFonts(desktop: DesktopId.kde, paths: paths()), isEmpty);
      write('.config/kdeglobals', '[General]\nfixed=Hack,10,-1,5,400,0,0,0,0,0\nfont=Noto Sans,10,-1,5,400,0,0,0,0,0\n');
      expect(desktopFonts(desktop: DesktopId.kde, paths: paths()), {'ui': 'Noto Sans', 'mono': 'Hack'});
      write('.config/kdeglobals', '[General]\nfont= ,10\nfixed=${'x' * 101}\n');
      expect(desktopFonts(desktop: DesktopId.kde, paths: paths()), isEmpty);
    });

    test('Hyprland and other: gsettings without the size, asked at most every 30 s', () async {
      final asked = <List<String>>[];
      final gsettings = FakeProcessRunner()
        ..onProgram('gsettings', (FakeProcessCall call) {
          final args = call.argv.sublist(1);
          asked.add(args);
          final out = switch (args.last) { 'font-name' => "'Noto Sans  10'\n", 'monospace-font-name' => "'Hack, 10.5'\n", _ => null };
          return out == null ? const RunOutput(exitCode: 1) : RunOutput(exitCode: 0, stdout: out);
        });

      var now = DateTime(2030);
      final gtk = GtkFonts(processRunner: gsettings, clock: () => now);
      expect(await readDesktopFonts(desktop: DesktopId.hyprland, paths: paths(), gtk: gtk), {'ui': 'Noto Sans', 'mono': 'Hack'});
      now = now.add(const Duration(seconds: 10));
      await readDesktopFonts(desktop: DesktopId.other, paths: paths(), gtk: gtk);
      expect(asked, hasLength(2));
      expect(asked.first, ['get', 'org.gnome.desktop.interface', 'font-name']);
      // without gsettings: none
      final emptyGtk = GtkFonts(processRunner: FakeProcessRunner(), clock: () => now.add(const Duration(minutes: 1)));
      expect(await readDesktopFonts(desktop: DesktopId.other, paths: paths(), gtk: emptyGtk), isEmpty);
      expect(pangoFamily('JetBrains Mono Nerd Font 12'), 'JetBrains Mono Nerd Font');
      expect(pangoFamily('Hack'), 'Hack');
    });
  });
}
