"""Run the desktop client in an isolated VS Code extension development host."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        sys.exit("usage: python3 test/vscode.py PHANTASM [VSIX]")
    client = Path(__file__).resolve().parents[1] / "editors/vscode"
    compiler = Path(sys.argv[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="phantasm-client-") as tmp:
        base = Path(tmp)
        settings = base / "user/User/settings.json"
        settings.parent.mkdir(parents=True)
        settings.write_text(json.dumps({
            "phantasm.compilerPath": str(compiler),
            "editor.semanticHighlighting.enabled": True,
            "telemetry.telemetryLevel": "off",
            "update.mode": "none",
            "files.hotExit": "off",
        }))
        result = base / "result"
        code = ["code", "--user-data-dir", str(base/"user"), "--extensions-dir", str(base/"extensions")]
        if len(sys.argv) == 3:
            vsix = Path(sys.argv[2]).resolve(strict=True)
            subprocess.run([*code, "--install-extension", str(vsix)], check=True, timeout=60)
            # Start an otherwise empty development host so the installed package handles .ph files.
            development = base/"test-host"
            development.mkdir()
            (development/"package.json").write_text(json.dumps({
                "name": "phantasm-test-host", "publisher": "local", "version": "0.0.1",
                "engines": {"vscode": "^1.82.0"},
            }))
        else:
            development = client
            code.append("--disable-extensions")
        subprocess.run([
            *code, "--new-window", "--wait",
            f"--extensionDevelopmentPath={development}", f"--extensionTestsPath={client/'test.js'}"
        ], check=True, timeout=75, env={**os.environ, "PHANTASM_TEST_RESULT": str(result)})
        # Some CLI versions return success even for failed extension tests.
        if not result.exists() or result.read_text().strip() != "passed":
            for log in base.glob("user/logs/*/window*/renderer.log"):
                print("\n".join(log.read_text().splitlines()[-6:]), file=sys.stderr)
            sys.exit("The Phantasm client did not finish all checks")
        print("VS Code client passed semantic highlighting, field hover, definition, completion, live error and repair")
