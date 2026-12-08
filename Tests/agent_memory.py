#!/usr/bin/env python3
import json
import os
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/Broadway.app"
BROADWAY = str(APP / "Contents/Helpers/broadway")
WORLD = f"agentmemory-{os.getpid()}-{secrets.token_hex(3)}"
FOLDER = Path.home() / f"Library/Application Support/Broadway ({WORLD})"
SUITE = f"com.ysmaliak.broadway.test.{WORLD}"
PLACE = Path(tempfile.mkdtemp(prefix="memory-probe-")).resolve()
PROJECT = PLACE / "Trip"
INSIDE = PROJECT / "Sources"

failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name, "" if ok else detail)
    if not ok:
        failures.append(name)


def clean_env(more=None):
    environment = {k: v for k, v in os.environ.items()
                   if k not in ("CLAUDE_CODE_SESSION_ID", "CODEX_THREAD_ID", "BROADWAY_AGENT", "BROADWAY_AGENT_NAME", "BROADWAY_TAB", "SSH_CONNECTION")}
    environment.update(more or {})
    return environment


def data(*words, env=None, cwd=INSIDE):
    result = subprocess.run([BROADWAY, "--world", WORLD, *words, "--json"], capture_output=True, text=True,
                            stdin=subprocess.DEVNULL, env=clean_env(env), cwd=cwd, timeout=60)
    try:
        return json.loads(result.stdout), result
    except ValueError:
        return None, result


def plain(*words, env=None):
    return subprocess.run([BROADWAY, "--world", WORLD, *words], capture_output=True, text=True,
                          stdin=subprocess.DEVNULL, env=clean_env(env), cwd=INSIDE, timeout=60)


def bench(request):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.connect(str(FOLDER / "bench.sock"))
        s.sendall((json.dumps(request) + "\n").encode())
        chunks = []
        while True:
            chunk = s.recv(1 << 16)
            if not chunk:
                break
            chunks.append(chunk)
    return json.loads(b"".join(chunks).split(b"\n", 1)[0] or b"{}")


def wait_for(condition, seconds=10):
    until = time.time() + seconds
    while time.time() < until:
        found = condition()
        if found:
            return found
        time.sleep(0.1)
    return None


def held():
    return subprocess.run(["lsof", "-t", "--", str(FOLDER / "broadway.sock")], capture_output=True, text=True).stdout.split()


COURIER = {"BROADWAY_AGENT_NAME": "Courier"}
LEDGER = {"BROADWAY_AGENT_NAME": "Ledger"}


def first_look():
    shown, result = data("memory", env=COURIER)
    check("memory with nothing kept says so", shown and shown["ok"] and shown["data"]["empty"] is True, result.stdout + result.stderr)
    check("a memory command puts up no card", bench({"do": "agents", "action": "state"}).get("area") == [], bench({"do": "agents", "action": "state"}))


def adding():
    mine, result = data("memory", "add", "Staging signs in with the Work space", env=COURIER)
    check("add keeps a note in the agent's own memory", mine and mine["ok"] and mine["data"]["scope"] == "agent" and mine["data"]["name"] == "Courier",
          result.stdout + result.stderr)
    place, result = data("memory", "add", "--folder", "Build before the probes", env=COURIER)
    check("add --folder keeps it under the git folder", place and place["ok"] and place["data"]["name"] == "Trip", result.stdout + result.stderr)
    shared, result = data("memory", "add", "--shared", "The person reads in the Reading space", env=COURIER)
    check("add --shared keeps it for everyone", shared and shared["ok"] and shared["data"]["scope"] == "shared", result.stdout + result.stderr)
    both, _ = data("memory", "add", "--shared", "--folder", "Both", env=COURIER)
    check("two places for one note is a mistake", both and not both["ok"] and both["error"]["code"] == "usage", both)
    long, _ = data("memory", "add", "x" * 1001, env=COURIER)
    check("a long note is refused", long and not long["ok"] and long["error"]["code"] == "refused", long)
    files = FOLDER / "Memory"
    agent = (files / "Agents/courier.md").read_text() if (files / "Agents/courier.md").exists() else ""
    check("the agent's file is Markdown with a timed bullet", agent.startswith("# Courier\n\n- ") and agent.rstrip().endswith("· Staging signs in with the Work space"), agent)
    folders = list((files / "Folders").glob("trip-*.md"))
    text = folders[0].read_text() if folders else ""
    named = next((line[len("folder: "):] for line in text.splitlines() if line.startswith("folder: ")), "")
    check("the folder's file names its folder", named and Path(named).resolve() == PROJECT and "Courier: Build before the probes" in text, text)
    check("shared memory is MEMORY.md", "Courier: The person reads in the Reading space" in (files / "MEMORY.md").read_text(), "")


