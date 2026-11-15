/// Finding an address's mail servers from the address alone, as Thunderbird does
/// (wiki.mozilla.org/Thunderbird:Autoconfiguration), in this order of trust:
///
/// 1. Maprisma Mail's own presets (accounts.dart), offline;
/// 2. the provider's own autoconfig: `https://autoconfig.<domain>/mail/config-v1.1.xml` and
///    `https://<domain>/.well-known/autoconfig/mail/config-v1.1.xml` (they get the address, as in
///    Thunderbird; the provider knows it anyway);
/// 3. Mozilla's ISPDB `https://autoconfig.thunderbird.net/v1.1/<domain>` (only the domain);
/// 4. the domain's MX servers: Google Workspace and Microsoft 365 are recognised by their MX
///    (then the Google or Microsoft sign-in is the way), else the ISPDB entry of the MX's domain
///    (a hosted domain at a known provider);
/// 5. RFC 6186 SRV records `_imaps._tcp`, `_imap._tcp`, `_submissions._tcp`, `_submission._tcp`.
///
/// Only HTTPS, no plain HTTP; only encrypted servers are offered (SSL/TLS or STARTTLS, never
/// "plain"); bounded answers and times. DNS goes to the system's resolver (/etc/resolv.conf)
/// over UDP, never to a public DNS-over-HTTPS service. Nothing is guessed: no answer = the user
/// types the servers.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'accounts.dart';

/// Where a finding came from (the setup page says so).
enum FoundBy { preset, provider, ispdb, mx, srv }

/// A provider that has its own sign-in (OAuth) rather than a password over IMAP.
enum SignInHint { none, google, microsoft }

/// The servers found for an address.
final class FoundServers {
  const FoundServers({
    required this.by,
    this.kind = AccountKind.imap,
    this.imapHost = '',
    this.imapPort = 993,
    this.imapStartTls = false,
    this.smtpHost = '',
    this.smtpPort = 465,
    this.smtpStartTls = false,
    this.username = '',
    this.jmapServer = '',
    this.providerName = '',
    this.hint = SignInHint.none,
    this.preset,
  });
  final FoundBy by;
  final AccountKind kind;
  final String imapHost, smtpHost, username, jmapServer, providerName;
  final int imapPort, smtpPort;
  final bool imapStartTls, smtpStartTls;
  final SignInHint hint;
  final AccountPreset? preset;

  /// Servers outside the address's own domain found through plain DNS (MX host or SRV): DNS is
  /// not authenticated, so the user confirms them before a password goes there.
  bool needsConfirm(String address) {
    if (by != FoundBy.srv && by != FoundBy.mx) return false;
    final d = domainOf(address);
    bool own(String h) => h == d || h.endsWith('.$d');
    return hint == SignInHint.none && !(own(imapHost) && own(smtpHost));
  }

  bool get hasServers => kind == AccountKind.jmap ? jmapServer.isNotEmpty : imapHost.isNotEmpty && smtpHost.isNotEmpty;
}

String domainOf(String address) {
  final at = address.lastIndexOf('@');
  return at < 0 ? '' : address.substring(at + 1).trim().toLowerCase().replaceFirst(RegExp(r'\.$'), '');
}

final _hostname = RegExp(r'^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$');
bool validHostname(String h) => _hostname.hasMatch(h.toLowerCase());

// --- config-v1.1.xml ------------------------------------------------------------------------

String _xmlText(String s) => s
    .replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&')
    .trim();

String? _tag(String block, String name) {
  final m = RegExp('<$name(?:\\s[^>]*)?>([\\s\\S]*?)</$name>', caseSensitive: false).firstMatch(block);
  return m == null ? null : _xmlText(m[1]!);
}

/// The username a template stands for (`%EMAILADDRESS%`, `%EMAILLOCALPART%`, `%EMAILDOMAIN%`).
String expandUsername(String template, String address) {
  final at = address.lastIndexOf('@');
  final local = at < 0 ? address : address.substring(0, at);
  return template
      .replaceAll('%EMAILADDRESS%', address)
      .replaceAll('%EMAILLOCALPART%', local)
      .replaceAll('%EMAILDOMAIN%', domainOf(address));
}

/// Whether omamail would talk to this server the way the config says: it picks STARTTLS by port
/// alone (IMAP 143, SMTP 25 and 587) and implicit TLS on every other port
/// (omamail src/providers/imap/mod.rs).
bool omamailTransportFits({required bool smtp, required int port, required bool startTls}) {
  final startTlsPort = smtp ? (port == 25 || port == 587) : port == 143;
  return startTls == startTlsPort;
}

