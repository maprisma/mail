import 'dart:io';

import 'package:maprisma_mail_core/src/desktop_look.dart';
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
    expect(detectDesktop({'XDG_CURRENT_DESKTOP': '', 'HYPRLAND_INSTANCE_SIGNATURE': 'abc'}), DesktopId.hyprland);
    expect(detectDesktop({'KDE_FULL_SESSION': 'true'}), DesktopId.kde);
    expect(detectDesktop({'DESKTOP_SESSION': 'gnome'}), DesktopId.other);
    expect(detectDesktop({}), DesktopId.other);
    expect(detectDesktop({'MAPRISMA_MAIL_DESKTOP': 'kde', 'XDG_CURRENT_DESKTOP': 'COSMIC'}), DesktopId.kde);
  });

  group('COSMIC theme', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('mail-look'));
    tearDown(() => home.deleteSync(recursive: true));

    LookContext ctx() => LookContext(
          environment: {'XDG_CURRENT_DESKTOP': 'COSMIC', 'HOME': home.path},
          home: home.path,
          run: (_) async => null,
          cosmicSystem: '${home.path}/system',
        );
    void write(String path, String text) => File('${home.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
    const dark = '.config/cosmic/com.system76.CosmicTheme.Dark';
    const radii = '(\n    radius_0: (0.0, 0.0, 0.0, 0.0),\n    radius_s: (14.0, 14.0, 14.0, 14.0),\n)';

    test('the user theme in v2 wins over an empty v1 and the system defaults', () async {
      write('system/com.system76.CosmicTheme.Dark/v1/accent', '(base: (red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0))');
      Directory('${home.path}/$dark/v1').createSync(recursive: true);
      write('$dark/v2/accent', '(base: (red: 0.302, green: 0.839, blue: 0.784, alpha: 1.0))');
      write('$dark/v2/background', '(base: (red: 0.102, green: 0.133, blue: 0.204, alpha: 1.0), on: (red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))');
      write('$dark/v2/corner_radii', radii);
      write('.config/cosmic/com.system76.CosmicTheme.Mode/v1/is_dark', 'true');
      final look = await desktopLook(ctx());
      expect(look['desktop'], 'cosmic');
      expect((look['colors'] as Map)['accent'], '#4dd6c8');
      expect((look['colors'] as Map)['background'], '#1a2234');
      expect(look['rounding'], 14);
      expect(look['is_dark'], isTrue);
    });

    test('an older COSMIC with v1 only still reads', () async {
      write('$dark/v1/accent', '(base: (red: 1.0, green: 0.5, blue: 0.0, alpha: 1.0))');
      final look = await desktopLook(ctx());
      expect((look['colors'] as Map)['accent'], '#ff8000');
      expect(look['rounding'], 8);
    });
  });
}
