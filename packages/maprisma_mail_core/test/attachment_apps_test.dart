import 'dart:convert';
import 'dart:io';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('attachmentTypeKey', () {
    test('normalizes specific MIME types and strips parameters', () {
      expect(attachmentTypeKey('invoice.pdf', 'Application/PDF; name="invoice.pdf"'), 'application/pdf');
      expect(attachmentTypeKey('photo.png', 'image/png'), 'image/png');
    });

    test('falls back to filename extension when MIME is empty or octet-stream', () {
      expect(attachmentTypeKey('invoice.PDF', ''), 'application/pdf');
      expect(attachmentTypeKey('bill.pdf', 'application/octet-stream'), 'application/pdf');
      expect(attachmentTypeKey('sheet.xlsx', 'binary/octet-stream'), 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
      expect(attachmentTypeKey('drawing.dwg', 'application/octet-stream'), '.dwg');
      expect(attachmentTypeKey('README', ''), 'application/octet-stream');
    });
  });

  group('expandDesktopExec', () {
    test('expands %f/%F, %u/%U, strips non-file codes, and handles quotes', () {
      expect(expandDesktopExec('pdfraft %f', '/tmp/a b.pdf'), ['pdfraft', '/tmp/a b.pdf']);
      expect(
        expandDesktopExec('flatpak run --file-forwarding org.gimp.GIMP @@u %U @@', '/tmp/a b.pdf'),
        ['flatpak', 'run', '--file-forwarding', 'org.gimp.GIMP', '@@u', 'file:///tmp/a%20b.pdf', '@@'],
      );
      expect(expandDesktopExec('okular --title %c %i %u', '/tmp/doc.pdf'), ['okular', '--title', 'file:///tmp/doc.pdf']);
      expect(expandDesktopExec('"/opt/My Apps/pdfraft" --view', '/tmp/doc.pdf'), ['/opt/My Apps/pdfraft', '--view', '/tmp/doc.pdf']);
      expect(expandDesktopExec('pdfraft', '/tmp/doc.pdf'), ['pdfraft', '/tmp/doc.pdf']);
      expect(expandDesktopExec('viewer --ratio=100%% %f', '/tmp/doc.pdf'), ['viewer', '--ratio=100%', '/tmp/doc.pdf']);
    });
  });

  group('discoverDesktopApps', () {
    test('discovers desktop entries, respects priority override, skips hidden/NoDisplay, and matches MIME types', () async {
      final dir = Directory.systemTemp.createTempSync('mail-apps-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final userDir = Directory(p.join(dir.path, 'user'))..createSync();
      final sysDir = Directory(p.join(dir.path, 'sys'))..createSync();

      File(p.join(sysDir.path, 'org.gimp.GIMP.desktop')).writeAsStringSync('''
[Desktop Entry]
Type=Application
Name=GIMP
Exec=gimp %U
MimeType=image/png;application/pdf;
''');
      File(p.join(sysDir.path, 'pdfraft.desktop')).writeAsStringSync('''
[Desktop Entry]
Type=Application
Name=PDFraft System
Exec=pdfraft-sys %f
MimeType=application/pdf;
''');
      File(p.join(userDir.path, 'pdfraft.desktop')).writeAsStringSync('''
[Desktop Entry]
Type=Application
Name=PDFraft
Exec=pdfraft %f
MimeType=application/pdf;
''');
      File(p.join(sysDir.path, 'hidden.desktop')).writeAsStringSync('''
[Desktop Entry]
Type=Application
Name=Hidden App
Exec=hidden %f
NoDisplay=true
''');
      File(p.join(sysDir.path, 'viewer.desktop')).writeAsStringSync('''
[Desktop Entry]
Type=Application
Name=Image Viewer
Exec=imv %f
MimeType=image/*;
''');

      final apps = await discoverDesktopApps(directories: [userDir.path, sysDir.path]);
      expect(apps.map((a) => a.name).toList(), ['GIMP', 'Image Viewer', 'PDFraft']);
      final pdfraft = apps.firstWhere((a) => a.id == 'pdfraft.desktop');
      expect(pdfraft.exec, 'pdfraft %f');
      expect(pdfraft.matchesType('application/pdf'), isTrue);
      expect(pdfraft.matchesType('image/png'), isFalse);

      final viewer = apps.firstWhere((a) => a.id == 'viewer.desktop');
      expect(viewer.matchesType('image/png'), isTrue);
      expect(viewer.matchesType('application/pdf'), isFalse);
    });

    test('discovers executable AppImages, skips appimagetool and non-executable files, and resolves bare names', () async {
      final dir = Directory.systemTemp.createTempSync('mail-appimage-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final aiDir = Directory(p.join(dir.path, 'Applications'))..createSync();

      final pdfcraft = File(p.join(aiDir.path, 'pdfcraft-0.23.2-linux-x86_64.AppImage'))..writeAsStringSync('#!/bin/sh\n');
      final tool = File(p.join(aiDir.path, 'appimagetool-1.9.1-x86_64.AppImage'))..writeAsStringSync('#!/bin/sh\n');
      final notExec = File(p.join(aiDir.path, 'other-1.0.AppImage'))..writeAsStringSync('data');
      Process.runSync('chmod', ['+x', pdfcraft.path, tool.path]);
      Process.runSync('chmod', ['-x', notExec.path]);

      expect(appImageDisplayName('pdfcraft-0.23.2-linux-x86_64.AppImage'), 'pdfcraft');
      expect(appImageDisplayName('TaskManagerOG-1.1.1-x86_64.AppImage'), 'TaskManagerOG');

      final apps = await discoverDesktopApps(directories: const [], appImageDirs: [aiDir.path]);
      expect(apps, hasLength(1));
      expect(apps.single.name, 'pdfcraft');
      expect(apps.single.exec, pdfcraft.path);
      expect(apps.single.matchesType('application/pdf'), isTrue);

      final resolved = resolveAttachmentExecutable(
        'pdfcraft',
        environment: const {'PATH': ''},
        appImageDirs: [aiDir.path],
      );
      expect(resolved, pdfcraft.path);

      final cleaned = cleanLaunchEnvironment({
        'HOME': '/home/uwe',
        'PATH': '/usr/bin',
        'APPIMAGE': '/tmp/mail.AppImage',
        'APPDIR': '/tmp/.mount_mail',
        'ARGV0': 'maprisma-mail',
        'OWD': '/home/uwe',
        'LD_LIBRARY_PATH': '/tmp/.mount_mail/usr/lib:/usr/lib',
      });
      expect(cleaned.containsKey('APPIMAGE'), isFalse);
      expect(cleaned.containsKey('APPDIR'), isFalse);
      expect(cleaned['LD_LIBRARY_PATH'], '/usr/lib');
      expect(cleaned['PATH'], '/home/uwe/.local/bin:/usr/bin');
    });
  });

  group('SettingsStore attachment_apps', () {
    test('persists valid attachment_apps and rejects invalid values', () {
      final dir = Directory.systemTemp.createTempSync('mail-settings-apps-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = SettingsStore(p.join(dir.path, 'settings.json'));

      const pdfraft = AttachmentApp(id: 'pdfraft.desktop', name: 'PDFraft', exec: 'pdfraft %f');
      store.set('attachment_apps', attachmentAppsToSettings({'application/pdf': pdfraft}));

      final loaded = attachmentAppsFromSettings(store.read());
      expect(loaded['application/pdf'], pdfraft);

      expect(
        () => store.set('attachment_apps', {'application/pdf': {'name': '', 'exec': 'pdfraft'}}),
        throwsArgumentError,
      );
      expect(
        () => store.set('attachment_apps', {'application/pdf': {'name': 'Bad\nName', 'exec': 'pdfraft'}}),
        throwsArgumentError,
      );
    });
  });

  group('MailController attachment associations', () {
    test('uses saved association for openAttachment and allows one-off override with openAttachmentWith', () async {
      final fake = demoBackend();
      fake.folders['imap:me@example.org']!['inbox']!.insert(
        0,
        FakeMessage(
          id: '9:INBOX',
          subject: 'Invoice',
          fromName: 'Shop',
          fromEmail: 'shop@example.org',
          body: 'Attached.',
          files: {'invoice.pdf': utf8.encode('%PDF-1.7 bill')},
        ),
      );

      final externalOpened = <String>[];
      final appOpened = <(String, AttachmentApp)>[];
      AttachmentApp? savedPdfApp;

      final c = MailController(
        api: MailApi(fake),
        notifications: fake.notifications,
        openExternal: (path) async => externalOpened.add(path),
        openWithApp: (path, app) async => appOpened.add((path, app)),
        attachmentAppFor: (type) => type == 'application/pdf' ? savedPdfApp : null,
      );
      addTearDown(c.dispose);
      await c.start();
      await c.open('9:INBOX');
      final pdf = c.reader!.attachments.single;

      // Without a saved association, falls back to openExternal (xdg-open).
      await c.openAttachment(pdf);
      expect(externalOpened, hasLength(1));
      expect(appOpened, isEmpty);

      // With a saved association, uses openWithApp.
      const pdfraft = AttachmentApp(id: 'pdfraft.desktop', name: 'PDFraft', exec: 'pdfraft %f');
      savedPdfApp = pdfraft;
      await c.openAttachment(pdf);
      expect(appOpened, hasLength(1));
      expect(appOpened.single.$2, pdfraft);

      // Explicit system default bypasses the saved association for this one open.
      await c.openAttachmentWith(pdf, null);
      expect(externalOpened, hasLength(2));
    });
  });
}