/// The first usable encrypted IMAP and SMTP servers of a Thunderbird config file, or null.
/// Servers with `socketType` plain, OAuth-only authentication, or a bad hostname/port are
/// skipped.
FoundServers? parseAutoconfig(String xml, String address, FoundBy by) {
  if (!xml.contains('clientConfig')) return null;
  final provider = RegExp(r'<emailProvider[\s\S]*?</emailProvider>', caseSensitive: false).firstMatch(xml)?[0] ?? xml;
  final name = _tag(provider, 'displayName') ?? '';
  List<({String host, int port, bool startTls, String user})> all(String type, String element) {
    final out = <({String host, int port, bool startTls, String user})>[];
    for (final m in RegExp('<$element\\s+type="$type"[^>]*>([\\s\\S]*?)</$element>', caseSensitive: false).allMatches(provider)) {
      final b = m[1]!;
      final host = (_tag(b, 'hostname') ?? '').toLowerCase();
      final port = int.tryParse(_tag(b, 'port') ?? '') ?? 0;
      final socket = (_tag(b, 'socketType') ?? '').toUpperCase();
      final auths = RegExp(r'<authentication>([\s\S]*?)</authentication>', caseSensitive: false).allMatches(b).map((a) => _xmlText(a[1]!).toLowerCase()).toList();
      final passwordOk = auths.isEmpty || auths.any((a) => a.startsWith('password'));
      if (!validHostname(host.replaceAll('%emaildomain%', domainOf(address))) || port <= 0 || port > 65535) continue;
      if (socket != 'SSL' && socket != 'STARTTLS') continue;
      if (!passwordOk) continue;
      if (!omamailTransportFits(smtp: type == 'smtp', port: port, startTls: socket == 'STARTTLS')) continue;
      out.add((
        host: host.replaceAll('%emaildomain%', domainOf(address)),
        port: port,
        startTls: socket == 'STARTTLS',
        user: expandUsername(_tag(b, 'username') ?? '%EMAILADDRESS%', address),
      ));
    }
    return out;
  }

  // The first IMAP server and the first SMTP server with the same user name (exactly: omamail
  // uses one user name for both, and some servers tell case apart).
  ({String host, int port, bool startTls, String user})? imap, smtp;
  outer:
  for (final i in all('imap', 'incomingServer')) {
    for (final o in all('smtp', 'outgoingServer')) {
      if (i.user == o.user) {
        imap = i;
        smtp = o;
        break outer;
      }
    }
  }
  if (imap == null || smtp == null) return null;
  return FoundServers(
    by: by,
    imapHost: imap.host,
    imapPort: imap.port,
    imapStartTls: imap.startTls,
    smtpHost: smtp.host,
    smtpPort: smtp.port,
    smtpStartTls: smtp.startTls,
    username: imap.user,
    providerName: name,
  );
}

// --- DNS (MX, SRV) over UDP to the system resolver ------------------------------------------

/// The resolvers of /etc/resolv.conf (default systemd-resolved's stub).
List<InternetAddress> systemResolvers({String file = '/etc/resolv.conf'}) {
  final out = <InternetAddress>[];
  try {
    for (final line in File(file).readAsLinesSync()) {
      final m = RegExp(r'^\s*nameserver\s+(\S+)').firstMatch(line);
      final a = m == null ? null : InternetAddress.tryParse(m[1]!.split('%').first);
      if (a != null) out.add(a);
    }
  } on Object {
    // none readable
  }
  return out.isEmpty ? [InternetAddress('127.0.0.53')] : out;
}

Uint8List dnsQuery(int id, String name, int type) {
  final b = BytesBuilder();
  b.add([id >> 8, id & 255, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]);
  for (final label in name.split('.').where((l) => l.isNotEmpty)) {
    final bytes = utf8.encode(label);
    if (bytes.length > 63) throw ArgumentError.value(name, 'name');
    b.addByte(bytes.length);
    b.add(bytes);
  }
  b.add([0, type >> 8, type & 255, 0, 1]);
  return b.takeBytes();
}

/// (name, end offset) at [at], following compression pointers (bounded).
(String, int)? _readName(Uint8List m, int at) {
  final labels = <String>[];
  var pos = at, end = -1, jumps = 0;
  while (true) {
    if (pos >= m.length) return null;
    final len = m[pos];
    if (len == 0) {
      pos++;
      break;
    }
    if (len & 0xc0 == 0xc0) {
      if (pos + 1 >= m.length || ++jumps > 20) return null;
      if (end < 0) end = pos + 2;
      pos = ((len & 0x3f) << 8) | m[pos + 1];
      continue;
    }
    if (pos + 1 + len > m.length) return null;
    labels.add(latin1.decode(m.sublist(pos + 1, pos + 1 + len)));
    pos += 1 + len;
  }
  return (labels.join('.').toLowerCase(), end < 0 ? pos : end);
}

