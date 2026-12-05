#!/usr/bin/env python3
import http.client
import json
import os
import secrets
import shutil
import socket
import stat
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BROADWAY = str(ROOT / "build/Broadway.app/Contents/Helpers/broadway")
WORLD = f"avelisten-{os.getpid()}-{secrets.token_hex(3)}"
FOLDER = Path.home() / f"Library/Application Support/Broadway ({WORLD})"
SUITE = f"com.ysmaliak.broadway.test.{WORLD}"
SDK_PYTHON = os.environ.get("BROADWAY_MCP_PYTHON", "")
SDK_NODE = os.environ.get("BROADWAY_MCP_NODE_SDK", "")
REASON = "Broadway is serving agents"

PAGE = b"""<!doctype html><title>Listen</title><h1>Hello from far away</h1><button onclick="document.title='clicked'">Go</button>"""

failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name, "" if ok else detail)
    if not ok:
        failures.append(name)


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("content-type", "text/html")
        self.send_header("content-length", str(len(PAGE)))
        self.end_headers()
        self.wfile.write(PAGE)

    def log_message(self, *_):
        pass


def bench(*words):
    return subprocess.run([str(ROOT / "bench"), "--world", WORLD, *words], capture_output=True, text=True, timeout=30).stdout


def desk(request):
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


def broadway(*words, **options):
    return subprocess.run([BROADWAY, "--world", WORLD, *words], capture_output=True, text=True, timeout=60, **options)


def envelope(*words):
    found = broadway(*words, "--json")
    try:
        return json.loads(found.stdout)
    except ValueError:
        return {"raw": found.stdout, "err": found.stderr}


def start():
    subprocess.run(["defaults", "write", SUITE, "bench", "-bool", "true"], check=True)
    subprocess.run(["defaults", "write", SUITE, "agents.on", "-bool", "true"], check=True)
    subprocess.run(["open", "-n", "-g", "-j", "--env", f"SEARCH_PROBE={WORLD}", str(ROOT / "build/Broadway.app")], check=True)
    for _ in range(40):
        time.sleep(0.5)
        if subprocess.run([str(ROOT / "bench"), "--world", WORLD, "tabs"], capture_output=True).returncode == 0:
            return
    sys.exit("the world did not answer")


def stop():
    subprocess.run([str(ROOT / "bench"), "--world", WORLD, "quit"], capture_output=True)
    for _ in range(20):
        if subprocess.run(["pgrep", "-f", f"{ROOT}/build/Broadway.app"], capture_output=True).returncode != 0:
            break
        time.sleep(0.25)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def assertions(pid):
    said = subprocess.run(["pmset", "-g", "assertions"], capture_output=True, text=True).stdout
    return [line for line in said.splitlines() if f"pid {pid}(" in line and REASON in line]


def wait_until(condition, seconds=10):
    until = time.time() + seconds
    while time.time() < until:
        if condition():
            return True
        time.sleep(0.2)
    return False


def listener(port, *extra):
    process = subprocess.Popen([BROADWAY, "--world", WORLD, "mcp", "--listen", f"127.0.0.1:{port}", *extra],
                               stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    line = process.stdout.readline()
    return process, line


class Raw:
    def __init__(self, port, token):
        self.connection = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
        self.token = token
        self.session = None
        self.number = 0

    def post(self, message, accept="application/json, text/event-stream"):
        headers = {"Content-Type": "application/json", "Accept": accept, "Authorization": f"Bearer {self.token}"}
        if self.session:
            headers["Mcp-Session-Id"] = self.session
            headers["MCP-Protocol-Version"] = "2025-06-18"
        self.connection.request("POST", "/mcp", body=json.dumps(message), headers=headers)
        response = self.connection.getresponse()
        body = response.read().decode()
        if response.getheader("Mcp-Session-Id"):
            self.session = response.getheader("Mcp-Session-Id")
        if response.getheader("Content-Type", "").startswith("text/event-stream"):
            events = [json.loads(line[6:]) for line in body.splitlines() if line.startswith("data: ")]
            return response.status, events
        return response.status, ([json.loads(body)] if body.strip() else [])

    def rpc(self, method, params=None, **options):
        self.number += 1
        status, found = self.post({"jsonrpc": "2.0", "id": self.number, "method": method, "params": params or {}}, **options)
        answer = next((item for item in found if item.get("id") == self.number), {})
        return status, answer

    def call(self, name, **arguments):
        return self.rpc("tools/call", {"name": name, "arguments": arguments})

    def hello(self):
        status, _ = self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "probe-raw", "version": "1"}})
        self.post({"jsonrpc": "2.0", "method": "notifications/initialized"})
        return status


