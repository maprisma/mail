import 'dart:typed_data';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:test/test.dart';

const ispdbXml = '''<?xml version="1.0"?>
<clientConfig version="1.1">
  <emailProvider id="example.net">
    <domain>example.net</domain>
    <displayName>Example &amp; Co Mail</displayName>
    <incomingServer type="pop3"><hostname>pop.example.net</hostname><port>995</port><socketType>SSL</socketType></incomingServer>
    <incomingServer type="imap">
      <hostname>imap.example.net</hostname><port>143</port><socketType>plain</socketType>
      <username>%EMAILADDRESS%</username><authentication>password-cleartext</authentication>
    </incomingServer>
    <incomingServer type="imap">
      <hostname>imap.example.net</hostname><port>993</port><socketType>SSL</socketType>
      <username>%EMAILLOCALPART%</username><authentication>password-cleartext</authentication>
    </incomingServer>
    <outgoingServer type="smtp">
      <hostname>smtp.example.net</hostname><port>587</port><socketType>STARTTLS</socketType>
      <username>%EMAILLOCALPART%</username><authentication>password-cleartext</authentication>
    </outgoingServer>
  </emailProvider>
</clientConfig>''';

Uint8List mxAnswer(int id, String q, List<(int, String)> records) {
  final b = BytesBuilder();
  b.add([id >> 8, id & 255, 0x81, 0x80, 0, 1, 0, records.length, 0, 0, 0, 0]);
  void name(String n) {
    for (final l in n.split('.')) {
      b.addByte(l.length);
      b.add(l.codeUnits);
    }
    b.addByte(0);
  }

  name(q);
  b.add([0, 15, 0, 1]);
  for (final (pref, host) in records) {
    b.add([0xc0, 12, 0, 15, 0, 1, 0, 0, 1, 0]);
    final rd = BytesBuilder()..add([pref >> 8, pref & 255]);
    for (final l in host.split('.')) {
      rd.addByte(l.length);
      rd.add(l.codeUnits);
    }
    rd.addByte(0);
    final bytes = rd.takeBytes();
    b.add([bytes.length >> 8, bytes.length & 255]);
    b.add(bytes);
  }
  return b.takeBytes();
}

