# tb-agent

Makes sure a tmux session is running Claude, Codex or Grok with permission
prompts bypassed. It then does one of two things:

- **Default:** waits until the agent is idle at its input box and prints one
  JSON object.
- **`--attach`:** attaches your terminal to the session.

It can also send the agent a prompt once it is ready.

```
tb-agent SESSION {claude,codex,grok} [options] [-- AGENT_ARGS...]
```

Plebian-OS provides `/usr/bin/tb-agent` in `plebian-os-tools`. The provider
CLIs are separate. Use only trusted workspaces and authorized tasks.
Treat prompts, logs and diagnostic output as private.

## Quick start

```bash
# Launch a fresh subagent with a brief on standard input
tb-agent lint codex --new -C ~/project --prompt - < brief.md

# Start Claude in ~/project (or find it already running) and wait until ready
tb-agent review claude -C ~/project

# Same, then give it work
tb-agent review claude -C ~/project --prompt 'Review the latest commit'

# Wait for that work to finish
tb-agent review claude

# Open the session in this terminal
tb-agent review claude --attach
```

## Options

| Option | Default | Meaning |
|---|---|---|
| `-p`, `--prompt TEXT` | none | Send this once the agent is logged in, loaded and idle. `-` reads stdin. |
| `--expect-pane %ID` | none | Watch only an existing worker pane. Used by `agent-session` to avoid restarting a worker that has exited. |
| `--new` | off | Require a fresh session. A name collision returns `conflict` without sending input. |
| `-a`, `--attach` | off | Attach this terminal once the agent is up. Needs a real terminal. Prints no JSON on success. |
| `-C`, `--cwd DIR` | see below | Directory to launch the agent in. |
| `--timeout SECS` | `0` (no limit) | Give up after this long in total. |
| `--stall SECS` | `60` | Give up after this long without a screen it recognizes. |
| `--settle SECS` | `2` | How long the agent must stay idle to count as ready. |
| `-- ARGS...` | none | Everything after `--` goes to the agent's command line. |

Without `-C`, a new session starts in your current directory, and an existing
shell keeps its own directory. `-C` and `-- ARGS` only matter when the agent is
being launched; they do not change one that is already running.

```bash
tb-agent review claude -- --model claude-opus-5-5 --effort medium
tb-agent review codex -- -c model_reasoning_effort=high
```

## What it does with the session

| What it finds | What it does |
|---|---|
| No such session | Creates it with `tb new` and launches the agent |
| The agent already running | Launches nothing; waits for it to be idle |
| An idle shell | Clears any half-typed line and launches the agent there |
| A different agent, or another program | Reports `conflict`; types nothing |

Claude is launched with `--dangerously-skip-permissions`, Codex and Grok with
`--yolo`. An agent that was already running keeps the flags it was started
with; check `permissions_bypassed` in the JSON.

In a session `tb-agent` created, the pane drops to a shell when the agent
exits. Running `tb-agent` again relaunches the agent there.

## Prompts it answers for you

| Agent | Prompt | Answer | Name in `handled` |
|---|---|---|---|
| Claude | Trust this folder | Yes | `folder_trust` |
| Claude | New MCP servers in the project | Enable | `mcp_server_trust` |
| Claude | Bypass Permissions warning | Accept | `bypass_permissions_notice` |
| Codex | Trust this folder | Trust | `folder_trust` |
| Codex | Hooks need review | Trust all | `hook_trust` |
| Codex | Update available | Skip | `update_skipped` |
| Grok | Trust this directory | Yes | `folder_trust` |

**Only use it on directories you trust.** Accepting these lets the project's
own hooks and MCP servers run commands, and the agents remember the decision.

Login screens are never answered. It stops with `login_required` and leaves the
session open. Attach with `tb attach SESSION`, sign in, then run it again.
Claude's first-run theme picker counts as a login screen.

## Sending a prompt

```bash
tb-agent review codex --prompt 'Fix the failing tests'
tb-agent review codex --prompt - < brief.md
git diff | tb-agent review claude --prompt -
tb-agent review grok --attach --prompt 'Explain this repo'   # send, then attach
```

- If the agent is busy, the prompt waits until it is idle.
- Multi-line text arrives as one message.
- If the input box already holds unsent text, nothing is sent. You get
  `needs_attention`, with that text quoted in `message`.