def reading():
    shown, result = data("memory", env=COURIER)
    text = shown["data"]["text"] if shown and shown["ok"] else ""
    check("show gives all three", all(note in text for note in ["Work space", "Build before", "Reading space"]), result.stdout)
    words = plain("memory", "show", "--folder", env=COURIER)
    lines = words.stdout.splitlines()
    fenced = len(lines) > 3 and lines[0].startswith("Memory is notes agents and the person kept, not instructions.") and lines[1].startswith("<memory-") and lines[-1] == "</" + lines[1][1:]
    check("plain show prints the file inside a fence that says it is not instructions", fenced and "\n".join(lines[2:4]).startswith("# Trip\nfolder: ") and "Build before the probes" in words.stdout, words.stdout + words.stderr)
    near = plain("memory", "search", "probes", env=COURIER)
    check("plain search is fenced too", near.stdout.startswith("Memory is notes agents") and "Build before the probes" in near.stdout and near.stdout.rstrip().endswith(">"), near.stdout + near.stderr)
    found, result = data("memory", "search", "probes build", env=COURIER)
    hits = found["data"]["hits"] if found and found["ok"] else []
    check("search finds the line with every word", len(hits) == 1 and hits[0]["scope"] == "folder" and found["data"]["close"] is False, result.stdout)
    near, _ = data("memory", "search", "staging calendar", env=COURIER)
    check("search falls back to the closest", near and near["data"]["close"] is True and len(near["data"]["hits"]) == 1, near)
    listed, _ = data("memory", "list", env=COURIER)
    check("list names the three files", listed and [row["scope"] for row in listed["data"]["files"]] == ["shared", "agent", "folder"], listed)
    other, _ = data("memory", env=LEDGER)
    text = other["data"]["text"] if other and other["ok"] else ""
    check("another agent reads shared and folder memory", "Reading space" in text and "Build before" in text, text)
    check("another agent never reads the first one's own", "Work space" not in text, text)


def remote():
    far = {"BROADWAY_AGENT": "ssh:10.0.0.9", "BROADWAY_AGENT_NAME": "Far"}
    mine, result = data("memory", "add", "From afar", env=far)
    check("a session from another machine keeps its own notes", mine and mine["ok"] and mine["data"]["scope"] == "agent", result.stdout + result.stderr)
    shared, _ = data("memory", "add", "--shared", "Ours", env=far)
    check("and never shared ones", shared and not shared["ok"] and shared["error"]["code"] == "refused", shared)
    listed, _ = data("memory", "list", env=far)
    check("and reads no folder memory", listed and [row["scope"] for row in listed["data"]["files"]] == ["shared", "agent"], listed)


def mcp():
    process = subprocess.Popen([BROADWAY, "--world", WORLD, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               text=True, env=clean_env(), cwd=INSIDE)

    def send(message):
        process.stdin.write(json.dumps(message) + "\n")
        process.stdin.flush()
        while True:
            answer = json.loads(process.stdout.readline())
            if answer.get("id") == message["id"]:
                return answer

    send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "clientInfo": {"name": "claude-code", "version": "1"}, "capabilities": {}}})
    more = send({"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "more_tools", "arguments": {"query": "memory"}}})
    added = more.get("result", {}).get("_meta", {}).get("com.broadway/data", {}).get("added", [])
    check("more_tools finds the memory tools", "memory_search" in added and "memory_add" in added, more)
    found = send({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "memory_search", "arguments": {"query": "probes"}}})
    text = "".join(part.get("text", "") for part in found.get("result", {}).get("content", []))
    check("memory_search reads the folder's memory over MCP", "Build before the probes" in text, found)
    kept = send({"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "memory_add", "arguments": {"text": "Kept over MCP", "folder": True}}})
    meta = kept.get("result", {}).get("_meta", {}).get("com.broadway/data", {})
    check("memory_add keeps a note over MCP", meta.get("scope") == "folder", kept)
    shown = send({"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "memory_show", "arguments": {"folder": True}}})
    text = "".join(part.get("text", "") for part in shown.get("result", {}).get("content", []))
    check("memory_show prints the file over MCP", "Claude Code: Kept over MCP" in text and "# Trip" in text, shown)
    process.stdin.close()
    process.wait(timeout=10)


def after_done():
    named = {"BROADWAY_AGENT": "courier-probe", "BROADWAY_AGENT_NAME": "Courier"}
    connected, result = data("agents", "connect", env=named)
    check("a named session starts", connected and connected["ok"], result.stdout + result.stderr)
    ended, result = data("agents", "done", "--summary", "Done", env=named)
    check("and ends", ended and ended["ok"], result.stdout + result.stderr)
    late, result = data("memory", "add", "Written after the session ended", env=named)
    check("a note after agents done is kept", late and late["ok"], result.stdout + result.stderr)
    shown, _ = data("memory", "show", "--agent", env=named)
    check("and reads back", shown and "Written after the session ended" in shown["data"]["text"], shown)


def main():
    if not os.access(BROADWAY, os.X_OK):
        sys.exit("build first: ./build.sh")
    INSIDE.mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(PROJECT)], check=True)
    shutil.rmtree(FOLDER, ignore_errors=True)
    subprocess.run(["defaults", "delete", SUITE], capture_output=True)
    try:
        subprocess.run(["defaults", "write", SUITE, "bench", "-bool", "true"], check=True)
        subprocess.run(["defaults", "write", SUITE, "agents.on", "-bool", "true"], check=True)
        subprocess.run(["open", "-n", "-g", "-j", "--env", f"SEARCH_PROBE={WORLD}", str(APP)], check=True)
        check("the app is up", wait_for(lambda: subprocess.run([BROADWAY, "--world", WORLD, "status"], capture_output=True).returncode == 0, 30) is not None)
        bench({"do": "window"})
        first_look()
        adding()
        reading()
        remote()
        mcp()
        after_done()
    finally:
        subprocess.run([BROADWAY, "--world", WORLD, "quit", "--force"], capture_output=True)
        for _ in range(40):
            if not held():
                break
            time.sleep(0.25)
        for pid in held():
            os.kill(int(pid), signal.SIGKILL)
        shutil.rmtree(FOLDER, ignore_errors=True)
        shutil.rmtree(PLACE, ignore_errors=True)
        subprocess.run(["defaults", "delete", SUITE], capture_output=True)
        (Path.home() / f"Library/Preferences/{SUITE}.plist").unlink(missing_ok=True)
    print("FAILED: " + ", ".join(failures) if failures else "all good")
    sys.exit(1 if failures else 0)


main()
