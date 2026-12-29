"""Exercise the JavaScript language server over stdio, with real CLI checks."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
URI = "file:///tmp/幽霊.ph"
SERVER = ROOT / "editors/vscode/server.js"


class Editor:
    def __init__(self, compiler, abi="lp64"):
        self.proc = subprocess.Popen(["node", SERVER, "--stdio", f"--compiler={compiler}", f"--abi={abi}"],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.timeout = threading.Timer(20, self.proc.kill)
        self.timeout.start()
        self.counter = 0

    def __enter__(self):
        return self

    def start(self):
        caps = self.request("initialize", {"processId": None, "rootUri": None, "capabilities": {}})["capabilities"]
        assert caps["textDocumentSync"]["change"] == 1
        assert caps["semanticTokensProvider"]["full"]
        self.send("initialized", {})

    def __exit__(self, typ, *_):
        try:
            if not typ:
                self.request("shutdown", None)
                self.send("exit", None)
                assert self.proc.wait(timeout=5) == 0
        finally:
            self.timeout.cancel()
            if self.proc.poll() is None:
                self.proc.kill()
                self.proc.wait()
            self.proc.stdin.close()
            self.proc.stdout.close()

    def send(self, method, params, **kwargs):
        message = {"jsonrpc": "2.0", "method": method, "params": params, **kwargs}
        body = json.dumps(message, ensure_ascii=False).encode()
        self.proc.stdin.write(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
        self.proc.stdin.flush()

    def receive(self):
        stream = self.proc.stdout
        header = stream.readline()
        assert header.startswith(b"Content-Length:"), header
        length = int(header.split(b":")[1])
        assert stream.readline() == b"\r\n"
        return json.loads(stream.read(length))

    def request(self, method, params):
        self.counter += 1
        self.send(method, params, id=str(self.counter))
        reply = self.receive()
        assert reply.get("id") == str(self.counter) and "result" in reply, reply
        return reply["result"]

    def query(self, action, line=0, char=0, uri=URI):
        return self.request("textDocument/" + action, {"textDocument": {"uri": uri},
                            "position": {"line": line, "character": char}})

    def edit(self, text, version, uri=URI, opening=False):
        doc = {"uri": uri, "version": version}
        if opening:
            doc.update(languageId="phantasm", text=text)
            self.send("textDocument/didOpen", {"textDocument": doc})
        else:
            self.send("textDocument/didChange", {"textDocument": doc, "contentChanges": [{"text": text}]})

    def diagnostics(self, version, uri=URI):
        reply = self.receive()
        assert reply.get("method") == "textDocument/publishDiagnostics", reply
        params = reply["params"]
        assert (params["uri"], params.get("version")) == (uri, version), reply
        return params["diagnostics"]


def exercise(compiler):
    text = (ROOT/"examples/qos-virt.ph").read_text()
    lines = text.splitlines()
    row = next(i for i, line in enumerate(lines) if "Uart.lsr" in line)
    col = lines[row].index("lsr")
    with Editor(compiler) as s:
        s.start()
        s.edit(text, 1, opening=True)
        assert s.diagnostics(1) == []
        assert "offset 5 (read-only)" in s.query("hover", row, col)["contents"]["value"]
        assert s.query("definition", row, col)["range"]["start"] == {"line": 2, "character": lines[2].index("lsr")}
        assert {"Uart.lsr", "uart_read", "con0", "greet"} <= {x["name"] for x in s.query("documentSymbol")}
        assert s.query("semanticTokens/full")["data"]
        for i, line in enumerate(lines):
            if "bne" in line and ".bad" in line:
                assert s.query("definition", i, line.index("bad"))["range"]["start"]["line"] == lines.index(".bad:", i)
        assert s.query("hover", 0, 12) is None and s.query("hover", 7, 14) is None
        s.edit(text.replace("Uart.lsr", "Uart.ier"), 2)
        err, = s.diagnostics(2)
        assert "write-only" in err["message"] and err["range"]["start"]["line"] == row
        s.edit(text.replace("Uart.lsr", "Uart."), 3)
        assert s.diagnostics(3)
        assert {item["label"] for item in s.query("completion", row, col)} == {"lsr", "ier", "lcr", "data"}
        s.edit(text.replace("lsr: u8 @5", "lsr: u8 @7"), 4)
        s.edit(text, 3)
        assert s.diagnostics(4) == []
        assert "offset 7" in s.query("hover", row, col)["contents"]["value"]
        call = next(i for i, line in enumerate(lines) if "uart_store sb lcr" in line)
        preview = s.query("hover", call, 3)["contents"]["value"]
        assert "inclusive-bytes=12" in preview and "exclusive-bytes=12" in preview
        assert "memory=MMIO:sb:write1" in preview and "sb a1, 3(t0)" in preview
        assert "sb a1, 0(t0)" not in preview
        assert s.query("definition", call, 3)["range"]["start"]["line"] == lines.index("uart_store : macro Store Ident Reg Reg")
        assert {i["label"] for i in s.query("completion", call, lines[call].index("sb"))} == {"sb", "sh", "sw", "sd"}
        # Report both the expansion and the template location.
        s.edit(text.replace("uart_store sb lcr", "uart_store sb lsr"), 5)
        err, template = s.diagnostics(5)
        assert template["range"]["start"]["line"] == next(i for i, line in enumerate(lines) if "mmio 'op" in line)
        assert "read-only" in template["message"]
        assert "read-only" in err["message"] and "in uart_store" in err["message"]
        assert err["range"]["start"]["line"] == next(i for i, line in enumerate(lines) if "uart_store sb lcr" in line)
        # The outer invocation, nested invocation and instruction must all
        # point to the same rejected expansion. No stale successful preview.
        nested = "\n".join(["inner : macro Reg", "inner 'r =", "  addi 'r <- t5, 1",
                            "outer : macro Reg", "outer 'r =", "  inner 'r",
                            "section text", "f : entry () -> ()", "f:", "  outer t1", "  pseudo ret"])
        s.edit(nested, 6)
        assert [d["range"]["start"]["line"] for d in s.diagnostics(6)] == [9, 5, 2]
        assert "inclusive-bytes" not in s.query("hover", 9, 3)["contents"]["value"]
        s.edit(nested.replace("t5", "zero"), 7)
        assert not s.diagnostics(7)
        assert "exclusive-bytes=0" in s.query("hover", 9, 3)["contents"]["value"]
        assert "addi t1, zero, 1" in s.query("hover", 5, 3)["contents"]["value"]
        other = "untitled:another.ph"
        s.edit("section text\nf : none -> none\nf =\n\tpseudo call greet\n\tpseudo ret\n", 1, other, True)
        err, = s.diagnostics(1, other)
        assert "unknown routine" in err["message"] and err["range"]["start"]["character"] == 1
        assert s.query("definition", 3, 13, other) is None
        s.send("textDocument/didClose", {"textDocument": {"uri": URI}})
        assert s.diagnostics(None) == []
        assert s.query("hover", row, col) is None
        s.send("unknown/request", {}, id=999)
        assert s.receive()["error"]["code"] == -32601
    print("LP64: checks, navigation, highlighting, scopes, versions, close and shutdown passed")


def profiles(compiler):
    for abi, sample in [("ilp32", "examples/hello32.ph"), ("fpr-raw-321", "test/interop/bridge.ph")]:
        with Editor(compiler, abi) as s:
            s.start()
            s.edit((ROOT/sample).read_text(), 1, opening=True)
            assert s.diagnostics(1) == []
            assert ("ld" in {item["label"] for item in s.query("completion")}) == (abi != "ilp32")
            s.edit("section text\nf : none -> none\nf =\n\t💡\n", 2)
            err, = s.diagnostics(2)
            assert err["range"] == {"start": {"line": 3, "character": 1}, "end": {"line": 3, "character": 3}}
        print(abi, "profile and UTF-16 ranges passed")


def scheduling():
    text = "section text\nf : none -> none\nf =\n  pseudo ret\n"
    with tempfile.TemporaryDirectory() as tmp:
        exe = Path(tmp) / "delayed checker"
        with Editor(exe) as s:
            s.start()
            s.edit(text, 1, opening=True)
            warning, = s.diagnostics(1)
            assert warning["severity"] == 2 and "compilerPath" in warning["message"]
            assert s.query("definition", 2, 0)["range"]["start"]["line"] == 1
            assert s.query("semanticTokens/full")["data"]

        exe.write_text("""#!/usr/bin/env python3