/// The answers of a DNS response to query [id] of [type]: MX as (preference, host), SRV as
/// (priority, weight, port, target) packed into a record; null when malformed or not ours.
/// A response must echo exactly our question ([name], [type], class IN), be a response (QR), not
/// truncated, and only records owned by [name] (or by a CNAME target of it, in order) of class IN
/// count; names inside a record must end within its RDATA.
List<List<Object>>? parseDnsAnswer(Uint8List m, int id, int type, {String? name}) {
  if (m.length < 12 || (m[0] << 8 | m[1]) != id || m[2] & 0x80 == 0) return null;
  if (m[2] & 0x02 != 0) return null; // truncated: not trusted
  if (m[3] & 0x0f != 0) return const []; // NXDOMAIN, SERVFAIL, …: no records
  final qd = m[4] << 8 | m[5], an = m[6] << 8 | m[7];
  if (qd != 1) return null;
  var pos = 12;
  final q = _readName(m, pos);
  if (q == null || q.$2 + 4 > m.length) return null;
  pos = q.$2;
  final qtype = m[pos] << 8 | m[pos + 1], qclass = m[pos + 2] << 8 | m[pos + 3];
  final asked = (name ?? q.$1).toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  if (q.$1 != asked || qtype != type || qclass != 1) return null;
  pos += 4;
  final owners = {asked};
  final out = <List<Object>>[];
  for (var i = 0; i < an && i < 64; i++) {
    final n = _readName(m, pos);
    if (n == null || n.$2 + 10 > m.length) return null;
    pos = n.$2;
    final t = m[pos] << 8 | m[pos + 1];
    final cls = m[pos + 2] << 8 | m[pos + 3];
    final rdlen = m[pos + 8] << 8 | m[pos + 9];
    final rd = pos + 10;
    if (rd + rdlen > m.length) return null;
    final ours = cls == 1 && owners.contains(n.$1);
    if (ours && t == 5) {
      final target = _readName(m, rd);
      if (target != null && target.$2 <= rd + rdlen) owners.add(target.$1);
    } else if (ours && t == type && type == 15 && rdlen >= 3) {
      final host = _readName(m, rd + 2);
      if (host != null && host.$2 <= rd + rdlen) out.add([m[rd] << 8 | m[rd + 1], host.$1]);
    } else if (ours && t == type && type == 33 && rdlen >= 7) {
      final target = _readName(m, rd + 6);
      if (target != null && target.$2 <= rd + rdlen) out.add([m[rd] << 8 | m[rd + 1], m[rd + 2] << 8 | m[rd + 3], m[rd + 4] << 8 | m[rd + 5], target.$1]);
    }
    pos = rd + rdlen;
  }
  return out;
}

typedef DnsLookup = Future<List<List<Object>>> Function(String name, int type);

/// One question to the system resolver (the first that answers), [timeout] each.
Future<List<List<Object>>> systemDns(String name, int type, {Duration timeout = const Duration(seconds: 3)}) async {
  final random = Random.secure();
  for (final server in systemResolvers()) {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(server.type == InternetAddressType.IPv6 ? InternetAddress.anyIPv6 : InternetAddress.anyIPv4, 0);
      final id = random.nextInt(65536);
      socket.send(dnsQuery(id, name, type), server, 53);
      final answer = Completer<List<List<Object>>?>();
      socket.listen((e) {
        if (e != RawSocketEvent.read || answer.isCompleted) return;
        final d = socket!.receive();
        if (d == null || d.address != server || d.port != 53) return;
        final parsed = parseDnsAnswer(d.data, id, type, name: name);
        if (parsed != null) answer.complete(parsed);
      });
      final r = await answer.future.timeout(timeout, onTimeout: () => null);
      if (r != null) return r;
    } on Object {
      continue;
    } finally {
      socket?.close();
    }
  }
  return const [];
}

// --- HTTPS ----------------------------------------------------------------------------------

typedef HttpsGet = Future<String?> Function(Uri url);

/// GET over HTTPS only (redirects only to HTTPS, at most 3), at most 256 KiB, [timeout].
Future<String?> httpsGet(Uri url, {Duration timeout = const Duration(seconds: 6)}) async {
  if (url.scheme != 'https') return null;
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..userAgent = 'Maprisma Mail';
  try {
    var target = url;
    for (var hop = 0; hop < 4; hop++) {
      final req = await client.getUrl(target).timeout(timeout);
      req.followRedirects = false;
      final res = await req.close().timeout(timeout);
      if (res.isRedirect) {
        final loc = res.headers.value(HttpHeaders.locationHeader);
        await res.drain<void>();
        final next = loc == null ? null : target.resolve(loc);
        if (next == null || next.scheme != 'https') return null;
        target = next;
        continue;
      }
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(timeout)) {
        bytes.add(chunk);
        if (bytes.length > 256 * 1024) return null;
      }
      return utf8.decode(bytes.takeBytes(), allowMalformed: true);
    }
    return null;
  } on Object {
    return null;
  } finally {
    client.close(force: true);
  }
}

