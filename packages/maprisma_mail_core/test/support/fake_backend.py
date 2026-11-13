#!/usr/bin/env python3
"""A stand-in for `omamail serve` in the supervisor tests: answers system.info (API from
FAKE_API, default 7), echo, a chunked reply, and `crash` (exits 3). Counts its starts in
FAKE_STARTS (a file) so a test can tell a restart happened."""
import json, os, sys
starts = os.environ.get("FAKE_STARTS")
if starts:
    with open(starts, "a") as f:
        f.write(f"{os.getpid()}\n")
sys.stderr.write("fake backend starting\n"); sys.stderr.flush()
api = int(os.environ.get("FAKE_API", "7"))
if os.environ.get("FAKE_DIE_AT_START") == "1":
    sys.exit(2)
for line in sys.stdin:
    req = json.loads(line)
    rid, method = req.get("id"), req.get("method")
    if method == "system.info":
        out = {"jsonrpc": "2.0", "id": rid, "result": {"name": "omamail", "version": "0.11.0", "protocol": 1, "apiVersion": api, "methods": []}}
    elif method == "echo":
        out = {"jsonrpc": "2.0", "id": rid, "result": req.get("params")}
    elif method == "big":
        text = json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"text": "合成 📨" * 40000}}, ensure_ascii=False)
        size = 30000
        parts = [text[i:i + size] for i in range(0, len(text), size)]
        for i, p in enumerate(parts):
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "method": "transport.chunk", "params": {"transfer": "1", "index": i, "total": len(parts), "size": len(text.encode("utf-16-le")) // 2, "data": p}}) + "\n")
        sys.stdout.flush()
        continue
    elif method == "garble":
        # a broken frame; the process stays alive
        sys.stdout.write("this is not json\n"); sys.stdout.flush()
        continue
    elif method == "noisy":
        # a long diagnostic without a newline
        n = int((req.get("params") or {}).get("bytes", 1000000))
        for _ in range(n // 65536 + 1):
            sys.stderr.write("x" * 65536)
        sys.stderr.flush()
        out = {"jsonrpc": "2.0", "id": rid, "result": {"ok": True}}
    elif method == "crash":
        sys.exit(3)
    elif method == "system.quit":
        print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"quitting": True}}), flush=True)
        break
    else:
        out = {"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "Method not found"}}
    print(json.dumps(out), flush=True)
