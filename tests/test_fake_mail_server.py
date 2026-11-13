#!/usr/bin/env python3
"""Tests of the test fixture itself (tests/fake_mail_server.py):

- IMAP IDLE survives quiet periods (it waits by readiness polls, not socket timeouts) and
  still reports new mail and answers DONE and later commands;
- concurrent SMTP deliveries keep each message's <n>.eml and <n>.json together.

    python3 -I tests/test_fake_mail_server.py
"""
import json
import os
import smtplib
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True  # no __pycache__ in the repository
sys.path.insert(0, HERE)
import fake_mail_server  # noqa: E402

USER, PASSWORD = "tester@example.test", "app-password-1234"


def client_context():
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    return context


class Imap:
    def __init__(self, port):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        self.buf = b""
        self.line()  # greeting

    def line(self):
        while b"\r\n" not in self.buf:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise EOFError("server closed the connection")
            self.buf += chunk
        line, self.buf = self.buf.split(b"\r\n", 1)
        return line.decode()

    def send(self, text):
        self.sock.sendall(text.encode() + b"\r\n")

    def command(self, tag, text):
        self.send(f"{tag} {text}")
        lines = []
        while True:
            line = self.line()
            lines.append(line)
            if line.startswith(f"{tag} "):
                return lines

    def starttls(self):
        assert self.command("s", "STARTTLS")[-1].startswith("s OK")
        self.sock = client_context().wrap_socket(self.sock)
        self.buf = b""


class FakeServerTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="fake-mail-")
        self.proc = subprocess.Popen([sys.executable, "-I", os.path.join(HERE, "fake_mail_server.py"), "--dir", self.dir, "--seed"],
                                     stdout=subprocess.PIPE, text=True)
        self.ports = json.loads(self.proc.stdout.readline())

    def tearDown(self):
        self.proc.terminate()
        self.proc.wait(5)
        self.proc.stdout.close()
        subprocess.run(["rm", "-rf", self.dir], check=False)

    def test_idle_survives_quiet_periods(self):
        imap = Imap(self.ports["imap"])
        imap.starttls()
        self.assertTrue(imap.command("a", f"LOGIN {USER} {PASSWORD}")[-1].startswith("a OK"))
        self.assertTrue(imap.command("b", "SELECT INBOX")[-1].startswith("b OK"))
        imap.send("c IDLE")
        self.assertTrue(imap.line().startswith("+"))
        time.sleep(1.2)  # several quiet polls
        with smtplib.SMTP("127.0.0.1", self.ports["smtp"], timeout=10) as smtp:
            smtp.starttls(context=client_context())
            smtp.login(USER, PASSWORD)
            smtp.sendmail("ada@example.org", [USER], b"Subject: New\r\n\r\nhello\r\n")
        self.assertEqual(imap.line(), "* 5 EXISTS", "a quiet IDLE still tells about new mail")
        time.sleep(0.8)
        imap.send("DONE")
        self.assertTrue(imap.line().startswith("c OK"))
        self.assertTrue(imap.command("d", "NOOP")[-1].startswith("d OK"), "the session goes on after IDLE")

    def test_concurrent_deliveries_keep_eml_and_json_together(self):
        workdir = tempfile.mkdtemp(prefix="fake-mail-deliver-")
        try:
            server = fake_mail_server.Server(workdir, USER, PASSWORD, USER)
            rename = os.rename
            first = threading.Event()
            entered = threading.Event()

            def slow_rename(src, dst):
                # The first delivery stalls between its .eml and its .json; the second overtakes.
                if not entered.is_set():
                    entered.set()
                    first.wait(5)
                rename(src, dst)

            fake_mail_server.os.rename = slow_rename
            try:
                a = threading.Thread(target=server.deliver, args=("x@example.org", ["a@example.org"], b"Subject: A\r\n\r\na\r\n"))
                a.start()
                entered.wait(5)
                b = threading.Thread(target=server.deliver, args=("x@example.org", ["b@example.org"], b"Subject: B\r\n\r\nb\r\n"))
                b.start()
                b.join(5)
                first.set()
                a.join(5)
            finally:
                fake_mail_server.os.rename = rename
            out = os.path.join(workdir, "outgoing")
            for n in (1, 2):
                with open(os.path.join(out, f"{n}.eml"), "rb") as f:
                    subject = f.read().split(b"\r\n", 1)[0].decode()
                with open(os.path.join(out, f"{n}.json")) as f:
                    meta = json.load(f)
                letter = subject.split(": ")[1].lower()
                self.assertEqual(meta["to"], [f"{letter}@example.org"], f"{n}.json belongs to {n}.eml")
        finally:
            subprocess.run(["rm", "-rf", workdir], check=False)


if __name__ == "__main__":
    unittest.main(verbosity=2)
