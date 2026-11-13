#!/usr/bin/env python3
"""A small local IMAP + SMTP server for Maprisma Mail's tests (no root, no network).

It speaks just enough IMAP4rev1 (STARTTLS, LOGIN, LIST with SPECIAL-USE, SELECT/EXAMINE,
STATUS, UID SEARCH/FETCH/STORE/COPY/MOVE/EXPUNGE, APPEND, IDLE, ID, NOOP) and ESMTP
(STARTTLS, AUTH PLAIN/LOGIN, MAIL/RCPT/DATA) for omamail's native client.

omamail refuses plaintext in release builds; on loopback a port other than 993/465 is
upgraded with STARTTLS and `insecure: true` accepts this server's self-signed certificate.

    fake_mail_server.py --dir <work dir> [--user u --password p --seed]

prints one JSON line `{"imap": port, "smtp": port}` when ready. Mail sent through SMTP lands in
<dir>/outgoing/<n>.eml, and in INBOX when the recipient is the server's own user. SIGTERM ends it.
"""
import argparse
import base64
import email.utils
import json
import os
import re
import select
import signal
import socket
import ssl
import subprocess
import sys
import threading
import time

LOCK = threading.RLock()
CHANGED = threading.Condition(LOCK)


class Store:
    SPECIAL = {"Sent": "\\Sent", "Drafts": "\\Drafts", "Archive": "\\Archive",
               "Trash": "\\Trash", "Spam": "\\Junk"}

    def __init__(self):
        self.folders = {}
        for name in ["INBOX", "Sent", "Drafts", "Archive", "Trash", "Spam"]:
            self.folders[name] = {"uidvalidity": 1700000000 + len(self.folders), "uidnext": 1, "messages": []}

    def add(self, folder, raw, flags=(), date=None):
        with LOCK:
            box = self.folders[folder]
            uid = box["uidnext"]
            box["uidnext"] += 1
            box["messages"].append({"uid": uid, "flags": set(flags), "raw": raw,
                                    "date": date if date is not None else time.time()})
            CHANGED.notify_all()
            return uid

    def find(self, name):
        for key in self.folders:
            if key.upper() == name.upper():
                return key
        return None


def tokenize(data):
    """IMAP command arguments: atoms, "quoted", {n} literals (already inlined as bytes), (lists)."""
    out, stack, i = [], [], 0
    cur = out
    while i < len(data):
        c = data[i:i + 1]
        if c == b" ":
            i += 1
        elif c == b"(":
            stack.append(cur)
            new = []
            cur.append(new)
            cur = new
            i += 1
        elif c == b")":
            cur = stack.pop() if stack else out
            i += 1
        elif c == b'"':
            j, buf = i + 1, bytearray()
            while j < len(data) and data[j:j + 1] != b'"':
                if data[j:j + 1] == b"\\":
                    j += 1
                buf += data[j:j + 1]
                j += 1
            cur.append(bytes(buf).decode("utf-8", "replace"))
            i = j + 1
        elif c == b"\x00":  # literal marker inserted by the reader: \x00<len>\x00<bytes>
            j = data.index(b"\x00", i + 1)
            n = int(data[i + 1:j])
            cur.append(data[j + 1:j + 1 + n])
            i = j + 1 + n
        else:
            j = i
            depth = 0
            while j < len(data):
                ch = data[j:j + 1]
                if ch == b"[":
                    depth += 1
                elif ch == b"]":
                    depth -= 1
                elif depth == 0 and ch in b" ()":
                    break
                j += 1
            cur.append(data[i:j].decode("utf-8", "replace"))
            i = j
    return out


def seqset(text, maximum):
    result = set()
    for part in str(text).split(","):
        if ":" in part:
            a, b = part.split(":", 1)
            a = maximum if a == "*" else int(a)
            b = maximum if b == "*" else int(b)
            lo, hi = min(a, b), max(a, b)
            result.update(range(lo, hi + 1))
        else:
            result.add(maximum if part == "*" else int(part))
    return result


def header_block(raw):
    end = raw.find(b"\r\n\r\n")
    return raw[:end + 4] if end >= 0 else raw + b"\r\n"