- `--prompt -` cannot be combined with `--attach`, which needs stdin to be your
  terminal. Use `--prompt "$(cat brief.md)" --attach` instead.
- `prompt_sent` means the agent accepted the message, not that the work is done
  or that the request succeeded. Run `tb-agent SESSION AGENT` again to wait for
  it to finish.

## JSON output

```json
{
  "ok": true,
  "state": "ready",
  "idle": true,
  "ready": true,
  "message": "claude is idle and ready in session review",
  "session": "review",
  "agent": "claude",
  "created": true,
  "launched": true,
  "prompt_sent": false,
  "handled": ["folder_trust"],
  "pane": "review:0.0",
  "pid": 865170,
  "cwd": "/work/project",
  "permissions_bypassed": true,
  "waited_seconds": 5.3
}
```

| Field | Meaning |
|---|---|
| `ok` | It did what you asked |
| `state` | See the next table |
| `idle`, `ready` | The agent is waiting for input. Both false after `--prompt`, because it is now working |
| `message` | One-line explanation |
| `created` | This run created the tmux session |
| `launched` | This run started the agent |
| `prompt_sent` | The `--prompt` text was submitted |
| `handled` | Prompts answered during this run |
| `pane`, `pid`, `cwd` | Where the agent is running. Missing if it was never found |
| `permissions_bypassed` | The running agent has its bypass flag |
| `waited_seconds` | Total time taken |
| `screen` | Last lines on screen; only on some failures |

### States and exit codes

| Exit | `state` | Meaning | What to do |
|---|---|---|---|
| 0 | `ready` | Idle at its prompt | |
| 0 | `prompt_sent` | Prompt submitted | |
| 1 | `error` | Agent not installed, exited, or tmux failed | Read `message` and `screen` |
| 2 | (no JSON) | Bad arguments | Read the usage text on stderr |
| 3 | `login_required` | Not signed in | Attach, sign in, run again |
| 4 | `needs_attention` | Unrecognized screen, or a prompt could not be sent | Attach and look |
| 5 | `timeout` | `--timeout` ran out | Wait longer; the agent is left running |
| 6 | `conflict` | Session is in use by something else | Pick another session name |

Ctrl-C exits with 130. No failure closes the session.

## Using it in scripts

```bash
# Give an agent a job and wait for it to finish
tb-agent job codex -C ~/project --prompt - < brief.md >/dev/null &&
  tb-agent job codex --timeout 3600 >/dev/null &&
  tb capture job -n 60

# React to the result
out=$(tb-agent job claude -C ~/project)
case $? in
  0) echo "ready in $(jq -r .pane <<<"$out")" ;;
  3) echo "sign in first: tb attach job" ;;
  *) jq -r .message <<<"$out" ;;
esac

# Start several at once, each in its own session
for a in claude codex grok; do
  tb-agent "review-$a" "$a" -C ~/project --prompt - < brief.md &
done
wait
```

## Troubleshooting

**`needs_attention` with no input prompt.** The agent is showing something
`tb-agent` doesn't know, such as a question or a new dialog. `screen` has the
text; `tb attach SESSION` lets you answer it.

**It stopped recognizing an agent after an update.** It identifies screens by
their text. The patterns are in `prompt_state`, `LOGIN` and `DIALOGS` in the
script. Inspect the session before retrying after a UI change.

**`conflict`, but the session looks like a shell.** The shell has a background
or suspended job. Finish it, or use another session name.

**Codex says ready, then the prompt fails.** Codex only checks its credentials
when it sends a request, so an expired login can still look ready.

**Attaching inside tmux.** It switches your current tmux client to the session
instead of nesting. Return with `tmux switch-client -l`.

## Limits

- Linux only (it reads `/proc`), and it needs `tb`, `tmux` and Python 3.
- If one session runs the same agent in several panes, it uses the first.
- It matches agents by command name, so one started under another name is not
  found.

Related: `agent-session` starts a fresh run with a saved receipt and logs, in a
Kilix pane, in the background, or in tmux with `--tmux`. Its interactive tmux
runs use `tb-agent` for trust prompts and prompt delivery. `agent-update`
installs or updates the agent CLIs. See `agent-session.md` and `agent-update.md`.
