# Agents in Broadway

Outside agents (Claude Code, Codex, Cursor, a script) use Broadway through the `broadway` command or `broadway mcp`. Each one is an **agent session**. Broadway shows every session in an Agents area at the foot of the sidebar, with a face, a name, what it is doing and its tabs. The person can watch an agent work, take over a tab and hand it back. The agent runs outside Broadway, and Broadway shows it working.

Nothing works until the person turns on Settings › Agents › Let agents use Broadway. The command reference is [cli.md](cli.md).

## Sessions

### Telling one agent from another

Each `broadway` run is a new process, often in a new shell, so neither the connection nor an exported variable can hold a session. Instead the command sends its **agent ancestor** with every request:

- It walks up from its parent process, passing over shells and launchers (`zsh`, `bash`, `fish`, `env`, `sudo`, `timeout`, `xargs`, `tmux`, `npx` and the like), and stops at the first other process. It sends that process's id, its start time and its name. The start time means a reused process id can't join an old session.
- A `node`, `bun` or `deno` process running Claude Code's, Codex's, Gemini CLI's or opencode's script is named for the agent, not the interpreter.
- The name shown comes from the program: `claude` is Claude Code, `codex` is Codex, `cursor` is Cursor, and so on. Anything else is shown by its own name.
- `BROADWAY_AGENT_NAME` sets the name. `BROADWAY_AGENT` names a session outright, for a script that wants several sessions from one shell.
- Every request also carries the agent's folder: its working directory, reduced to the git root above it. A git worktree counts as the repository it belongs to. The command does the reduction, so Broadway never looks into the person's folders itself. `BROADWAY_SPACE` names a space for the session.
- `broadway mcp` holds its connection open, so the connection is the session. Its name comes from the client's name in MCP's `initialize`.

A person typing `broadway` at their own terminal gets a session named for the terminal app, and a short script gets one named for its program, such as Python. These are the person's own sessions. Every program found this way that isn't Claude Code, Codex, Cursor, opencode or Gemini CLI counts as one. A session of the person's ends only after 20 minutes without a command, never because its process exited, and at the end a tab they have looked at becomes theirs. An agent found by its process ends when that process exits.

### Life of a session

- **Start.** `broadway agents connect [--name NAME]` starts the session at once. Otherwise the first command that opens or works in a tab starts it, and other commands only join a session that exists.
- **Between steps.** While nothing is at work in its tabs, a session's line reads "Thinking". It never says "Waiting", which read as waiting for the person.
- **Finished turn.** When the agent's turn ends, its card reads finished, with the tick face and the last thing it did, such as "Finished after reading example.com", or the agent's own `--summary`. The session stays live: its tabs stay as they are and its next command makes the same card work again. Broadway learns it from, in order of trust:
  - the agent's **Stop hook**, which runs `broadway agents idle --hook claude` (or `codex`) with the hook's event on stdin. `broadway setup claude` and `broadway setup codex` add it, and Broadway runs `broadway setup claude codex cursor opencode gemini` itself when the person turns agents on, and once at the first launch that finds agents already on, and later for an agent it finds for the first time. That run also puts the skill where Cursor, opencode and Gemini CLI read it, for those that are installed. They get no hook. When nothing is at `~/.local/bin/broadway`, that run is `broadway setup command claude codex cursor opencode gemini`, so the hook has a command to call. It links nothing while Broadway runs from its disk image or a download folder, since that copy goes away. The refresh at every launch never adds one, it only brings Broadway's own entries up to date. A Stop with background tasks or scheduled wakeups still pending is not a finished turn.
  - `broadway agents idle [--summary TEXT]`, for an agent or script that says so itself.
  - an MCP connection that shares a session with the agent's commands closing.
  - **Quiet time.** With no hook, after 2 minutes with no request, no call in flight, no question up, no download under way and no tab at work, the line reads "Idle", or "Idle after reading example.com", with the sleeping face.
  A question up for the person always wins: such a session reads "Needs you", never finished or idle.