def header_fields(raw, names, negate=False):
    lines = header_block(raw).split(b"\r\n")
    out, keep = [], False
    wanted = {n.upper() for n in names}
    for line in lines:
        if not line:
            continue
        if line[:1] in (b" ", b"\t"):
            if keep:
                out.append(line)
            continue
        name = line.split(b":", 1)[0].decode("latin1").strip().upper()
        keep = (name in wanted) != negate
        if keep:
            out.append(line)
    return b"\r\n".join(out) + b"\r\n\r\n"


def header_value(raw, name):
    for field in header_fields(raw, [name]).split(b"\r\n"):
        if b":" in field:
            return field.split(b":", 1)[1].decode("utf-8", "replace").strip()
    return ""


class SocketReader:
    """Lines and exact reads from a socket with an explicit buffer. Waiting for input is a
    readiness poll (`ready`), never a socket timeout: a timed-out `socket.makefile()` reader
    is broken for good ("cannot read from timed out object"), so IDLE could not sit quietly."""

    def __init__(self, conn):
        self.conn, self.buf = conn, bytearray()

    def _fill(self):
        chunk = self.conn.recv(65536)
        if not chunk:
            return False
        self.buf += chunk
        return True

    def readline(self, limit=1 << 20):
        while True:
            i = self.buf.find(b"\n")
            if i >= 0 or len(self.buf) >= limit:
                end = min(i + 1 if i >= 0 else limit, limit)
                line = bytes(self.buf[:end])
                del self.buf[:end]
                return line
            if not self._fill():
                line = bytes(self.buf)
                self.buf.clear()
                return line

    def read(self, n):
        while len(self.buf) < n and self._fill():
            pass
        data = bytes(self.buf[:n])
        del self.buf[:n]
        return data

    def ready(self, timeout):
        """Input is waiting (buffered, decrypted but unread, or on the socket)."""
        if self.buf or (isinstance(self.conn, ssl.SSLSocket) and self.conn.pending()):
            return True
        readable, _, _ = select.select([self.conn], [], [], timeout)
        return bool(readable)