void main() {
  test('Thunderbird config: plain and POP skipped, usernames expanded, entities decoded', () {
    final f = parseAutoconfig(ispdbXml, 'ada@example.net', FoundBy.ispdb)!;
    expect(f.imapHost, 'imap.example.net');
    expect(f.imapPort, 993);
    expect(f.username, 'ada');
    expect(f.smtpPort, 587);
    expect(f.smtpStartTls, isTrue);
    expect(f.providerName, 'Example & Co Mail');
  });

  test('Codex review: different IMAP and SMTP user names are refused (omamail has one)', () {
    final two = ispdbXml.replaceFirst('<username>%EMAILLOCALPART%</username><authentication>password-cleartext</authentication>\n    </outgoingServer>', '<username>%EMAILADDRESS%</username><authentication>password-cleartext</authentication>\n    </outgoingServer>');
    expect(two, isNot(ispdbXml));
    expect(parseAutoconfig(two, 'ada@example.net', FoundBy.ispdb), isNull);
  });

  test('Codex review: DNS answers must echo our question and own their records', () {
    final good = mxAnswer(7, 'example.org', [(10, 'mx.example.org')]);
    expect(parseDnsAnswer(good, 7, 15, name: 'example.org'), [[10, 'mx.example.org']]);
    expect(parseDnsAnswer(good, 7, 15, name: 'other.org'), isNull, reason: 'another question');
    expect(parseDnsAnswer(good, 7, 33, name: 'example.org'), isNull, reason: 'another type');
    final truncated = Uint8List.fromList(good)..[2] |= 0x02;
    expect(parseDnsAnswer(truncated, 7, 15, name: 'example.org'), isNull);
    final chaos = Uint8List.fromList(good);
    final rr = chaos.length - 18 - 12; // rdata: pref 2 + name 16; before it name ptr, type, class, ttl, rdlen
    chaos[rr + 4] = 0; chaos[rr + 5] = 3; // class CH
    expect(parseDnsAnswer(chaos, 7, 15, name: 'example.org'), isEmpty);
    expect(const FoundServers(by: FoundBy.srv, imapHost: 'mail.evil.example', smtpHost: 'mail.evil.example').needsConfirm('a@srv.example'), isTrue);
    expect(const FoundServers(by: FoundBy.srv, imapHost: 'mail.srv.example', smtpHost: 'smtp.srv.example').needsConfirm('a@srv.example'), isFalse);
  });

  test('Codex round 2: user names compared exactly; a later SMTP entry with the same user is taken', () {
    final caseDiff = ispdbXml.replaceFirst('%EMAILLOCALPART%</username><authentication>password-cleartext</authentication>\n    </outgoingServer>', 'ADA</username><authentication>password-cleartext</authentication>\n    </outgoingServer>');
    expect(parseAutoconfig(caseDiff, 'ada@example.net', FoundBy.ispdb), isNull);
    final twoSmtp = ispdbXml.replaceFirst('<outgoingServer type="smtp">', '<outgoingServer type="smtp"><hostname>first.example.net</hostname><port>465</port><socketType>SSL</socketType><username>%EMAILADDRESS%</username></outgoingServer>\n    <outgoingServer type="smtp">');
    final f = parseAutoconfig(twoSmtp, 'ada@example.net', FoundBy.ispdb)!;
    expect(f.smtpHost, 'smtp.example.net');
  });

  test('servers omamail would talk to the wrong way are refused', () {
    final odd = ispdbXml.replaceAll('<port>587</port><socketType>STARTTLS', '<port>2525</port><socketType>STARTTLS');
    expect(parseAutoconfig(odd, 'ada@example.net', FoundBy.ispdb), isNull);
    expect(omamailTransportFits(smtp: false, port: 993, startTls: false), isTrue);
    expect(omamailTransportFits(smtp: true, port: 465, startTls: true), isFalse);
  });

  test('presets first, offline', () async {
    final f = await findServers('x@gmail.com', get: (_) async => fail('no network'), dns: (_, _) async => fail('no dns'));
    expect(f!.by, FoundBy.preset);
    expect(f.imapHost, 'imap.gmail.com');
  });

  test('the provider\'s own file wins over the ISPDB; the ISPDB gets only the domain', () async {
    final asked = <Uri>[];
    final f = await findServers('ada@example.net', get: (u) async {
      asked.add(u);
      if (u.host == 'autoconfig.example.net') return ispdbXml.replaceAll('imap.example.net', 'own.example.net');
      if (u.host == 'autoconfig.thunderbird.net') return ispdbXml;
      return null;
    }, dns: (_, _) async => const []);
    expect(f!.by, FoundBy.provider);
    expect(f.imapHost, 'own.example.net');
    final ispdb = asked.firstWhere((u) => u.host == 'autoconfig.thunderbird.net');
    expect(ispdb.toString(), 'https://autoconfig.thunderbird.net/v1.1/example.net');
    expect(asked.every((u) => u.scheme == 'https'), isTrue);
  });

  test('MX: Google Workspace and Microsoft 365 point to their sign-in; a hosted domain uses its host\'s entry', () async {
    Future<FoundServers?> withMx(String host, {String? hostedXml}) => findServers('ada@company.example',
        get: (u) async => u.host == 'autoconfig.thunderbird.net' && u.path.endsWith('/hoster.example') ? hostedXml : null,
        dns: (name, type) async => type == 15 ? [[10, host]] : const []);
    expect((await withMx('aspmx.l.google.com'))!.hint, SignInHint.google);
    expect((await withMx('company-example.mail.protection.outlook.com'))!.hint, SignInHint.microsoft);
    final hosted = await withMx('mx01.hoster.example', hostedXml: ispdbXml);
    expect(hosted!.by, FoundBy.mx);
    expect(hosted.imapHost, 'imap.example.net');
  });

  test('SRV records (RFC 6186)', () async {
    final f = await findServers('ada@srv.example', get: (_) async => null, dns: (name, type) async => switch (name) {
          '_imaps._tcp.srv.example' => [[0, 1, 993, 'mail.srv.example']],
          '_submission._tcp.srv.example' => [[0, 1, 587, 'mail.srv.example']],
          _ => const [],
        });
    expect(f!.by, FoundBy.srv);
    expect(f.smtpStartTls, isTrue);
    expect(f.imapPort, 993);
  });

  test('nothing found: null, never a guess; bad domains refused', () async {
    expect(await findServers('ada@nowhere.example', get: (_) async => null, dns: (_, _) async => const []), isNull);
    expect(await findServers('ada@-bad-.example', get: (_) async => fail('x'), dns: (_, _) async => fail('x')), isNull);
  });

  test('DNS messages: a query and an MX answer with name compression', () {
    final q = dnsQuery(0x1234, 'example.org', 15);
    expect(q.sublist(0, 2), [0x12, 0x34]);
    final a = parseDnsAnswer(mxAnswer(0x1234, 'example.org', [(10, 'mx1.example.org'), (20, 'mx2.example.org')]), 0x1234, 15)!;
    expect(a, [[10, 'mx1.example.org'], [20, 'mx2.example.org']]);
    expect(parseDnsAnswer(mxAnswer(0x9999, 'example.org', const []), 0x1234, 15), isNull, reason: 'another query\'s id');
    expect(baseDomain('mx01.mail.hoster.co.uk'), 'hoster.co.uk');
  });
}