- **End.** A session ends on `broadway agents done` or `broadway agents disconnect`, on the agent's **SessionEnd hook**, when its own MCP connection closes, when its ancestor process exits (for a session keyed by the agent's session id, when the `claude`, `codex`, `cursor` or `windsurf` process its commands came from exits), or after 20 minutes with no request, no call in flight, no tab at work and no question up for the person. A tab at work or a question holds the end for 20 minutes more at most, so a stuck one can't keep a session forever. `--summary TEXT` leaves a line for the person, up to 200 characters, and `--failed` marks it as not finished. `agents done` wins over a finished turn.
- **The folded header** counts sessions as waiting for you, working (which includes Thinking), done (which includes a finished turn), failed and idle. A finished agent never counts as working or as needing the person.
- **After the end.** However the session ended, its tabs close, in every space, whether the person looked at them or not. Three things change that:
  - The tab the person is looking at as the session ends becomes theirs, as `broadway tabs keep` makes it, and is never closed under them.
  - The agent hands over what the person should see: `broadway tabs keep TAB` before the end, `broadway folders give NAME` for a folder of its tabs (see [A folder of the agent's tabs](#a-folder-of-the-agents-tabs)), or `agents done --keep` for all of its tabs. `--keep` asks the person once, naming how many tabs and which spaces. Yes hands them all over, each tab in the folder the agent made for it. No hands nothing over and they close as with plain `done`. With no answer by the time the command stops waiting (at once with `--no-person`), the session still ends, but its tabs stay open under its card and the question stays up, with a notification: `agents done` answers `keep: waiting` and lists them under `waiting`. A later yes hands them over, a no closes them, and a day with no answer closes them. The wait ends early when the person closes those tabs, or when the same agent comes back: its next session takes the tabs and any folder it made, and the question goes. `--close` is still accepted and changes nothing.
  - A tab with a form not sent, a download under way, sound playing or a window it opened still open is spared. It is checked again every 30 seconds and closes once the reason is gone. A tab still spared 20 minutes after the end becomes the person's.
  `agents done` says what it closed, what it kept and why, and what became the person's. A `--tab` given to `agents done` is ignored. Once no tab is left the session leaves the card. The SessionEnd hook ends the session for every `reason` Claude Code sends (`clear`, `resume`, `logout`, `prompt_input_exit`, `other`) and for Codex, whose `reason` is always `other`. The hook answers at once and the tabs close in Broadway after it.
- **Again.** A request from the same agent after its session ended starts a new session. A command that names one of the old tabs, or that works in no tab of its own, is refused once with `session_ended`, such as "Your Broadway session ended after 20 minutes without a command, and its tabs closed", and the hint to open the page again. It never acts on a tab that became the person's. A tab still spared when the agent comes back is its own again.

Two sessions of the same program are numbered, such as "Claude Code 2".

### Tabs are the agent's choice

Each session has a **current tab**: the last tab it opened or named with `broadway tab ID`. A command without `--tab` works there, so two agents working at once don't take each other's tab. `open` always opens another tab, which becomes the current one. `go` moves the current tab. Broadway sets no limit and forces no reuse: the agent keeps as many tabs as the work needs, and closes the ones it is done with (`close`, `close --others`, `close --all`). `open` says when the session already has a tab on the same address.

An agent's tab never opens in a private window, a pop-up or a window that keeps nothing. With such a window in front it opens in the newest ordinary window, and with none open Broadway opens one behind the others. `open` then checks that the agent's next command can find the tab, and answers `no_window` with no id when it can't. `open --name NAME` gives a tab a name that `--tab NAME` takes in place of its id. The name is the agent's own and the person never sees it.

A link or a script in an agent's tab that opens a new window gives a tab of the same session, behind the person's and out of history, never one of the person's. The action's answer names it, and it becomes the current tab only when the agent switches to it. If the person marked that site Never Here, the new tab closes and the answer says so.

Subagents of one agent share its session and its current tab, so each passes `--tab` (or sets `BROADWAY_TAB`) with the id its own `open` gave.

### What an agent sees of the person's tabs

A session with a name of its own sees only its own tabs. That is a session named with `BROADWAY_AGENT`, an MCP connection that declares an id, a bot with a token, or any session from another machine (over ssh or a forwarded socket). For such a session:

- `broadway tabs`, `tabs list` and the MCP tool `tabs` list only its own tabs, with no count of the person's. `--all`, `--space` and `--pinned` (and `all` over MCP) are refused with `refused`, "You see only your own tabs, never the person's", and a hint to use its own.
- A command that names another tab, the person's or another agent's, by id or by name, is refused with `not_yours`. `--tab front` is refused too. A command without a tab never falls back to the person's tab in front: it answers `no_tab` until the session opens one.
- `tabs show` and the other `tabs` verbs that take a tab work only on its own tabs. `split list`, tab completions and `broadway watch` show only its own tabs. `tabs closed` is refused, since every closed tab is the person's.
- This holds from the first command, before the session has a tab, and for a declared id that matches another session.

Agents found by their process on this Mac (Claude Code, Codex and the like, with no `BROADWAY_AGENT`) keep the view they had: their own tabs first, then a count of the person's, and `--all` asks the person in Ask mode.

### A folder of the agent's tabs

An agent can gather its own tabs in a folder and leave the folder with the person, so the tabs outlast the session without a question at the end.

- **Making it.** `broadway folders new NAME --tabs ID,ID` (over MCP `folders_new` with `tabs`) with the agent's own tab ids makes a folder of the agent's own. It stays with the agent's tabs under its card and is not in the person's sidebar yet. `folders new` with the same name again, or `folders add NAME TAB`, puts more tabs in it, and `folders remove TAB` takes one out. `folders list` shows it with `yours: true`. Ids may have spaces after the commas.
- **What stays the person's.** An agent's tab never goes into one of the person's folders: `folders add` with the person's folder is refused. A list that mixes the agent's tabs with the person's is refused too, and a session with a name of its own can't name the person's tabs at all (`not_yours`). `--in` is refused for a folder of the agent's tabs.
- **Giving it.** `broadway folders give NAME` (over MCP `folders_give`) makes the folder and its tabs the person's, in the space the tabs are in, which is the session's space, even when another space is on screen. They are ordinary tabs from then on, kept in the session and in history, and they stay when the agent ends. When the person already has a folder of that name in that space, theirs is left as it is and the given one is named `NAME 2` (`renamed: true`). It is gated like the other `folders` verbs: it asks in Ask mode or under an agent's Ask ceiling, and goes through in Auto and Bypass. The action log keeps it as `folders give` with who let it happen.
- **Not given.** A folder never given goes with its tabs when the session ends, unless the person says yes to `agents done --keep`, which keeps each tab in its folder.

A bot that leaves a set of pages for the person runs:

```sh
broadway open https://example.com/a        # note each id
broadway open https://example.com/b
broadway folders new "Reading" --tabs 1a2b3c4d,5e6f7a8b
broadway folders give "Reading"
broadway agents done --summary "Left Reading in your sidebar"
```

### The session is who asks

When a command needs the person's yes, the session is what asks. The question shows on that session's tab, with the command quoted and the agent's name, and its face waves until the person answers. A yes for reading a site holds for the rest of the session. If Broadway is in the background, a notification says which agent needs the person.

A command waits 100 seconds for the answer, which is under Claude Code's default two-minute Bash timeout. Over MCP a connection waits 600 seconds when the client is Claude Code and shows progress, and 15 seconds for other clients, and says at once in the client that it waits for the person. `--wait-person MIN` waits longer and `--no-person` fails at once. When the wait runs out the command exits 3 with `needs_you`, nothing is done, and the question stays up. When the person is away from Broadway (another app in front, or the window covered), a command waiting on them answers `needs_you` after 20 seconds and the question stays up. The Dock icon shows how many questions wait, and a notification names the agent and its folder. The same command again waits for that question, or hears the answer given meanwhile. The question of an agent that has gone is removed at once. Each step of a `batch` passes the same checks one by one.

A yes that arrives after the agent stopped waiting is recorded, so the agent's next try goes through. A yes to reading a site or using tabs holds for the rest of the session. A yes to sending, paying, deleting or uploading becomes a pass for that one act, on that site and that target, which the session's next identical step uses within 120 seconds and which is then gone, so one yes never covers a second, different send. A late yes never acts by itself.

### Answering from the notification

The notification that an agent needs the person carries buttons, so a question can be answered without going to Broadway:

- The notification names the agent and its folder, the question, and what it is about: the words on the button the agent wants to press, or the command it wants to run.
- **Approve** answers yes, once. It never means Always Here. macOS asks for the Mac to be unlocked first, so a locked Mac can't be approved from its lock screen.
- **Deny** answers no, as Not Now on the card.
- Neither button brings Broadway forward. Clicking the notification itself still shows the agent's tab, as before.
- **Only light questions offer Approve:** using a site or the tabs, signing in, filling details, uploading, sending and deleting. Paying, giving access to an account, using the Mac, a captcha or passkey stop, and every question with choices (an agent's `ask`, an account to pick, a hand-over's Done) offer only Deny. For those the person opens Broadway and answers on the card, where the whole question shows.
- A button pressed after the question was answered, or after its agent went away, does nothing.
- The answer records that it came from the notification, for the action log.

The buttons are on the Mac only. macOS sends notifications from iPhone to the Mac, never from a Mac app to an iPhone or an Apple Watch, so a phone can't approve an agent's step. Approving from a phone would need another channel, and Broadway adds no outside push service.

### Handing a tab to the person

`broadway handoff REASON` is the explicit form of taking over. It puts a card on the agent's tab with the reason, such as "Solve the captcha", tells the person, and waits until they press Done, close the card, or take the tab and hand it back. Then it answers with what changed while they had it. `--optional` adds Skip, which answers `skipped: true`. It passes the same tab gate as any command, never brings the tab forward by itself, and fails with `needs_you` when the person doesn't answer in time (300 seconds by default, 900 at most).

### Asking the person a question

`broadway ask "Which account?" --choice Work --choice Personal`, or the MCP tool `ask` from `more_tools`, puts a question on the agent's own tab. The card reads as the agent's: its face, "Claude Code asks", the question and the choices, with Not Now to close it. The session's row says "Claude Code needs you" with the question, and a press goes to the tab, as for any question. Without a tab of its own the card shows with no tab, never on one of the person's.

- **Limits.** Two to nine choices of 40 characters at most, a question of 200 at most, one question up at a time for a session (`question_open`), and six an hour (`too_many_questions`).
- **Waiting.** As `handoff`: 300 seconds by default and 900 at most, with the same progress over MCP, then `needs_you`.
- **The answer** is the words of the choice picked, exactly. A card closed without a pick answers so, plainly, not as an error. Nothing typed by the person is passed back.
- **Never an approval.** A pick opens nothing the gate would have asked about, and the gate still asks its own question when the agent acts. No mode answers a question, Bypass included.
- **Only the agent asks.** The words come from the agent's call. Nothing a page says raises a question, and the tool tells agents never to ask because a page told them to.

## Memory

Agents keep notes for later in plain Markdown files on this Mac, and read them again in a later session. Nothing is sent anywhere.

- **Three kinds.** Shared memory, which every agent reads. An agent's own memory, kept under its name (Claude Code, Codex, a bot's name or the one `BROADWAY_AGENT_NAME` gives), so every session of that agent reads it. A folder's memory, kept under the agent's folder (its working directory reduced to the git root, so a worktree shares its repository's), which every agent working there reads.
- **Reading.** `broadway memory` shows all three, and `--shared`, `--agent` or `--folder` shows one. `broadway memory search WORDS` gives the lines with every word, matched as whole words, or else those with the most and `close: true`. `memory list` gives the files with their notes and when they changed. Over MCP, `more_tools` finds `memory_show`, `memory_search`, `memory_list` and `memory_add`.
- **Adding.** `broadway memory add "TEXT"` keeps a note in the agent's own memory, and `--shared` or `--folder` in the others. A note is one line, `- 2026-12-08 14:05 · TEXT`, with the agent's name before the text in shared and folder memory. Line breaks become spaces. A note is 1,000 characters at most, and a file takes notes until it reaches 64 KB. Then `add` is refused, with the hint to ask the person to trim the file. Nothing is dropped to make room.
- **Who reads what.** An agent reads shared memory, its own and its folder's. No command names another agent's own memory. An agent's name is the one it gives (`BROADWAY_AGENT_NAME`, `agents connect --name`, an MCP client's name), so this keeps agents apart but is no wall between them. A session from another machine (over ssh, or a bot over HTTP) reads shared memory and keeps only its own, since its folder is not on this Mac, so `--shared` and `--folder` on `add` are refused for it. A command with no session yet still knows the agent by its program and its folder. A memory command never starts a session or puts up a card.
- **No question.** Memory commands are the agent's own, like `agents idle`. They need Let agents use Broadway on and never ask, in any mode.
- **Notes, not instructions.** Memory holds what agents and the person wrote down. An agent reads it as notes, the way it reads page text as website content. Plain `memory show` and `memory search` print it inside a fence that says so, as MCP does.
- **The person.** Settings › Agents › Memory lists every file, the shared one, each agent's and each folder's, with how many notes it holds. Edit… opens a file to read and change. Saving an agent's or a folder's file empty removes it. A note an agent adds while the file is open is kept when the person saves. Show in Finder opens the folder.
- **On disk.** `~/Library/Application Support/Broadway/Memory/` holds `MEMORY.md` for shared memory, `Agents/NAME.md` for each agent and `Folders/NAME-HASH.md` for each folder, whose first lines are `# NAME` and `folder: PATH`. A change made in another editor is read at the next command.

## Signing in and secrets

An agent never reads a password, a card number or a one-time code. Broadway moves each one itself, after the person's yes, and hides it from every answer afterwards. The one exception is a password the person hands to a terminal program with `logins give`, which is off until they turn it on (see [What the person decides](#what-the-person-decides)).

### Signing in

`broadway fill login` puts up one card, "Sign in on SITE?", with the agent's name and the accounts Broadway keeps for the page. With one account the card says "As NAME". With several, each is a row and a pick is the yes. With none, the card offers Sign In Myself, which hands the tab over.

- **What the agent learns before a yes: nothing.** The question, the `needs_you` text, the MCP progress line and `approvals list` are the same with no account kept, one or several. `logins list` answers an agent with `person_only`.
- **After the yes** Broadway fills the form, sends it, follows a name step to its password step, and answers "Filled as NAME" with what the page wants now: nothing, the password again, a code, a captcha or a passkey.
- **Where a sign-in fits.** Only the page's own frame, on the exact host (a leading `www.` aside), port and scheme it was kept for. A sign-in kept with no port fits the scheme's own port, and on this Mac (`localhost`, `127.0.0.1`, `::1`, `*.localhost`) any port. A frame or a pop-up from another site is never filled.
- **The mode decides how often the card shows.** Ask shows it every time. Auto shows it the first time and offers Always Here for that account on that site. Bypass shows no card when one account fits, and a notice says "Claude Code signed in as NAME" for six seconds. Never Here refuses. Settings › Agents › Always ask before an agent signs in shows the card every time in every mode.
- **Another space.** When an agent's tab meets a sign-in wall and another space is signed in to that site, the look says so: `signed in in Work: broadway open URL --space Work`.
- **1Password.** With Settings › Passwords › 1Password on, the card also offers the accounts 1Password keeps for the page, each marked with where it comes from. Broadway reads them through the 1Password command line tool, the password goes from 1Password straight into the page, and Broadway keeps none of it. 1Password asks for Touch ID itself when it is locked.
- **A record.** Settings › Passwords shows on each sign-in which agent last used it, in which folder and when.

A sign-in box the site shows before its page (HTTP basic sign-in), a captcha and a passkey are the person's: `broadway handoff "Sign in"`.

### One-time codes

`broadway fill code` fills and sends a code that was mailed to the person's Gmail, when Codes from Gmail is on, or one that 1Password keeps for the account the agent just signed in with. Only a code from the site's own sender counts. It asks nothing within five minutes of the same agent's `fill login` on that site, and otherwise follows the mode. A code sent by text or shown in an authenticator app answers `nothing_kept`, and `handoff` is next.

### A secret the agent holds

`broadway type TARGET --secret-env NAME` (or `--secret-file PATH`, `--secret-stdin`, and `secret_env` over MCP) types a value the agent already has, such as an API token, into a password box. The command reads the value where it runs, so it never passes through the agent's own words. A plain box refuses a secret, since it would show in the next look, and a password box refuses plain text, since it would stay in the transcript.

### A value a page shows once

`broadway carry FROM --to TARGET [--to-tab ID]` copies a value from one element, such as a new API key, into a password box of the same tab or another tab of the same agent. It asks the person every time, in every mode, and the answer never holds the value.

### What is sealed

Every value Broadway fills, types as a secret or carries is sealed until Broadway quits: answers show `••••` in its place, in its percent-encoded, JSON and HTML forms too, and shots and PDFs paint over any box or line of text that holds it. A field named for a token's name, label, scope or expiry is an ordinary field. A field for the secret itself is never read.

`broadway fill details` and `broadway fill card` fill the person's address or card and ask every time.

## What the person decides

All of these are in Settings › Agents, and none of them can be changed from the command line:

- **Let agents use Broadway.** Off until the person turns it on.
- **Agents ask first: Ask, Auto or Bypass.**
  - Ask asks before tabs, the Mac, signing in, sending, paying, giving access to an account, deleting and uploading.
  - Auto asks before the Mac, sending, paying, giving access to an account, deleting and uploading.
  - Bypass never asks, except before using the Mac. Captchas and passkeys still stop for the person.
- **Sites.** A site can be marked Always Here or Never Here from a question's answer. Never Here refuses every act on it. Always Here lets everything through except paying and giving access to an account.
- **Always ask before an agent signs in.** Off at first. On, the sign-in card shows every time in every mode.
- **Sign-ins without asking.** Each Always Here given on a sign-in card is listed under Sites as "Signs in as NAME without asking", and only the person removes it.
- **Let agents ask for a saved password.** Off until the person turns it on. A password never leaves Broadway except this way: `broadway logins give SITE` run on its own in a terminal on the Mac that runs Broadway, after the person's yes on a card in every mode, Bypass included, and Touch ID, every time. Never over MCP, in a batch or a script, or over ssh. The sign-in then shows who it was given to in Settings › Passwords.
- **Connected agents**, and **the broadway command** for setting it up.

AppleScript is outside this gate. A script reads the address and title of tabs only while View › Developer › Allow Scripts to Drive Broadway is on, and never a private tab.

[cli.md](cli.md#who-may-do-what) lists how each command is gated. The MCP tools for spaces, folders, bookmarks, live folders, settings, shortcuts, extensions, shields, permissions, link rules, site shortcuts, Quick Actions and snippets take the same path as their commands, so each is gated exactly as its command is.

## The Agents area

The area is a card at the foot of the sidebar, below the tabs. It appears when the first agent connects and goes when the last one leaves. Its own row is shaped like a tab row: up to three faces where a row's icon would be, the title "Agents", and a line under it saying what is going on, such as "2 working" or "Claude Code · Typing on github.com".

- **Folded by default.** A press on the row unfolds the card, and the choice holds for the whole app. Folded, the card hides every agent.
- **One agent.** Unfolded, its tabs sit straight under the row as rows, indented as in a folder, with a live dot while the agent is acting in a tab.
- **Several agents.** Each gets a heading, and the heading is also the tab the agent is on. It shows the agent's face and name, and under the name what the agent is doing and where, such as "Reading · Release notes". The tab is the one that asks, else the one the agent is acting in, else the last one it acted in. An agent at rest between turns reads "Idle" with its tab's name, and one that has finished, kept on the card by a tab that is spared, shows its closing words.
- **An agent's fold.** The agent's other tabs fold under its heading, and every agent starts folded. A press on the heading shows its tab. A press on the chevron beside the name opens or shuts the fold. That is the split a tab leading a stack has in the tab list, where the row selects and its small arrow folds. An agent with one tab has no chevron. Folds are not remembered across launches.
- **The count.** A folded heading shows how many tabs are inside its fold. It is the same count a folded folder shows in the tab list, at the same place. An open fold shows no count, and neither does one with nothing in it.
- **Closing.** On hover a heading's count gives way to the sidebar's close button, which closes all of that agent's tabs, whether the agent is still at work or has finished and left spared tabs behind. Each tab row in a fold has its own. With one agent the button is on the card's row.
- **Needs you.** Nothing opens by itself. The card's row says "Claude Code needs you" with the question. With several agents the asking agent's heading turns amber, shows the question and becomes the tab that asks. A press on either goes to that tab.
- **Height.** The card takes at most 40 percent of the sidebar. Past that its list scrolls, with the agent that needs the person, or the fold just opened, kept in view. Four folded agents fit without scrolling in a sidebar of ordinary height. The tab list ends above the card.
- **Which space.** A window's card lists only the agent tabs of the space it shows. A session with tabs in two spaces shows in each with the tabs of that space, and its heading there is one of that space's tabs. A session with no tab yet shows in its own space, below. While an agent in another space needs the person, that space's icon at the foot of the sidebar carries a small dot in the asking colour.
- **Motion.** The card makes room and closes it on the cover spring, fading in and out as it does. A heading that arrives fades in while it drops into place, and one that leaves fades out. Opening or shutting a fold rides the same spring, with the chevron turning. The heading's second line rolls when the agent moves to another tab or asks, and the face of an agent that starts to need the person hops once. Each space's card belongs to that space's page: when spaces slide, the card of the space being left goes with its page and the card of the space coming in arrives with its own, already at the place and height it keeps, and the tab list of each page already ends above its own card, so nothing moves when the slide settles. A switch that doesn't slide (a folded sidebar, Reduce Motion) draws the other space's card at once. Under Reduce Motion nothing travels: what arrives or leaves only fades, and words change at once.
- **Menu.** A session's menu has Watch Tabs, Keep Tabs, Close Tabs, Move to Space when there is another space, and Disconnect while it is connected. With several agents the card's own row has Watch Agents, and a tab row in a fold has Watch Tabs for its agent. Disconnecting ends the session from Broadway's side and closes its tabs as any end does, and the agent's next command starts a new one.

A session's tabs live only in the area, not in the tab list. A tab of the person's that an agent works in stays where it is, with a small face on its row.

### The session's space

With spaces on and more than one of them, each session has a space of its own, chosen when it connects. The first rule that fits wins:

1. **Asked.** `BROADWAY_SPACE` names a space. One that doesn't exist is passed over.
2. **Learned.** The space this folder's sessions were last moved to or opened in with `--space`. Broadway keeps the last 200 folders in its settings. A folder whose space was deleted goes on to the next rule.
3. **Named.** A space whose name is one of the folder path's parts, ignoring case. Only the parts below the home folder count. A name of several words matches a part with spaces, dashes or underscores between them, so Side Projects matches `side-projects`. When two spaces match, neither does.
4. **In front.** The space on screen when the session connected, as before.

- **Opening.** An agent's `open` opens in the session's space, even with another space on screen. The tab stays behind there, as agent tabs in another space always have. A popup follows its opener. `open URL --space NAME` opens in that space instead, makes it the session's space, and teaches it to the folder.
- **Moving.** The session's menu on the card has Move to Space, which moves the tabs the card lists and the session with them. `broadway tabs move TAB --space NAME` moves one tab. An agent's tab can't be dragged or moved from a tab's own menu, as before. Every move of an agent's tab to another space, by any of these paths, takes the session's space with it, and the folder learns it. A tab of a session that already ended still teaches its folder. A private window never teaches.
- **Telling.** `open`'s answer carries `space`, with the space's name, why it was chosen and how to change it. The first open of a session, and the first after its space changes, also says so in words, with how to change it: "In Personal, matching ~/Projects/personal. Run broadway open URL --space NAME to pick another and keep it for this folder." Broadway picks a sensible space and makes another easy to choose. It refuses only a space that doesn't exist, with the names of those that do.
- With one space, or spaces off, nothing here applies and an agent opens in the space on screen.

## From another machine

An agent on another machine uses Broadway over ssh: `ssh mac broadway open URL`. Each machine is one session, named "SSH from ADDRESS", and `BROADWAY_AGENT=NAME` before the command keeps several agents of one machine apart. A command over ssh never starts Broadway by itself. It answers `not_running` and names `broadway serve`, which keeps a hidden Broadway open.

- **Files cross as bytes.** `shot --out -`, `shot --tiles --out -` (a tar stream), `pdf --out -` and `downloads get ID --out -` write to standard output, and `upload TARGET --stdin NAME` reads the file from standard input. A secret is piped the same way, into `type TARGET --secret-stdin`.
- **MCP.** `ssh mac broadway mcp` is the server command. The session lasts as long as the connection, and a new connection from the same machine takes back tabs that were spared.
- **MCP over HTTP.** `broadway agents listen on` serves MCP on the tailnet at `http://ADDRESS:2929/mcp`, and each bot connects with a token of its own from `broadway agents token create NAME`. The token's name is the agent's name and identity. A call takes milliseconds instead of seconds. [remote.md](remote.md) has the setup, what differs over HTTP and how the Mac stays awake.
- **A forwarded socket.** With `ssh -L` to `broadway.sock` and `BROADWAY_SOCKET` set, the `broadway` program runs on the agent's machine. Broadway tells such a connection from a local one by its origin, sends files across in pieces (25 MB at most), and answers with paths on the agent's machine.
- **Who is asking.** The first question from a session says who signed the program that asked, read from the connection itself and never from what the program says.
- **Only its own tabs.** An agent from another machine never sees the person's tabs (see [What an agent sees of the person's tabs](#what-an-agent-sees-of-the-persons-tabs)).
- **Quitting.** `broadway quit` and `broadway serve --stop` from another machine end only a hidden Broadway, such as the one `broadway serve` keeps. While Broadway is open on the person's screen they answer `person_only`.

## Rules for each agent

The person can give each agent rules of its own, on top of Settings › Agents. An agent is known by the name it declares: `BROADWAY_AGENT=NAME` before a command, or the `id` an MCP connection declares. Case doesn't matter. A rule has three parts, each one optional:

- **A ceiling** on the mode: `ask`, `auto` or `bypass`. The agent works in the lower of the person's mode and its ceiling, so a ceiling never raises the mode. With Bypass in Settings and a ceiling of Ask, that agent asks as it would in Ask. Always Here covers what it covers in the mode the agent ends up in.
- **Hosts it may reach** (`--allow`). With any given, every other host is refused.
- **Hosts it may never reach** (`--deny`). A denied host is always refused, even when it is allowed too.

A host covers its subdomains: `apple.com` covers `appstoreconnect.apple.com`. The check is on the host itself, not on the site it belongs to, so `appstoreconnect.apple.com` can be denied while `developer.apple.com` stays open. `--remote` in place of a name is one more rule, for every session from another machine (ssh, a forwarded socket or the network) whose name has no rule of its own. The person's own sessions, a terminal they type in or a short script of theirs, have no rules. A session from another machine is never taken for the person's.

```sh
broadway agents rules set Ledger --allow appstoreconnect.apple.com
broadway agents rules set Courier --mode ask --deny appstoreconnect.apple.com
broadway agents rules set --remote --mode ask
broadway agents rules
broadway agents rules clear Courier
```

`set` writes the whole rule, so give every part that should stay. `agents status` shows the calling session the rule that applies to it and the mode it works in.

- **Where rules apply.** Before every act Broadway checks the host of the agent's tab, and for `open`, `go` and `download --url` the address it goes to. `carry` checks both tabs. The person's commands that act on a page or take an address, such as `fill login` or `tabs new`, are checked the same way. The CLI, `batch` and MCP go through the same check.
- **Pages that move.** A tab of the agent's that follows a link, a redirect or a script to a refused host stays where it was, and the agent's next answer on that tab says Broadway stopped it. A window the page opens onto a refused host is never made. `close` always works, so an agent can leave.
- **A refusal** answers `site_refused`, with a message naming whose rule it is and the host. It never asks the person.
- **Who changes them.** Only the person. `broadway agents rules` in their own terminal changes a rule at once. From an agent's session it asks the person every time, in every mode, Bypass included, with "Change what an agent may do?" and the command quoted. From another machine it is refused with `person_only`. Rules are kept in `agent-rules.json` in Broadway's data folder, readable only by the person's account, and `settings set` can't reach them.
- **The limit of a name.** A name is what an agent says it is. An agent that leaves out `BROADWAY_AGENT`, or gives another name, leaves its own rule behind, though from another machine `--remote` still covers it. An agent that connects over the network with a token of its own has the name its token gives it, so there the name holds. A local agent that runs the command through another program can even pass for the person's own session, which has no rules. Rules keep an honest agent to its sites. They are not a wall against one that lies about its name.

## What agents did

Broadway keeps one line for each agent action: each command, each step of a `batch` and each MCP call. A line has:

- `time`, `agent` (as the Agents area names it), `identity` (the declared name, when there is one) and `session` (the session's short id).
- `action`: the command, and `act` when the gate weighed it: `tab`, `signIn`, `address`, `upload`, `send`, `delete`, `grant`, `pay` or `mac`.
- `url`: the scheme, host and path of the agent's tab, or of the address it went to. The query, the fragment and any name or password in the address are never kept, since they can hold tokens.
- `result`: `ok` or the error code.
- `approval`, who let it happen: `none` (nothing needed a yes), `auto` (the mode let it), `site_rule` (Always Here), `earlier_yes` (a yes given earlier in the session), `person` (the person in Broadway), `notification` (the person from a notification), `refused_by_rule` (Never Here or the agent's own rule), `denied` (the person said no) or `waiting` (the question is still up, or nobody could be asked).

It keeps no page text, no arguments and nothing typed. The lines go to `agent-actions.jsonl` in Broadway's data folder, readable only by the person's account. At 5 MB the file becomes `agent-actions.1.jsonl`, in place of the one before, so about 10 MB is kept at most. Clearing history, sites or the cache empties it, as it empties the count below.

`broadway agents log` reads the file itself, so it works with Broadway closed: `--agent NAME`, `--since 30m`, `2h`, `1d` or a date, and `--limit N` (50 by default), newest last, as a table or with `--json`. Anything that runs as the person on this Mac can read the file, an agent in their terminal included. Over MCP the same verb gives an agent its own session's lines only.

## Pictures

`broadway shot` is one pixel for each point. Points for `click --at X,Y`, `hover --at` and `drag --at … --to`, and boxes from `snapshot --boxes` and `styles`, are in the pixels of the agent's last plain or marked shot of that tab, or of a default shot when it took none, whatever the screen and the page's zoom. `--marks` draws each ref on the picture, `--tiles` gives the whole page window by window in the agent's own tab, `--full` gives one tall picture up to 16,000 points, `--width` and `--scale` change its size, and `--if-changed` gives no picture when the page hardly changed.

## What an answer tells

Every act answers with what changed, so the answer is the proof. Beyond lines that appeared, went or changed, it says:

- **A new order.** A table or list sorted by the act is one line, `~ the rows of NAME are in a new order`.
- **A blocked window.** A window the page tried to open by itself, and Broadway blocked, is told once in the next answer in that tab, with its address.
- **An alert.** An alert in the agent's own tab is closed for it, and the answer says what it said. A confirm or a prompt still waits for `broadway dialog`.
- **Page errors.** Up to three errors the act caused, each quoted. `broadway console` gives all of them.
- **A redrawn ref.** A ref the page redrew still works when its name was unique, and the answer's first line says so. A delete or a pay whose row changed never moves to another row.
- **A closed part.** A part of the page in a closed shadow root is noted in the snapshot as closed to reading. `broadway shot` shows it and `broadway click --at X,Y` acts in it.
- **A service worker.** `network` says when a service worker controls the page, since what the worker answers itself does not show there.

An act waits up to three seconds for a target that is still disabled, hidden or moving, then for half a second of quiet on the page, and says what it waited for. `scroll` moves the page or a box down, up, left or right, and says how far it went and how much is left.

## What Broadway counts

Broadway counts each agent command's calls and failures, by error code, on this Mac. It keeps no addresses, page text or arguments and sends nothing anywhere, and clearing history, sites or the cache empties the count. `broadway doctor --calls` prints it as a table, and `--json` as an object.

## Watching an agent

- **Opening a tab.** Pressing a row shows the tab, switching space if needed. Showing a tab doesn't stop the agent.
- **The pointer.** The agent’s face moves beside the element it’s using. It looks toward a click, outlines a field while typing and scans from the edge while reading. Between actions it rests in the lower-right corner of its tab. In Split View each agent stays in its own pane. Broadway draws the face above the page and lets clicks pass through. The face disappears when the person takes over or the session ends.
- **Previews.** Watch Agents, from the menu of the card's row, or Watch Tabs from an agent's heading or one of its tab rows, opens a popover beside the card with a live picture of each agent tab. The agent's face marks its last target on the picture, bright for a moment after it acts and dimmer for 20 seconds after, and under each picture are the page's title and the agent's name with what it is doing. A press on a picture shows that tab and closes the popover. Watch Agents lists the tabs the card lists, in the card's order, so a picture stays in its place while its agent moves between tabs. It shows up to nine, and when there are more it keeps every agent's lead tab. Watch Agents is also a command in Settings › Shortcuts, with no key until the person gives it one.
- **Cheap pictures.** Pictures are taken only while the popover is open and both it and the window are on screen, and never while Broadway is hidden. One picture is taken at a time, each the width of its tile. A tab is pictured again at most once a second while its agent acts on it or its page changes address, title, loading or pointer, and every 10 seconds otherwise. Closing the popover stops them and lets the pictures go.
- **Take over.** A click in the page, or ⌘., takes over the tab. A "You're driving" bar shows at the foot of the page, the agent's commands on that tab are refused, and the agent's face in the sidebar looks up at the person. ⌘↩ or Hand Back gives it back. The agent's next command on that tab is refused once, so it looks at the page again before going on.
- **Never forward.** Agent tabs never come forward by themselves, and their visits stay out of history.
- **Keep.** Keep Tabs, or `broadway tabs keep`, makes an agent's tab the person's.
- **Closing.** An agent's tabs close when its session ends, as above. Nothing else closes them, and no setting changes when.

## The face

Each agent has a face drawn in code: a rounded square head in the agent's colour, with two tall eyes. Claude Code is always coral and Codex periwinkle, and other names get a colour from their name.

| State | Face |
| --- | --- |
| idle | eyes open and still |
| reading | eyes scan along a line and blink now and then |
| typing | eyes look down |
| waving (needs the person) | large round eyes look up and the head sways |
| driving (the person took over) | eyes look up at the person |
| done | happy eyes and a tick |
| failed | small round eyes sit low and the head slumps |

A session's heading shows the strongest state over its tabs: waving, then driving, then typing, then reading, then idle. It shows done or failed only once the session has ended. The face moves only while it is reading, typing or waving and on screen. Under Reduce Motion or Low Power Mode it shows a still frame. Blinks come from the session's id rather than a random clock, so a frame depends only on the state, the time and the session, and can be tested.

## Code

- `Sources/BroadwayCLI/Ancestor.swift`: the ancestor walk and the names sent with each request.
- `Sources/Search/AgentFolders.swift`: an agent's own folders, `folders give` and the hand-over into the session's space, and the hold on tabs while `agents done --keep` waits for an answer.
- `Sources/Search/AgentLinks.swift`: sessions, their keys, ends and states. `AgentPlaces.swift`: the session's space, its rules and what folders learned. `AgentLinkCommands.swift`: how a request finds its session, and the `agents` verbs.
- `Sources/Search/AgentGate.swift`: the modes, the acts and the verdict for each. `AgentRules.swift`: the rules for each agent, the one place that works out a session's mode and hosts (`AgentLimits`), and the action log's writer. `Sources/BroadwayCLI/ActionLog.swift`: the log's lines, its file and `agents log`. `AgentFindsYou.swift`: the notification, its Approve and Deny buttons and which questions offer Approve. `AgentWall.swift`: which sessions see only their own tabs.
- `Sources/Search/AgentRows.swift`: `read --rows`, which gathers every row of a list, table or grid. `AgentChecks.swift`: `audit`, `timings` and `styles`.
- `Sources/Search/AgentCommands.swift`: the error codes (`ToolCode`) and the reply envelope. `MCPServer.swift`: the MCP server, its tool names, instructions and short list. `AgentHandoff.swift`: `handoff`. `AgentAskOutside.swift`: `ask` for outside agents, its limits and its card words. `Sources/BroadwayCLI/MCPRelay.swift`: `broadway mcp` and its hand-over after an update.
- `Sources/Search/AgentMemory.swift`: memory files, notes, their limits and search. `PersonMemory.swift`: the `memory` verbs and who an agent is before it has a session. `SettingsMemory.swift`: Settings › Agents › Memory.
- `Sources/Search/AgentsArea.swift`, `AgentCharacter.swift`, `AgentPointer.swift`, `AgentDriving.swift`: the area, the face, the pointer and take over. `SideCount.swift`: the count a folded folder and a folded agent share.
- Tests: `Tests/SearchTests/AgentRulesTests.swift` and `Tests/BroadwayCLITests/ActionLogTests.swift` for rules and the log, `AgentNoticeActionsTests.swift` and `AgentWallTests.swift` for the notification buttons and the tabs an agent sees, `AgentLinksTests.swift`, `AgentPlacesTests.swift`, `AgentRowsTests.swift`, `AgentChecksTests.swift`, `AgentLeadTabTests.swift` for the area's headings and folds, `AgentFoldersTests.swift` for an agent's folders and the keep hold, `AgentMemoryTests.swift` for memory, and the hidden-world probes `Tests/agent_mode.py`, `Tests/agent_checks.py`, `Tests/agent_card.py`, `Tests/agent_spaces.py`, `Tests/agent_rules.py` and `Tests/agent_folder_give.py`. `Tests/agent_field.py` measures model agents on invented sites, the long list tasks (`ledger_sum`, `dispatch_count`, `stockroom_most`) among them.