class Session:
    def __init__(self, server, conn):
        self.server, self.conn = server, conn
        self.file = SocketReader(conn)
        self.selected = None
        self.readonly = False
        self.authed = False

    def send(self, data):
        if isinstance(data, str):
            data = data.encode()
        self.conn.sendall(data)

    def readline(self):
        line = self.file.readline(1 << 20)
        if not line:
            raise EOFError
        return line

    def read_command(self):
        """One command with its literals inlined as \\x00<n>\\x00<bytes> markers."""
        line = self.readline()
        data = bytearray()
        while True:
            m = re.search(rb"\{(\d+)(\+?)\}\r\n$", line)
            if not m:
                data += line.rstrip(b"\r\n")
                return bytes(data)
            data += line[:m.start()]
            n = int(m.group(1))
            if not m.group(2):
                self.send("+ Ready for literal\r\n")
            literal = self.file.read(n)
            data += b"\x00" + str(n).encode() + b"\x00" + literal
            line = self.readline()

    def run(self):
        self.send("* OK [CAPABILITY IMAP4rev1 STARTTLS LOGINDISABLED] Maprisma fake IMAP ready\r\n")
        try:
            while True:
                data = self.read_command()
                parts = data.split(b" ", 2)
                tag = parts[0].decode()
                if len(parts) < 2:
                    self.send(f"{tag} BAD missing command\r\n")
                    continue
                cmd = parts[1].decode().upper()
                rest = parts[2] if len(parts) > 2 else b""
                if cmd == "UID":
                    sub = rest.split(b" ", 1)
                    cmd = "UID " + sub[0].decode().upper()
                    rest = sub[1] if len(sub) > 1 else b""
                try:
                    if not self.dispatch(tag, cmd, rest):
                        return
                except EOFError:
                    raise
                except Exception as error:  # noqa: BLE001 - a fake: report and go on
                    self.server.log(f"error {cmd}: {error!r}")
                    self.send(f"{tag} BAD {type(error).__name__}\r\n")
        except (EOFError, ConnectionError, ssl.SSLError, OSError):
            pass

    def caps(self):
        base = "IMAP4rev1 SPECIAL-USE MOVE UIDPLUS IDLE ID NAMESPACE"
        return base + (" AUTH=PLAIN" if self.tls else " STARTTLS LOGINDISABLED")

    @property
    def tls(self):
        return isinstance(self.conn, ssl.SSLSocket)

    def dispatch(self, tag, cmd, rest):
        args = tokenize(rest)
        store = self.server.store
        if cmd == "CAPABILITY":
            self.send(f"* CAPABILITY {self.caps()}\r\n{tag} OK done\r\n")
        elif cmd == "STARTTLS":
            self.send(f"{tag} OK Begin TLS\r\n")
            self.conn = self.server.context.wrap_socket(self.conn, server_side=True)
            self.file = SocketReader(self.conn)
        elif cmd == "NOOP" or cmd == "CHECK":
            self.untagged_updates()
            self.send(f"{tag} OK done\r\n")
        elif cmd == "ID":
            self.send(f'* ID ("name" "maprisma-fake")\r\n{tag} OK done\r\n')
        elif cmd == "LOGOUT":
            self.send(f"* BYE bye\r\n{tag} OK done\r\n")
            return False
        elif cmd == "LOGIN":
            if not self.tls:
                self.send(f"{tag} NO [PRIVACYREQUIRED] TLS first\r\n")
            elif len(args) >= 2 and str(args[0]) == self.server.user and str(args[1]) == self.server.password:
                self.authed = True
                self.server.log("login ok")
                self.send(f"{tag} OK [CAPABILITY {self.caps()}] logged in\r\n")
            else:
                self.server.log("login refused")
                self.send(f"{tag} NO [AUTHENTICATIONFAILED] invalid credentials\r\n")
        elif not self.authed:
            self.send(f"{tag} NO log in first\r\n")
        elif cmd == "NAMESPACE":
            self.send(f'* NAMESPACE (("" "/")) NIL NIL\r\n{tag} OK done\r\n')
        elif cmd == "ENABLE":
            self.send(f"* ENABLED\r\n{tag} OK done\r\n")
        elif cmd in ("LIST", "LSUB"):
            with LOCK:
                for name in store.folders:
                    flags = ["\\HasNoChildren"]
                    if name in Store.SPECIAL:
                        flags.append(Store.SPECIAL[name])
                    self.send(f'* {cmd} ({" ".join(flags)}) "/" "{name}"\r\n')
            self.send(f"{tag} OK done\r\n")
        elif cmd == "STATUS":
            name = store.find(str(args[0]))
            if name is None:
                self.send(f"{tag} NO no such mailbox\r\n")
                return True
            with LOCK:
                box = store.folders[name]
                items = []
                for item in args[1] if len(args) > 1 else []:
                    item = str(item).upper()
                    if item == "MESSAGES":
                        items.append(f"MESSAGES {len(box['messages'])}")
                    elif item == "UNSEEN":
                        items.append(f"UNSEEN {sum(1 for m in box['messages'] if '\\Seen' not in m['flags'])}")
                    elif item == "UIDNEXT":
                        items.append(f"UIDNEXT {box['uidnext']}")
                    elif item == "UIDVALIDITY":
                        items.append(f"UIDVALIDITY {box['uidvalidity']}")
                    elif item == "RECENT":
                        items.append("RECENT 0")
            self.send(f'* STATUS "{name}" ({" ".join(items)})\r\n{tag} OK done\r\n')
        elif cmd in ("SELECT", "EXAMINE"):
            name = store.find(str(args[0]))
            if name is None:
                self.send(f"{tag} NO no such mailbox\r\n")
                return True
            self.selected, self.readonly = name, cmd == "EXAMINE"
            with LOCK:
                box = store.folders[name]
                self.known = len(box["messages"])
                self.send("* FLAGS (\\Answered \\Flagged \\Deleted \\Seen \\Draft)\r\n"
                          f"* {len(box['messages'])} EXISTS\r\n* 0 RECENT\r\n"
                          f"* OK [UIDVALIDITY {box['uidvalidity']}] ok\r\n"
                          f"* OK [UIDNEXT {box['uidnext']}] ok\r\n")
            mode = "READ-ONLY" if self.readonly else "READ-WRITE"
            self.send(f"{tag} OK [{mode}] selected\r\n")
        elif cmd in ("CLOSE", "UNSELECT"):
            if cmd == "CLOSE" and self.selected and not self.readonly:
                self.expunge(None, quiet=True)
            self.selected = None
            self.send(f"{tag} OK done\r\n")
        elif cmd == "APPEND":
            name = store.find(str(args[0]))
            if name is None:
                self.send(f"{tag} NO [TRYCREATE] no such mailbox\r\n")
                return True
            flags, raw = [], None
            for a in args[1:]:
                if isinstance(a, list):
                    flags = [str(f) for f in a]
                elif isinstance(a, bytes):
                    raw = a
            uid = store.add(name, raw or b"", flags)
            self.send(f"{tag} OK [APPENDUID {store.folders[name]['uidvalidity']} {uid}] appended\r\n")
        elif cmd == "IDLE":
            self.idle(tag)
        elif self.selected is None:
            self.send(f"{tag} NO select a mailbox first\r\n")
        elif cmd in ("SEARCH", "UID SEARCH"):
            with LOCK:
                msgs = store.folders[self.selected]["messages"]
                hits = [(i + 1, m) for i, m in enumerate(msgs) if self.matches(m, i + 1, list(args), len(msgs))]
            numbers = [str(m["uid"] if cmd.startswith("UID") else n) for n, m in hits]
            self.send(f"* SEARCH {' '.join(numbers)}\r\n".replace("SEARCH \r\n", "SEARCH\r\n"))
            self.send(f"{tag} OK done\r\n")
        elif cmd in ("FETCH", "UID FETCH"):
            self.fetch(tag, cmd.startswith("UID"), args)
        elif cmd in ("STORE", "UID STORE"):
            self.store_flags(tag, cmd.startswith("UID"), args)
        elif cmd in ("COPY", "UID COPY", "MOVE", "UID MOVE"):
            self.copy(tag, cmd.startswith("UID"), cmd.endswith("MOVE"), args)
        elif cmd in ("EXPUNGE", "UID EXPUNGE"):
            self.expunge(str(args[0]) if cmd.startswith("UID") and args else None)
            self.send(f"{tag} OK expunged\r\n")
        else:
            self.send(f"{tag} BAD unknown command {cmd}\r\n")
        return True

    def untagged_updates(self):
        if self.selected is None:
            return
        with LOCK:
            count = len(self.server.store.folders[self.selected]["messages"])
        if count != getattr(self, "known", count):
            self.send(f"* {count} EXISTS\r\n")
            self.known = count

    def idle(self, tag):
        self.send("+ idling\r\n")
        while True:
            # Quiet for a while: tell what changed, and keep waiting (the session stays usable).
            if not self.file.ready(0.3):
                self.untagged_updates()
                continue
            if self.readline().strip().upper() == b"DONE":
                break
        self.send(f"{tag} OK idle done\r\n")

    def targets(self, uid_mode, setspec):
        msgs = self.server.store.folders[self.selected]["messages"]
        if uid_mode:
            top = max((m["uid"] for m in msgs), default=0)
            wanted = seqset(setspec, top)
            return [(i + 1, m) for i, m in enumerate(msgs) if m["uid"] in wanted]
        wanted = seqset(setspec, len(msgs))
        return [(i + 1, m) for i, m in enumerate(msgs) if i + 1 in wanted]

    def matches(self, m, n, keys, total):
        def take():
            return keys.pop(0)

        def one():
            key = take()
            if isinstance(key, list):
                sub = list(key)
                ok = True
                while sub:
                    ok = self.matches_one(m, n, sub, total) and ok
                return ok
            k = str(key).upper()
            if k == "NOT":
                return not one()
            if k == "OR":
                a = one()
                b = one()
                return a or b
            keys.insert(0, key)
            return self.matches_one(m, n, keys, total)

        ok = True
        while keys:
            ok = one() and ok
        return ok

    def matches_one(self, m, n, keys, total):
        key = keys.pop(0)
        if isinstance(key, list):
            return self.matches(m, n, list(key), total)
        k = str(key).upper()
        flags = m["flags"]
        simple = {"ALL": True, "SEEN": "\\Seen" in flags, "UNSEEN": "\\Seen" not in flags,
                  "FLAGGED": "\\Flagged" in flags, "UNFLAGGED": "\\Flagged" not in flags,
                  "DELETED": "\\Deleted" in flags, "UNDELETED": "\\Deleted" not in flags,
                  "ANSWERED": "\\Answered" in flags, "UNANSWERED": "\\Answered" not in flags,
                  "DRAFT": "\\Draft" in flags, "UNDRAFT": "\\Draft" not in flags,
                  "RECENT": False, "NEW": False, "OLD": True}
        if k in simple:
            return simple[k]
        if k == "NOT":
            return not self.matches_one(m, n, keys, total)
        if k == "OR":
            a = self.matches_one(m, n, keys, total)
            b = self.matches_one(m, n, keys, total)
            return a or b
        if k == "UID":
            msgs = self.server.store.folders[self.selected]["messages"]
            top = max((x["uid"] for x in msgs), default=0)
            return m["uid"] in seqset(keys.pop(0), top)
        if k in ("SUBJECT", "FROM", "TO", "CC", "BCC"):
            return str(keys.pop(0)).lower() in header_value(m["raw"], k).lower()
        if k == "HEADER":
            name = str(keys.pop(0))
            return str(keys.pop(0)).lower() in header_value(m["raw"], name).lower()
        if k in ("TEXT", "BODY"):
            return str(keys.pop(0)).lower().encode() in m["raw"].lower()
        if k in ("SINCE", "BEFORE", "ON", "SENTSINCE", "SENTBEFORE", "SENTON"):
            when = time.mktime(time.strptime(str(keys.pop(0)), "%d-%b-%Y"))
            day = m["date"] - (m["date"] % 86400)
            return {"SINCE": m["date"] >= when, "SENTSINCE": m["date"] >= when,
                    "BEFORE": m["date"] < when, "SENTBEFORE": m["date"] < when}.get(k, abs(day - when) < 86400)
        if k in ("LARGER", "SMALLER"):
            size = int(keys.pop(0))
            return len(m["raw"]) > size if k == "LARGER" else len(m["raw"]) < size
        if k == "KEYWORD":
            return str(keys.pop(0)) in flags
        if k == "UNKEYWORD":
            return str(keys.pop(0)) not in flags
        if re.fullmatch(r"[0-9*:,]+", k):
            return n in seqset(k, total)
        self.server.log(f"search key not understood: {k}")
        return True

    def fetch(self, tag, uid_mode, args):
        items = args[1] if len(args) > 1 else []
        if not isinstance(items, list):
            items = [items] + args[2:]
        names = []
        for item in items:
            if isinstance(item, list) and names:
                names[-1] = names[-1] + " (" + " ".join(str(x) for x in item) + ")"
            else:
                names.append(str(item))
        # "BODY.PEEK[HEADER.FIELDS" "(FROM ...)" "]" arrive split by the tokenizer: rejoin
        joined = " ".join(names)
        names = re.findall(r"BODY(?:\.PEEK)?\[[^\]]*\](?:<[\d.]+>)?|[A-Z0-9.]+(?:\[[^\]]*\])?", joined.upper())
        if uid_mode and "UID" not in names:
            names.insert(0, "UID")
        with LOCK:
            hits = self.targets(uid_mode, args[0])
            for n, m in hits:
                out = bytearray(f"* {n} FETCH (".encode())
                first = True
                for name in names:
                    piece = self.fetch_item(m, name)
                    if piece is None:
                        continue
                    if not first:
                        out += b" "
                    out += piece
                    first = False
                out += b")\r\n"
                self.send(bytes(out))
        self.send(f"{tag} OK fetched\r\n")

    def fetch_item(self, m, name):
        raw = m["raw"]
        if name == "UID":
            return f"UID {m['uid']}".encode()
        if name == "FLAGS":
            return f"FLAGS ({' '.join(sorted(m['flags']))})".encode()
        if name == "INTERNALDATE":
            stamp = time.strftime("%d-%b-%Y %H:%M:%S +0000", time.gmtime(m["date"]))
            return f'INTERNALDATE "{stamp}"'.encode()
        if name in ("RFC822.SIZE",):
            return f"RFC822.SIZE {len(raw)}".encode()
        if name in ("RFC822", "RFC822.HEADER", "RFC822.TEXT"):
            data = raw if name == "RFC822" else header_block(raw) if name == "RFC822.HEADER" else raw[len(header_block(raw)):]
            if name != "RFC822.HEADER" and not self.readonly:
                m["flags"].add("\\Seen")
            return f"{name} {{{len(data)}}}\r\n".encode() + data
        match = re.fullmatch(r"BODY(\.PEEK)?\[([^\]]*)\]", name)
        if match:
            section = match.group(2)
            if not match.group(1) and not self.readonly:
                m["flags"].add("\\Seen")
            if section == "":
                data = raw
            elif section == "HEADER":
                data = header_block(raw)
            elif section == "TEXT":
                data = raw[len(header_block(raw)):]
            elif section.startswith("HEADER.FIELDS"):
                fields = re.findall(r"[A-Z0-9-]+", section.split("(", 1)[1] if "(" in section else "")
                data = header_fields(raw, fields, negate=section.startswith("HEADER.FIELDS.NOT"))
            else:
                data = raw
            return f"BODY[{section}] {{{len(data)}}}\r\n".encode() + data
        if name == "ENVELOPE" or name == "BODYSTRUCTURE":
            return None
        return None

    def store_flags(self, tag, uid_mode, args):
        mode = str(args[1]).upper()
        flags = args[2] if isinstance(args[2], list) else [args[2]]
        flags = {str(f) for f in flags}
        with LOCK:
            for n, m in self.targets(uid_mode, args[0]):
                if mode.startswith("+"):
                    m["flags"] |= flags
                elif mode.startswith("-"):
                    m["flags"] -= flags
                else:
                    m["flags"] = set(flags)
                if not mode.endswith(".SILENT"):
                    self.send(f"* {n} FETCH (UID {m['uid']} FLAGS ({' '.join(sorted(m['flags']))}))\r\n")
            CHANGED.notify_all()
        self.send(f"{tag} OK stored\r\n")

    def copy(self, tag, uid_mode, move, args):
        store = self.server.store
        dest = store.find(str(args[1]))
        if dest is None:
            self.send(f"{tag} NO [TRYCREATE] no such mailbox\r\n")
            return
        with LOCK:
            hits = self.targets(uid_mode, args[0])
            pairs = []
            for _, m in hits:
                new = store.add(dest, m["raw"], m["flags"] - {"\\Deleted"}, m["date"])
                pairs.append((m["uid"], new))
            if move:
                box = store.folders[self.selected]["messages"]
                moved = {m["uid"] for _, m in hits}
                for i in range(len(box) - 1, -1, -1):
                    if box[i]["uid"] in moved:
                        self.send(f"* {i + 1} EXPUNGE\r\n")
                        del box[i]
                self.known = len(box)
        code = ""
        if pairs:
            code = (f"[COPYUID {store.folders[dest]['uidvalidity']} {','.join(str(a) for a, _ in pairs)} "
                    f"{','.join(str(b) for _, b in pairs)}] ")
        self.send(f"{tag} OK {code}done\r\n")

    def expunge(self, uidset, quiet=False):
        with LOCK:
            box = self.server.store.folders[self.selected]["messages"]
            top = max((m["uid"] for m in box), default=0)
            wanted = seqset(uidset, top) if uidset else None
            for i in range(len(box) - 1, -1, -1):
                m = box[i]
                if "\\Deleted" in m["flags"] and (wanted is None or m["uid"] in wanted):
                    if not quiet:
                        self.send(f"* {i + 1} EXPUNGE\r\n")
                    del box[i]
            self.known = len(box)
            CHANGED.notify_all()