from pathlib import Path
import sys, time
src = sys.stdin.read()
with Path(__file__).with_suffix('.calls').open('a') as log:
    print(src.splitlines()[-1], file=log)
if 'slow' in src:
    time.sleep(3)
    sys.exit('stale error')
""")
        exe.chmod(0o700)
        log = exe.with_suffix(".calls")
        with Editor(exe) as s:
            s.start()
            s.edit(text + "# skip", 1, opening=True)
            s.edit(text + "# slow", 2)
            for _ in range(100):
                if log.exists() and log.read_text():
                    break
                time.sleep(0.02)
            assert log.read_text().splitlines() == ["# slow"]
            assert s.query("hover", 2, 0)["contents"]["value"].startswith("f :")
            s.edit(text + "# latest", 3)
            assert s.diagnostics(3) == []
            s.query("completion", 3, 2)
            s.query("semanticTokens/full")
            s.edit(text + "f : none -> none", 4)
            err, = s.diagnostics(4)
            assert "Duplicate" in err["message"]
            time.sleep(0.3)
            assert log.read_text().splitlines() == ["# slow", "# latest"]
    print("Missing CLI, local analysis, edit coalescing and cancellation passed")


if __name__ == "__main__":
    if len(sys.argv) != 2 or not __debug__:
        sys.exit("usage: python3 test/lsp.py PHANTASM (assertions required)")
    cli = Path(sys.argv[1]).resolve(strict=True)
    exercise(cli)
    profiles(cli)
    scheduling()
