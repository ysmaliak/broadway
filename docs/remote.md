# Agents on another machine

An agent that runs on another machine reaches Broadway in one of two ways.

- **ssh.** `ssh mac broadway open URL`, and every other command, as [agents.md](agents.md#from-another-machine) describes. Each call starts a program on the Mac, about two seconds a call.
- **MCP over HTTP.** A listener on the Mac speaks MCP's Streamable HTTP transport on your tailnet. A bot holds one connection open and each call takes a few milliseconds on the Mac. This page is about that.

## Turning it on

```
broadway agents token create Courier --out ~/courier-token
broadway agents listen on
broadway agents listen status
```

`agents listen on` installs a LaunchAgent, `com.ysmaliak.broadway.listen`, that runs the app's own helper, `/Applications/Broadway.app/Contents/Helpers/broadway mcp --listen`, from login, and starts it again if it stops. An app update keeps that path, so the LaunchAgent survives updates. `agents listen off` removes it. `agents listen status` says whether it is on, where it listens, whether it keeps the Mac awake, which bots have a token and how a client connects. Its log is `~/Library/Logs/Broadway/listen.log`. It is off until someone turns it on, and nothing in Broadway turns it on.

`broadway mcp --listen` runs the same listener in the foreground, for a try or for your own LaunchAgent.

The listener does not need Broadway to be running, and never starts it. While Broadway is closed it still answers `initialize`, lists no tools and answers every tool call with `not_running`. When Broadway opens, each open session connects again and sends `notifications/tools/list_changed`, so the client asks for the tools again.

## Where it listens

By default the listener takes the Mac's Tailscale address, the IPv4 address in 100.64.0.0/10 on a `utun` interface, and port 2929 (BWAY on a phone keypad). The URL is then `http://100.64.0.10:2929/mcp` with your Mac's own address. When Tailscale isn't up yet, such as just after login, it waits and tries again every five seconds, and never falls back to a wider address.

`--listen HOST:PORT` picks the address. It takes a Tailscale address (IPv4 in 100.64.0.0/10 or IPv6 in fd7a:115c:a1e0::/48) or a loopback one, such as `--listen 127.0.0.1:2929` behind your own proxy. `0.0.0.0`, `::` and any other address are refused unless `--any-address` is given too.

Plain HTTP is fine inside a tailnet, because WireGuard already encrypts every packet between your machines. Don't use `--any-address` on a network you don't trust: the token would cross it in the clear.

## Tokens

Each bot gets a token of its own.

```
broadway agents token create Courier                    # prints the token once
broadway agents token create Ledger --out ~/ledger-token  # writes it to a 0600 file, prints none
broadway agents token list                              # names, made, last used
broadway agents token revoke Courier                    # stops it at its next request
```

- A token is `broadway_` and 43 URL-safe characters from 32 random bytes. Only the person sees it, once. `--out FILE` writes it with mode 0600 and makes missing folders with 0700.
- Broadway keeps only its SHA-256 hash, with the bot's name and when it was made, in `agent-tokens.json` beside `broadway.sock` in Broadway's data folder, mode 0600. When it was last used goes in `agent-tokens-used.json`, written at most once a minute. A test world (`--world`) has tokens of its own.
- The listener compares hashes in constant time and reads the file again whenever it changes, so `revoke` takes effect at the bot's next request, even in a session that is already open, and an open event stream of a revoked token ends within 15 seconds.
- A name is 1 to 40 letters, digits, spaces or dashes, such as `Courier` or `Ledger 2`. Names are unique without regard to case. To change a token, revoke it and make a new one.
- These verbs work without Broadway running. They are commands for the person at the Mac: no MCP tool makes or lists tokens.

## Connecting a client

Every request carries `Authorization: Bearer TOKEN`.

Claude Code:

```
claude mcp add --transport http broadway http://100.64.0.10:2929/mcp --header "Authorization: Bearer $TOKEN"
```

A client that reads a JSON configuration:

```json
{
  "mcpServers": {
    "broadway": {
      "type": "http",
      "url": "http://100.64.0.10:2929/mcp",
      "headers": { "Authorization": "Bearer broadway_..." }
    }
  }
}
```

The MCP SDKs connect with their Streamable HTTP client and the same header, such as `streamable_http_client` in Python or `StreamableHTTPClientTransport` in TypeScript.

## Who the bot is

The token's name is the agent. Each MCP session over HTTP is one agent session in Broadway: its card shows the bot's name, such as Courier, whatever the client calls itself in `initialize`, and it counts as remote. Its identity, the key per-bot rules use, is the name in lower case, `courier`. The same bot over ssh with `BROADWAY_AGENT=Courier` has the same identity, so the same rules apply to both, though each connection is a session of its own with its own current tab. A new session of the same bot takes back the tabs its last session spared, as an ssh MCP connection from one machine does. A session ends when the client sends `DELETE`, after 30 minutes with no request and no open event stream, or when its token is revoked, and Broadway then ends the agent session as it does when `broadway mcp` closes.

## The protocol

- One endpoint, `/mcp`, for MCP 2025-11-25, 2025-06-18 and 2025-03-26. A request whose `MCP-Protocol-Version` header names another version is refused with 400.
- **POST** carries one JSON-RPC message. A notification or a response answers 202. `initialize` answers JSON with an `Mcp-Session-Id` header, and every later request needs that header: 400 without it, 404 for a session that is unknown, has ended or belongs to another token. A `tools/call` from a client that accepts `text/event-stream` answers as an event stream, so `notifications/progress` while the person decides and `notifications/tools/list_changed` from `more_tools` reach the client during the call. Other requests answer `application/json`. Batches (a JSON array) are refused.
- **GET** with `Accept: text/event-stream` opens a stream for messages outside a call. It sends a comment every 15 seconds, so a dead connection is noticed.
- **DELETE** ends the session.
- HTTP/1.1 keep-alive, so a bot holds one connection. Over loopback on a Mac mini, `tabs` takes 2.3 ms and `snapshot` 4.5 ms (median of 30) on a kept-alive connection, against about 2.1 s for a command over ssh.
- Each session relays into one connection to Broadway (`op: mcp`) held for the session's whole life, like `broadway mcp` on stdio, with the same tools, the same answers and the same checks. When Broadway quits during a call, the call answers `not_running` at once.
- **After an update.** The listener started by launchd stops once its file has been replaced and no call is running, and launchd starts the new one within ten seconds. Its sessions end with it, and clients start a new session when they get 404.

## What works differently over HTTP

- **`secret_env` is refused.** On stdio, `broadway mcp` reads the variable from the environment it was started in, which belongs to the agent. Over HTTP that environment would be the Mac's, so a bot could type any of its variables into a page. A secret the bot holds goes over ssh: `printf %s "$TOKEN" | ssh mac broadway type TARGET --secret-stdin`.
- **`upload` is refused**, alone, in `batch` and in `run`, because it would hand a site files from the Mac, which a bot with only a token has no business reading. Over ssh, `broadway upload TARGET --stdin NAME < FILE` sends the file from the bot's own machine.
- **`run` works.** The script runs in the listener in a JavaScript context with only the browser tools, `print` and `sleep`, no files, processes or network, and each call is an ordinary call of the bot's own session.

## Keeping the Mac awake

While `broadway serve` runs and while the listener listens, each holds a power assertion that stops the Mac from going to sleep on its own, named "Broadway is serving agents" in `pmset -g assertions`. It ends when serving stops, and macOS drops it if the process dies. `--allow-sleep`, on `serve`, `mcp --listen` and `agents listen on`, leaves sleep as it is. Inside Broadway, while an agent works in its tabs, Broadway keeps itself from App Nap but lets the Mac sleep, so only serving keeps the Mac up.

What Broadway can't do:

- The display still sleeps, and the screen saver and the lock screen come as usual. Agents work in hidden pages and don't need the screen.
- Closing a MacBook's lid puts it to sleep unless macOS's clamshell conditions hold: power connected, and an external display, keyboard or mouse in use.
- Sleep you choose (the Apple menu, the power button) or that the battery forces still happens.
- A Mac that is asleep can't answer. "Wake for network access" in System Settings › Energy may let a Mac on power wake for some traffic, but a tailnet connection doesn't count on it.

## Security

- Only Tailscale or loopback addresses unless `--any-address`.
- A request without a good token gets 401 with `WWW-Authenticate: Bearer`. Ten failures from one address within a minute get 429 until that minute has passed, for requests without a good token. A bot with a good token is served all the same. The path, the origin and the token are judged from the headers, before any of the body is read, and a request turned away with a body of more than 64 KB or a chunked one has its connection closed.
- A request whose `Origin` header is present and isn't the listener's own address gets 403, so a web page can't reach the listener through DNS rebinding.
- Requests are capped at 32 KB of headers and 8 MB of body, and a started request has 30 seconds to arrive. A new connection has 10 seconds to send its first request, and after a request with a good token it may stay idle for 5 minutes.
- The listener takes at most 64 connections and 64 sessions at a time, and 8 sessions for one bot. A ninth session of one bot ends that bot's session that has been quiet longest, or gets 503 when all eight are busy.
- The listener runs as you, never as root.

## Code

`Sources/BroadwayCLI/Listener.swift` (the server and `mcp --listen`), `ListenSession.swift` (one MCP session and where each message goes), `HTTPWire.swift` (HTTP/1.1 and event streams), `ListenPlace.swift` (addresses), `AgentTokens.swift` (tokens, the hash file and throttling), `ListenAgent.swift` (`agents token`, `agents listen` and the LaunchAgent), `KeepAwake.swift` (the power assertion) and `MCPRelay.swift` (the relay both transports share). `Tests/broadway_listen.py` drives a test world with the Python and TypeScript MCP SDKs (`BROADWAY_MCP_PYTHON`, `BROADWAY_MCP_NODE_SDK`), measures the latency and checks the assertion and the LaunchAgent.