class SmtpSession:
    def __init__(self, server, conn):
        self.server, self.conn = server, conn
        self.file = SocketReader(conn)
        self.authed = False

    def send(self, text):
        self.conn.sendall(text.encode())

    def readline(self):
        line = self.file.readline(1 << 20)
        if not line:
            raise EOFError
        return line.decode("utf-8", "replace").rstrip("\r\n")

    def run(self):
        self.send("220 localhost Maprisma fake ESMTP\r\n")
        sender, rcpts = None, []
        try:
            while True:
                line = self.readline()
                verb = line.split(" ", 1)[0].upper()
                arg = line[len(verb):].strip()
                tls = isinstance(self.conn, ssl.SSLSocket)
                if verb in ("EHLO", "HELO"):
                    ext = ["AUTH PLAIN LOGIN", "8BITMIME", "SMTPUTF8", "SIZE 52428800"] if tls else ["STARTTLS"]
                    self.send("250-localhost\r\n" + "".join(
                        f"250{'-' if i < len(ext) - 1 else ' '}{e}\r\n" for i, e in enumerate(ext)))
                elif verb == "STARTTLS":
                    self.send("220 go ahead\r\n")
                    self.conn = self.server.context.wrap_socket(self.conn, server_side=True)
                    self.file = SocketReader(self.conn)
                elif verb == "AUTH":
                    parts = arg.split(" ")
                    user = pw = None
                    if parts[0].upper() == "PLAIN":
                        blob = parts[1] if len(parts) > 1 else None
                        if blob is None:
                            self.send("334 \r\n")
                            blob = self.readline()
                        fields = base64.b64decode(blob).split(b"\0")
                        user, pw = fields[1].decode(), fields[2].decode()
                    elif parts[0].upper() == "LOGIN":
                        self.send("334 VXNlcm5hbWU6\r\n")
                        user = base64.b64decode(self.readline()).decode()
                        self.send("334 UGFzc3dvcmQ6\r\n")
                        pw = base64.b64decode(self.readline()).decode()
                    if tls and user == self.server.user and pw == self.server.password:
                        self.authed = True
                        self.send("235 2.7.0 authenticated\r\n")
                    else:
                        self.send("535 5.7.8 authentication failed\r\n")
                elif verb == "MAIL":
                    if not self.authed:
                        self.send("530 5.7.0 authentication required\r\n")
                        continue
                    sender, rcpts = re.search(r"<([^>]*)>", arg).group(1), []
                    self.send("250 ok\r\n")
                elif verb == "RCPT":
                    rcpts.append(re.search(r"<([^>]*)>", arg).group(1))
                    self.send("250 ok\r\n")
                elif verb == "DATA":
                    self.send("354 end with .\r\n")
                    lines = []
                    while True:
                        raw = self.file.readline(1 << 20)
                        if not raw:
                            raise EOFError
                        if raw in (b".\r\n", b".\n"):
                            break
                        lines.append(raw[1:] if raw.startswith(b"..") else raw)
                    data = b"".join(lines)
                    self.server.deliver(sender, rcpts, data)
                    self.send("250 2.0.0 queued\r\n")
                elif verb == "RSET":
                    sender, rcpts = None, []
                    self.send("250 ok\r\n")
                elif verb == "NOOP":
                    self.send("250 ok\r\n")
                elif verb == "QUIT":
                    self.send("221 bye\r\n")
                    return
                else:
                    self.send("502 not implemented\r\n")
        except (EOFError, ConnectionError, ssl.SSLError, OSError):
            pass