SDK_SCRIPT = """
import asyncio, contextlib, json, sys
from mcp import ClientSession
import mcp.client.streamable_http as transport

@contextlib.asynccontextmanager
async def connected(url, token):
    headers = {"Authorization": "Bearer " + token}
    if hasattr(transport, "create_mcp_http_client"):
        async with transport.create_mcp_http_client(headers=headers) as http:
            async with transport.streamable_http_client(url, http_client=http) as streams:
                yield streams[0], streams[1]
    else:
        async with transport.streamablehttp_client(url, headers=headers) as streams:
            yield streams[0], streams[1]

async def main(url, token, page):
    out = {}
    async with connected(url, token) as (read, write):
        async with ClientSession(read, write) as session:
            hello = await session.initialize()
            field = lambda item, *names: next((getattr(item, name) for name in names if hasattr(item, name)), None)
            out["server"] = field(field(hello, "server_info", "serverInfo"), "name")
            out["version"] = field(hello, "protocol_version", "protocolVersion")
            tools = await session.list_tools()
            out["tools"] = [tool.name for tool in tools.tools]
            opened = await session.call_tool("open", {"url": page})
            out["opened"] = not field(opened, "is_error", "isError")
            look = await session.call_tool("snapshot", {})
            out["snapshot"] = "".join(part.text for part in look.content if getattr(part, "text", None))
            ran = await session.call_tool("run", {"code": "read(); print('ran ' + (1 + 1))"})
            out["run"] = "".join(part.text for part in ran.content if getattr(part, "text", None))
            secret = await session.call_tool("type", {"target": "Go", "secret_env": "HOME"})
            out["secret"] = "".join(part.text for part in secret.content if getattr(part, "text", None))
    print(json.dumps(out))

asyncio.run(main(*sys.argv[1:]))
"""


TS_SCRIPT = """
const [sdk, url, token, page] = process.argv.slice(2)
const { Client } = await import(sdk + "/dist/esm/client/index.js")
const { StreamableHTTPClientTransport } = await import(sdk + "/dist/esm/client/streamableHttp.js")
const { ToolListChangedNotificationSchema } = await import(sdk + "/dist/esm/types.js")
const transport = new StreamableHTTPClientTransport(new URL(url), { requestInit: { headers: { Authorization: "Bearer " + token } } })
const client = new Client({ name: "probe-ts", version: "1" })
let changed = 0
client.setNotificationHandler(ToolListChangedNotificationSchema, () => { changed += 1 })
await client.connect(transport)
const text = (result) => result.content.map((part) => part.text || "").join("")
const out = { server: client.getServerVersion()?.name }
out.tools = (await client.listTools()).tools.map((tool) => tool.name)
out.opened = !(await client.callTool({ name: "open", arguments: { url: page } })).isError
out.snapshot = text(await client.callTool({ name: "snapshot", arguments: {} }))
const file = await client.callTool({ name: "open", arguments: { url: "file:///etc/hosts" } })
out.file = { error: Boolean(file.isError), text: text(file) }
const upload = await client.callTool({ name: "upload", arguments: { ref: "e1", paths: ["/etc/hosts"] } })
out.upload = { error: Boolean(upload.isError), text: text(upload) }
await client.callTool({ name: "more_tools", arguments: { query: "console" } })
await new Promise((done) => setTimeout(done, 300))
out.changed = changed
await transport.terminateSession()
await client.close()
console.log(JSON.stringify(out))
"""


