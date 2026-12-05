#!/usr/bin/env python3
import json
import os
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/Broadway.app"
BROADWAY = str(APP / "Contents/Helpers/broadway")
WORLD = f"agentrules-{os.getpid()}-{secrets.token_hex(3)}"
FOLDER = Path.home() / f"Library/Application Support/Broadway ({WORLD})"
SUITE = f"com.ysmaliak.broadway.test.{WORLD}"

failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name, "" if ok else str(detail)[:700], flush=True)
    if not ok:
        failures.append(name)


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        body = f"<!doctype html><title>{self.path}</title><h1>{self.path}</h1>".encode()
        self.send_response(200)
        self.send_header("content-type", "text/html")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def environment(agent=None):
    found = {k: v for k, v in os.environ.items() if k not in ("CLAUDE_CODE_SESSION_ID", "CODEX_THREAD_ID", "BROADWAY_AGENT", "BROADWAY_AGENT_NAME", "BROADWAY_TAB")}
    if agent:
        found["BROADWAY_AGENT"] = agent
    return found


def run(*words, agent=None):
    result = subprocess.run([BROADWAY, "--world", WORLD, *words, "--json"], capture_output=True, text=True,
                            stdin=subprocess.DEVNULL, env=environment(agent), timeout=60)
    try:
        return json.loads(result.stdout)
    except ValueError:
        return {"raw": result.stdout + result.stderr}


def code(reply):
    return (reply.get("error") or {}).get("code")


def held():
    return subprocess.run(["lsof", "-t", "--", str(FOLDER / "broadway.sock")], capture_output=True, text=True).stdout.split()


def wait_for(condition, seconds=10):
    until = time.time() + seconds
    while time.time() < until:
        found = condition()
        if found:
            return found
        time.sleep(0.1)
    return None


def private(path):
    return path.exists() and stat.S_IMODE(path.stat().st_mode) == 0o600


def rules(base, away):
    made = run("agents", "rules", "set", "Courier", "--deny", "localhost")
    check("the person's own terminal sets a rule at once", made.get("ok") is True, made)
    refused = run("open", away, agent="Courier")
    check("a denied host is refused with site_refused", code(refused) == "site_refused", refused)
    check("the refusal names whose rule it is", "Courier" in (refused.get("error") or {}).get("message", ""), refused)
    opened = run("open", base + "inbox?token=hunter2#top", agent="Courier")
    check("another host opens", opened.get("ok") is True, opened)
    other = run("open", away, agent="Ledger")
    check("an agent with no rule reaches the host", other.get("ok") is True, other)
    raised = run("agents", "rules", "set", "Courier", "--mode", "bypass", "--no-person", agent="Courier")
    check("an agent changing a rule waits for the person", code(raised) == "needs_you", raised)
    listed = run("agents", "rules")
    rows = (listed.get("data") or {}).get("rules", [])
    check("the rule is as the person set it", rows == [{"agent": "Courier", "mode": "", "allow": "", "deny": "localhost"}], listed)
    status = run("agents", "status", agent="Courier")
    rule = (status.get("data") or {}).get("rule", {})
    check("status shows the session's own rule", rule.get("applies") == "Courier" and rule.get("deny") == ["localhost"], status)
    check("the rules file is the person's alone", private(FOLDER / "agent-rules.json"), oct((FOLDER / "agent-rules.json").stat().st_mode) if (FOLDER / "agent-rules.json").exists() else "missing")


def mcp(away):
    process = subprocess.Popen([BROADWAY, "--world", WORLD, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               text=True, env=environment("Courier"))

    def send(message):
        process.stdin.write(json.dumps(message) + "\n")
        process.stdin.flush()
        return json.loads(process.stdout.readline())

    send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "clientInfo": {"name": "courier", "version": "1"}, "capabilities": {}}})
    said = send({"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "open", "arguments": {"url": away}}})
    result = said.get("result") or {}
    text = " ".join(part.get("text", "") for part in result.get("content", []))
    check("over MCP the same rule refuses", result.get("isError") is True and "Courier" in text, said)
    process.stdin.close()
    process.wait(timeout=10)


def log():
    shown = run("agents", "log", "--agent", "Courier")
    actions = (shown.get("data") or {}).get("actions", [])
    check("the log has the agent's lines", len(actions) >= 3, shown)
    refused = next((line for line in actions if line.get("result") == "site_refused"), {})
    check("a refusal is logged as refused by rule", refused.get("approval") == "refused_by_rule" and refused.get("action") == "open", actions)
    opened = next((line for line in actions if line.get("result") == "ok" and line.get("action") == "open"), {})
    check("an address is logged without its query or fragment", opened.get("url", "").endswith("/inbox") and "hunter2" not in json.dumps(shown), opened)
    check("a line names the agent and its session", opened.get("identity") == "courier" and len(opened.get("session", "")) == 8, opened)
    others = run("agents", "log", "--agent", "Ledger")
    check("--agent picks one agent", all(line.get("identity") == "ledger" for line in (others.get("data") or {}).get("actions", [])), others)
    check("the log file is the person's alone", private(FOLDER / "agent-actions.jsonl"))
    table = subprocess.run([BROADWAY, "--world", WORLD, "agents", "log", "--limit", "2"], capture_output=True, text=True, stdin=subprocess.DEVNULL, env=environment(), timeout=60)
    lines = table.stdout.strip().splitlines()
    check("the table has a header and the newest lines", len(lines) == 3 and lines[0].startswith("time"), table.stdout + table.stderr)


def main():
    if not os.access(BROADWAY, os.X_OK):
        sys.exit("build first: ./build.sh debug")
    server = ThreadingHTTPServer(("127.0.0.1", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_port}/"
    away = f"http://localhost:{server.server_port}/elsewhere"
    shutil.rmtree(FOLDER, ignore_errors=True)
    subprocess.run(["defaults", "delete", SUITE], capture_output=True)
    try:
        subprocess.run(["defaults", "write", SUITE, "bench", "-bool", "true"], check=True)
        subprocess.run(["defaults", "write", SUITE, "agents.on", "-bool", "true"], check=True)
        subprocess.run(["open", "-n", "-g", "-j", "--env", f"SEARCH_PROBE={WORLD}", str(APP)], check=True)
        check("the app is up", wait_for(lambda: subprocess.run([BROADWAY, "--world", WORLD, "status"], capture_output=True).returncode == 0, 30) is not None)
        rules(base, away)
        mcp(away)
        log()
        subprocess.run([BROADWAY, "--world", WORLD, "quit", "--force"], capture_output=True)
        wait_for(lambda: not held(), 10)
        closed = run("agents", "log", "--agent", "Courier")
        check("the log reads with Broadway closed", closed.get("ok") is True and len((closed.get("data") or {}).get("actions", [])) >= 3, closed)
    finally:
        subprocess.run([BROADWAY, "--world", WORLD, "quit", "--force"], capture_output=True)
        for _ in range(40):
            if not held():
                break
            time.sleep(0.25)
        for pid in held():
            os.kill(int(pid), signal.SIGKILL)
        shutil.rmtree(FOLDER, ignore_errors=True)
        subprocess.run(["defaults", "delete", SUITE], capture_output=True)
        (Path.home() / f"Library/Preferences/{SUITE}.plist").unlink(missing_ok=True)
        server.shutdown()
    print("FAILED: " + ", ".join(failures) if failures else "all good")
    sys.exit(1 if failures else 0)


main()