class Server:
    def __init__(self, workdir, user, password, address):
        self.dir, self.user, self.password, self.address = workdir, user, password, address
        self.store = Store()
        self.sent = 0
        os.makedirs(os.path.join(workdir, "outgoing"), exist_ok=True)
        cert, key = os.path.join(workdir, "cert.pem"), os.path.join(workdir, "key.pem")
        if not os.path.exists(cert):
            subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
                            "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
                            "-keyout", key, "-out", cert], check=True, capture_output=True)
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.load_cert_chain(cert, key)
        self.logfile = open(os.path.join(workdir, "server.log"), "a", buffering=1)

    def log(self, text):
        # Never the password: commands are not logged, only events.
        self.logfile.write(f"{time.strftime('%H:%M:%S')} {text}\n")

    def deliver(self, sender, rcpts, data):
        with LOCK:
            self.sent += 1
            number = self.sent  # once, under the lock: the .eml and its .json share it
        path = os.path.join(self.dir, "outgoing", f"{number}.eml")
        with open(path + ".tmp", "wb") as f:
            f.write(data)
        os.rename(path + ".tmp", path)
        with open(os.path.join(self.dir, "outgoing", f"{number}.json"), "w") as f:
            json.dump({"from": sender, "to": rcpts}, f)
        self.log(f"smtp delivered {len(data)} bytes to {len(rcpts)} recipients")
        if any(r.lower() == self.address.lower() for r in rcpts):
            self.store.add("INBOX", data.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n"))

    def serve(self, listener, kind):
        while True:
            conn, _ = listener.accept()
            session = Session(self, conn) if kind == "imap" else SmtpSession(self, conn)
            threading.Thread(target=session.run, daemon=True).start()


def message(subject, sender, to, body, *, msgid, date, html=None, reply_to=None, references=None):
    headers = [f"From: {sender}", f"To: {to}", f"Subject: {subject}", f"Message-ID: <{msgid}>",
               f"Date: {email.utils.formatdate(date)}", "MIME-Version: 1.0"]
    if references:
        headers += [f"In-Reply-To: <{references[-1]}>", "References: " + " ".join(f"<{r}>" for r in references)]
    if reply_to:
        headers.append(f"Reply-To: {reply_to}")
    if html is None:
        headers.append("Content-Type: text/plain; charset=utf-8")
        text = "\r\n".join(headers) + "\r\n\r\n" + body.replace("\n", "\r\n")
    else:
        b = "=-maprisma-boundary"
        headers.append(f'Content-Type: multipart/alternative; boundary="{b}"')
        text = ("\r\n".join(headers) + "\r\n\r\n"
                f"--{b}\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n{body}\r\n"
                f"--{b}\r\nContent-Type: text/html; charset=utf-8\r\n\r\n{html}\r\n--{b}--\r\n")
    return text.encode("utf-8")


def seed(store, address):
    now = time.time()
    rows = [
        ("Welcome to Maprisma Mail", "Ada Lovelace <ada@example.org>", "Hello!\n\nThis is the first test message.\n\nAda", None, None, 7200),
        ("Quarterly report", "Grace Hopper <grace@example.org>", "The report is attached in spirit.\n\nGrace",
         '<p>The <b>report</b> is ready.</p><p><img src="https://images.example.org/chart.png" alt="Chart"></p>'
         '<p><a href="https://example.org/report">Open the report</a></p>', None, 3600),
        ("Lunch on Friday?", "Linus <linus@example.org>", "Shall we have lunch on Friday?", None, None, 1800),
        ("Re: Lunch on Friday?", "Margaret Hamilton <margaret@example.org>", "Friday works for me.\n\n> Shall we have lunch on Friday?",
         None, ["lunch-1@example.org"], 900),
    ]
    for i, (subject, sender, body, html, refs, ago) in enumerate(rows):
        msgid = "lunch-1@example.org" if subject == "Lunch on Friday?" else f"seed-{i}@example.org"
        raw = message(subject, sender, address, body, msgid=msgid, date=now - ago, html=html, references=refs)
        store.add("INBOX", raw, [] if i else ["\\Seen"], now - ago)
    store.add("Sent", message("Notes", address, "ada@example.org", "My notes.", msgid="sent-1@example.org",
                              date=now - 86400), ["\\Seen"], now - 86400)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dir", required=True)
    parser.add_argument("--user", default="tester@example.test")
    parser.add_argument("--password", default="app-password-1234")
    parser.add_argument("--address", default=None)
    parser.add_argument("--seed", action="store_true")
    args = parser.parse_args()
    server = Server(args.dir, args.user, args.password, args.address or args.user)
    if args.seed:
        seed(server.store, args.address or args.user)
    ports = {}
    for kind in ("imap", "smtp"):
        listener = socket.socket()
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", 0))
        listener.listen(16)
        ports[kind] = listener.getsockname()[1]
        threading.Thread(target=server.serve, args=(listener, kind), daemon=True).start()
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    print(json.dumps(ports), flush=True)
    while True:
        time.sleep(3600)


if __name__ == "__main__":
    main()