def ts_sdk(port, token, page):
    node = shutil.which("node")
    if not SDK_NODE or not node or not os.path.isdir(SDK_NODE):
        print("skip the TypeScript SDK client: set BROADWAY_MCP_NODE_SDK to the @modelcontextprotocol/sdk folder")
        return
    with tempfile.TemporaryDirectory() as folder:
        script = Path(folder) / "sdk_client.mjs"
        script.write_text(TS_SCRIPT)
        said = subprocess.run([node, str(script), SDK_NODE, f"http://127.0.0.1:{port}/mcp", token, page], capture_output=True, text=True, timeout=120, cwd=folder)
    try:
        out = json.loads(said.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        check("the TypeScript SDK client ran", False, said.stdout[-2000:] + said.stderr[-3000:])
        return
    check("the TypeScript SDK client connects over HTTP", out.get("server") == "broadway-browser" and {"open", "snapshot", "run"} <= set(out.get("tools", [])), out)
    check("and opens a page and reads it", out.get("opened") and "Hello from far away" in out.get("snapshot", ""), out.get("snapshot", "")[:500])
    check("a file: address is no web address over HTTP", out.get("file", {}).get("error") and "web address" in out.get("file", {}).get("text", ""), out.get("file"))
    check("upload is refused over HTTP", out.get("upload", {}).get("error") and "Over HTTP, upload" in out.get("upload", {}).get("text", ""), out.get("upload"))
    check("more_tools tells the client its list changed during the call", out.get("changed", 0) >= 1, out)


def sdk(port, token, page):
    if not SDK_PYTHON or not os.access(SDK_PYTHON, os.X_OK):
        print("skip the MCP SDK client: set BROADWAY_MCP_PYTHON to a python with the mcp package")
        return
    with tempfile.TemporaryDirectory() as folder:
        script = Path(folder) / "sdk_client.py"
        script.write_text(SDK_SCRIPT)
        said = subprocess.run([SDK_PYTHON, "-I", str(script), f"http://127.0.0.1:{port}/mcp", token, page], capture_output=True, text=True, timeout=120, cwd=folder)
    try:
        out = json.loads(said.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        check("the MCP SDK client ran", False, said.stdout[-2000:] + said.stderr[-3000:])
        return
    check("the MCP SDK client initializes over HTTP", out.get("server") == "broadway-browser" and out.get("version") in ("2025-06-18", "2025-11-25"), out)
    check("and lists the browser tools with run", {"open", "snapshot", "click", "run"} <= set(out.get("tools", [])), out.get("tools"))
    check("and opens a page and reads it", out.get("opened") and "Hello from far away" in out.get("snapshot", ""), out.get("snapshot", "")[:500])
    check("and runs a script", "ran 2" in out.get("run", ""), out.get("run"))
    check("and a secret from the listener's environment is refused", "over HTTP it is refused" in out.get("secret", "") and str(Path.home()) not in out.get("secret", ""), out.get("secret"))


def latency(port, token, page):
    raw = Raw(port, token)
    check("a raw client initializes", raw.hello() == 200)
    status, opened = raw.call("open", url=page)
    tab = opened.get("result", {}).get("_meta", {}).get("com.broadway/data", {}).get("id") or opened.get("result", {}).get("_meta", {}).get("com.broadway/data", {}).get("tab")
    raw.call("wait")
    times = {"tabs": [], "snapshot": []}
    for _ in range(30):
        for name in times:
            began = time.perf_counter()
            status, answer = raw.call(name)
            times[name].append((time.perf_counter() - began) * 1000)
            if status != 200 or answer.get("result", {}).get("isError"):
                check(f"{name} over HTTP answers", False, (status, answer))
                return raw
    for name, found in times.items():
        found.sort()
        print(f"{name} over a kept-alive HTTP connection: median {statistics.median(found):.1f} ms, p90 {found[int(len(found) * 0.9)]:.1f} ms, best {found[0]:.1f} ms")
    check("a kept-alive call answers well under the ssh path's 2 s", statistics.median(times["tabs"]) < 300, times["tabs"][:5])
    rows = envelope("agents", "list").get("data", {}).get("agents", [])
    check("the session's card carries the bot's name", any(row.get("name") == "Courier" for row in rows), rows)
    check("and not the client's", not any(row.get("name") in ("probe-raw", "Probe-raw") for row in rows), rows)
    return raw


def tokens_and_files():
    folder = Path(tempfile.mkdtemp())
    path = folder / "keys" / "courier"
    made = broadway("agents", "token", "create", "Courier", "--out", str(path))
    check("token create --out writes the token and prints none", made.returncode == 0 and "broadway_" not in made.stdout + made.stderr, made)
    mode = stat.S_IMODE(os.stat(path).st_mode)
    check("the token file is 0600 in a 0700 folder", mode == 0o600 and stat.S_IMODE(os.stat(path.parent).st_mode) == 0o700, (oct(mode),))
    token = path.read_text().strip()
    check("the token is long and recognisable", token.startswith("broadway_") and len(token) >= 52, len(token))
    listed = envelope("agents", "token", "list")
    check("token list names the bot and shows no token", [row["name"] for row in listed.get("data", {}).get("tokens", [])] == ["Courier"] and token not in json.dumps(listed), listed)
    kept = (FOLDER / "agent-tokens.json")
    check("Broadway keeps the hash in a private file", stat.S_IMODE(os.stat(kept).st_mode) == 0o600 and token not in kept.read_text(), oct(os.stat(kept).st_mode))
    printed = broadway("agents", "token", "create", "Ledger")
    check("token create without --out prints the token once", printed.stdout.strip().startswith("broadway_"), printed)
    check("help agents lists token and listen", all(word in broadway("help", "agents").stdout for word in ("agents token", "agents listen")))
    shutil.rmtree(folder, ignore_errors=True)
    return token, printed.stdout.strip()


def serving():
    process = subprocess.Popen([BROADWAY, "--world", WORLD, "serve"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    check("broadway serve keeps the Mac from idle sleep", wait_until(lambda: assertions(process.pid)), subprocess.run(["pmset", "-g", "assertions"], capture_output=True, text=True).stdout[-1500:])
    process.terminate()
    process.wait(timeout=10)
    check("and lets go when it stops", not assertions(process.pid))
    sleepy = subprocess.Popen([BROADWAY, "--world", WORLD, "serve", "--allow-sleep"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(2)
    check("serve --allow-sleep holds nothing", not assertions(sleepy.pid))
    sleepy.terminate()
    sleepy.wait(timeout=10)


def launch_agent():
    port = free_port()
    label = f"com.ysmaliak.broadway.listen.{WORLD}"
    plist = Path.home() / f"Library/LaunchAgents/{label}.plist"
    log = Path.home() / f"Library/Logs/Broadway/listen-{WORLD}.log"
    try:
        on = envelope("agents", "listen", "on", "--listen", f"127.0.0.1:{port}")
        data = on.get("data") or {}
        check("agents listen on installs a LaunchAgent and it listens", plist.exists() and data.get("url") == f"http://127.0.0.1:{port}/mcp", on)
        status = broadway("agents", "listen", "status")
        check("agents listen status tells the address and how to connect", f"127.0.0.1:{port}/mcp" in status.stdout and "claude mcp add --transport http" in status.stdout, status.stdout)
        try:
            probe = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            probe.request("POST", "/mcp", body="{}", headers={"Content-Type": "application/json"})
            check("the LaunchAgent's listener wants a token", probe.getresponse().status == 401)
        except OSError as error:
            check("the LaunchAgent's listener answers", False, error)
        pid = data.get("pid")
        if pid:
            os.kill(pid, 15)
            check("launchd brings it back when it stops", wait_until(lambda: (envelope("agents", "listen", "status").get("data") or {}).get("pid") not in (None, pid), 20))
        off = envelope("agents", "listen", "off")
        check("agents listen off removes it", not plist.exists() and (off.get("data") or {}).get("on") is False, off)
        check("and nothing listens there now", wait_until(lambda: connect_fails(port), 10))
    finally:
        subprocess.run(["launchctl", "bootout", f"gui/{os.getuid()}/{label}"], capture_output=True)
        plist.unlink(missing_ok=True)
        log.unlink(missing_ok=True)


def error_code(answer):
    result = answer.get("result") or {}
    return ((result.get("_meta") or {}).get("com.broadway/error") or {}).get("code"), result.get("isError")


def rules_wall_and_log(port, token):
    set_rule = broadway("agents", "rules", "set", "Ledger", "--deny", "denied.example")
    check("the person sets a rule for the token bot", set_rule.returncode == 0, set_rule)
    raw = Raw(port, token)
    check("the token bot says hello", raw.hello() == 200)
    _, refused = raw.call("open", url="http://denied.example/")
    check("the token bot's own rule refuses a denied host", error_code(refused) == ("site_refused", True), refused)
    _, every = raw.call("tabs", all=True)
    check("the token bot can't list the person's tabs", (every.get("result") or {}).get("isError") is True, every)
    _, changed = raw.rpc("tools/call", {"name": "agents_rules", "arguments": {"action": "set", "name": "Ledger", "mode": "bypass"}})
    check("the token bot can't change its own rules", (changed.get("result") or {}).get("isError") is True or "error" in changed, changed)
    kept = envelope("agents", "rules")
    check("and its rule stays as the person set it", "bypass" not in json.dumps(kept) and "denied.example" in json.dumps(kept), kept)
    lines = []
    for _ in range(20):
        log = FOLDER / "agent-actions.jsonl"
        lines = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
        if any(line.get("identity") == "ledger" and line.get("result") == "site_refused" for line in lines):
            break
        time.sleep(0.25)
    check("the log names the token bot and its refusal", any(line.get("identity") == "ledger" and line.get("result") == "site_refused"
                                                            and line.get("approval") == "refused_by_rule" for line in lines), lines[-5:])
    broadway("agents", "rules", "clear", "Ledger")


def connect_fails(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=1):
            return False
    except OSError:
        return True


def main():
    if not os.access(BROADWAY, os.X_OK):
        sys.exit("build first: ./build.sh debug")
    server = ThreadingHTTPServer(("127.0.0.1", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    page = f"http://127.0.0.1:{server.server_port}/"
    process = None
    try:
        start()
        desk({"do": "agents", "action": "mode", "mode": "auto"})
        token, other = tokens_and_files()
        wide = broadway("mcp", "--listen", "0.0.0.0:2929")
        check("a listener on every network is refused", wide.returncode != 0 and "every network" in wide.stderr, wide)
        port = free_port()
        process, first = listener(port)
        check("mcp --listen says where it listens", f"http://127.0.0.1:{port}/mcp" in first, first)
        check("and keeps the Mac from idle sleep", wait_until(lambda: assertions(process.pid), 5))
        sdk(port, token, page)
        ts_sdk(port, token, page)
        raw = latency(port, token, page)
        rules_wall_and_log(port, other)
        broadway("agents", "token", "revoke", "Courier")
        status, _ = raw.call("tabs")
        check("a revoked token stops on the open session", status == 401, status)
        other_raw = Raw(port, other)
        check("another bot's token still works", other_raw.hello() == 200)
        process.terminate()
        process.wait(timeout=10)
        check("the listener lets the Mac sleep once it stops", not assertions(process.pid))
        process = None
        serving()
        launch_agent()
    finally:
        if process:
            process.terminate()
        stop()
        shutil.rmtree(FOLDER, ignore_errors=True)
        subprocess.run(["defaults", "delete", SUITE], capture_output=True)
        (Path.home() / f"Library/Preferences/{SUITE}.plist").unlink(missing_ok=True)
    print("FAILED: " + ", ".join(failures) if failures else "all good")
    sys.exit(1 if failures else 0)


main()