// --- the lookup -----------------------------------------------------------------------------

const _googleMx = ['google.com', 'googlemail.com'];
const _microsoftMx = ['outlook.com', 'protection.outlook.com', 'hotmail.com'];

bool _under(String host, String domain) => host == domain || host.endsWith('.$domain');

/// The registrable-looking base of a host (the last two labels; three for co.uk-style).
String baseDomain(String host) {
  final parts = host.split('.');
  if (parts.length <= 2) return host;
  final two = parts.sublist(parts.length - 2).join('.');
  return RegExp(r'^(co|com|net|org|ac|gov)\.[a-z]{2}$').hasMatch(two) && parts.length >= 3 ? parts.sublist(parts.length - 3).join('.') : two;
}

/// Finds [address]'s servers; null when nothing was found (then the user types them).
Future<FoundServers?> findServers(String address, {HttpsGet? get, DnsLookup? dns, Duration overall = const Duration(seconds: 15)}) async {
  final domain = domainOf(address);
  if (!validHostname(domain)) return null;
  final preset = presetForAddress(address);
  if (preset != null) {
    return FoundServers(
      by: FoundBy.preset,
      kind: preset.kind,
      imapHost: preset.imapHost,
      imapPort: preset.imapPort,
      smtpHost: preset.smtpHost,
      smtpPort: preset.smtpPort,
      jmapServer: preset.jmapServer,
      username: address,
      providerName: preset.name,
      preset: preset,
    );
  }
  final fetch = get ?? httpsGet;
  final lookup = dns ?? systemDns;
  final email = Uri.encodeQueryComponent(address);
  Future<FoundServers?> config(String url, FoundBy by) async {
    final text = await fetch(Uri.parse(url));
    return text == null ? null : parseAutoconfig(text, address, by);
  }

  Future<FoundServers?> work() async {
    // The provider's own files and the ISPDB at once (Thunderbird does the same).
    final own1 = config('https://autoconfig.$domain/mail/config-v1.1.xml?emailaddress=$email', FoundBy.provider);
    final own2 = config('https://$domain/.well-known/autoconfig/mail/config-v1.1.xml?emailaddress=$email', FoundBy.provider);
    final ispdb = config('https://autoconfig.thunderbird.net/v1.1/$domain', FoundBy.ispdb);
    final mx = lookup(domain, 15);
    final own = await own1 ?? await own2;
    if (own != null) return own;
    final db = await ispdb;
    if (db != null) return db;
    final mxHosts = [for (final r in [...await mx]..sort((a, b) => (a[0] as int).compareTo(b[0] as int))) r[1] as String];
    if (mxHosts.isNotEmpty) {
      final first = mxHosts.first;
      if (_googleMx.any((d) => _under(first, d))) return FoundServers(by: FoundBy.mx, hint: SignInHint.google, providerName: 'Google Workspace', username: address);
      if (_microsoftMx.any((d) => _under(first, d))) return FoundServers(by: FoundBy.mx, hint: SignInHint.microsoft, providerName: 'Microsoft 365', username: address);
      final base = baseDomain(first);
      if (base != domain && validHostname(base)) {
        final hosted = await config('https://autoconfig.thunderbird.net/v1.1/$base', FoundBy.mx);
        if (hosted != null) return hosted;
      }
    }
    // RFC 6186 SRV: implicit TLS first, then STARTTLS.
    Future<List<Object>?> srv(String service) async {
      final records = (await lookup('$service._tcp.$domain', 33)).where((r) => r[3] != '' && r[3] != '.').toList()
        ..sort((a, b) => (a[0] as int).compareTo(b[0] as int));
      return records.firstOrNull;
    }

    final imaps = await srv('_imaps'), imap = imaps == null ? await srv('_imap') : null;
    final subs = await srv('_submissions'), sub = subs == null ? await srv('_submission') : null;
    final i = imaps ?? imap, s = subs ?? sub;
    if (i != null &&
        s != null &&
        validHostname(i[3] as String) &&
        validHostname(s[3] as String) &&
        omamailTransportFits(smtp: false, port: i[2] as int, startTls: imaps == null) &&
        omamailTransportFits(smtp: true, port: s[2] as int, startTls: subs == null)) {
      return FoundServers(
        by: FoundBy.srv,
        imapHost: i[3] as String,
        imapPort: i[2] as int,
        imapStartTls: imaps == null,
        smtpHost: s[3] as String,
        smtpPort: s[2] as int,
        smtpStartTls: subs == null,
        username: address,
      );
    }
    return null;
  }

  return work().timeout(overall, onTimeout: () => null);
}
