# agent-session

Starts one new Codex, Claude, Grok, MiniMax or Gemini run and keeps a record of
it: the prompt, the exact command, the output and how it ended. Permission
prompts are always bypassed.

```
agent-session PROVIDER [options]
agent-session --batch FILE [--stagger SECS] [--tab-name NAME] [--dry-run]
```

Plebian-OS provides `/usr/bin/agent-session` in `plebian-os-tools`. The provider
CLIs are separate. Use only trusted workspaces and authorized tasks.
Treat prompts, logs and diagnostic output as private.

To reuse a session that may already be running, use `tb-agent` instead (see
`tb-agent.md`). `agent-session` always starts a new one.

Run directories use `$XDG_STATE_HOME/agent-session/runs` when set to an
absolute location. Use `--log-root` to select another directory. The
`--dry-run` preview includes `executable_found` and works before the
provider or its key file is installed.

## Quick start

```bash
# Headless: do the task, write logs, exit. Opens in a Kilix pane.
agent-session codex -C ~/project -f brief.txt

# The agent's normal interactive screen, in a Kilix pane
agent-session claude -i -C ~/project

# Interactive, in a tmux session called "review", with a first prompt
agent-session claude -i --tmux --name review -C ~/project -f brief.txt

# See what would run, without starting anything
agent-session codex -C ~/project -p 'Fix the tests' --dry-run
```

## Two choices to make

### 1. Headless or interactive

| | Headless (default) | Interactive (`-i`) |
|---|---|---|
| What you see | Raw JSON events | The agent's normal screen |
| Prompt | Required | Optional |
| When it ends | When the task is done | When you quit the agent |
| Output saved | Yes | No, only the prompt and the run record |

### 2. Where it runs

| Option | Where | Returns |
|---|---|---|
| none, or `--tab` | A Kilix pane, up to eight per tab | Once launched |
| `--new-tab` | A Kilix pane in a new tab | Once launched |
| `--tmux` | A new tmux session | Once launched (see below) |
| `--foreground` | This terminal | When the agent exits, with its exit code |
| `--background` | No terminal; headless only | Once launched |

Use only one of these.

## Options

| Option | Meaning |
|---|---|
| `-C`, `--cwd DIR` | Existing directory to work in. Default: current directory |
| `-p`, `--prompt TEXT` | The task |
| `-f`, `--prompt-file FILE` | Read the task from a file; `-` reads stdin |
| `-i`, `--interactive` | Open the agent's normal screen |
| `-m`, `--model MODEL` | Model, passed to the agent as given |
| `-e`, `--effort LEVEL` | Reasoning effort, passed as given |
| `--name NAME` | Pane title, and the tmux session name with `--tmux` |
| `--tab-name NAME` | Kilix tab to group panes in. Default: `agent-sessions` |
| `--attach` | With `--tmux`: open the session in this terminal |
| `--log-root DIR` | Where run directories go. Default: `~/.local/state/agent-session/runs` |
| `--dry-run` | Print the plan; start and write nothing |

Headless runs also accept a prompt piped in without `-f -`. Without `-m` or
`-e`, the agent uses its own configured default. `agent-session --help` lists
example models and efforts for each provider.

## Providers

| Provider | Runs | Bypass flag | Sign-in |
|---|---|---|---|
| `codex` | `codex` | `--yolo` | Your Codex login |
| `claude` | `claude` | `--dangerously-skip-permissions` | Your Claude login |
| `grok` | `grok` | `--yolo` | Your Grok login |
| `minimax` | `omp` | `--approval-mode yolo` | `~/.minimax_api_key.txt` |
| `gemini` | `omp` | `--approval-mode yolo` | `~/.gemini_api_key.txt` |

Set `MINIMAX_KEY_FILE` or `GEMINI_KEY_FILE` to use another key file. The key is
never written to the run record or shown in the process list.

## tmux

```bash
agent-session codex --tmux -C ~/project -f brief.txt
agent-session claude -i --tmux --attach --name review -C ~/project
tb attach review          # open it later; Ctrl-b d leaves it running
tb capture review -n 60   # look without attaching
```

- Each run gets its own session. Without `--name` it is `PROVIDER-ID`, such as
  `codex-e383de37`.
- Spaces, `:` and `.` in `--name` become `-`, because tmux does not allow them.
- If a session with that name exists, nothing is started.
- When the agent exits, the session stays open at a shell so you can read the
  output. Close it with `tb kill NAME`.

**Interactive Codex, Claude and Grok** are started through `tb-agent`. The
command returns once the agent is idle, or once your prompt is submitted. It
accepts trust prompts for the directory, including project hooks and MCP
servers, so **only use it on directories you trust**. It gives up after 300
seconds.

**Headless runs, MiniMax and Gemini** return as soon as the session exists.
Nothing checks that the agent became ready.

## Batches

A batch file is a JSON list. Each entry is one set of `agent-session`
arguments:

```json
[
  ["claude", "-i", "--tmux", "--name", "review-a", "-C", "~/project", "-f", "~/a.txt"],
  ["codex", "--tmux", "--name", "review-b", "-C", "~/project", "-f", "~/b.txt"]
]
```

```bash
agent-session --batch jobs.json --dry-run
agent-session --batch jobs.json --stagger 10
```

- Launches are at least 30 seconds apart unless you change `--stagger`.
- Every entry is checked before the first one starts.
- If a launch fails, the batch stops. Earlier launches keep running, and nothing
  is retried.
- Entries cannot use `--foreground`, `--attach`, `--dry-run` or another
  `--batch`.
- `~` is not expanded by a shell here. It works in `-C` and `-f`, but full paths
  are safer.

## The run directory

Its path is printed at launch, for example
`~/.local/state/agent-session/runs/20261216T095423Z-claude-91591fd0/`. The time is UTC.

| File | Contents | Written for |
|---|---|---|
| `prompt.txt` | The prompt | All runs |
| `run.json` | Command, directory, status, times, exit code | All runs |
| `launch.json` | How the launch went | Kilix, tmux, background |
| `events.jsonl` | Raw output | Headless |
| `stderr.log` | Error output | Headless |
| `final.txt` | The final answer | Headless, except Grok |
| `runner.log` | Output of the runner itself | Background |
| `tmp/` | The agent's `TMPDIR` | All runs |

The agent can find this directory in `AGENT_SESSION_DIR`. Nothing deletes old
run directories.

### `status` in `run.json`

| Status | Meaning |
|---|---|
| `prepared` | Written, not started yet |
| `starting` | The runner is up |
| `running` | The agent is running |
| `completed` | The agent exited normally |
| `failed` | It exited with an error or reported one; see `error`, `exit_code` and `stderr.log` |
| `interrupted` | The runner was told to stop |

`completed` means the agent finished, not that its work is correct.

```bash
run=~/.local/state/agent-session/runs/20261216T095423Z-claude-91591fd0
jq -r .status "$run/run.json"
cat "$run/final.txt"
```

## Exit codes

| Exit | Meaning |
|---|---|
| 0 | Launched; with `--foreground`, the agent exited normally |
| 1 | Launch failed |
| 2 | Bad arguments, missing program or key file, or tmux name in use |
| 3 to 6 | `--tmux -i` only: the `tb-agent` result (3 login required, 4 needs attention, 5 timeout, 6 conflict) |

With `--foreground`, any other code comes from the agent. After 3, 4 or 5 the
tmux session is still open, and the prompt was probably not submitted. Attach
and look before launching again.

## Troubleshooting

**`login_required`.** Run `tb attach NAME` and sign in. Your prompt was not
sent. Send it with `tb-agent NAME PROVIDER --prompt - < RUN_DIR/prompt.txt`.

**Stuck on a trust prompt in a Kilix pane.** Only interactive tmux runs answer
those. Answer it in the pane.

**`Kilix launch result uncertain`.** The pane may have opened anyway. Read
`launch.json` and check Kilix before trying again, or you may get two agents.

**`interactive mode needs a terminal`.** `--foreground -i` was used from a
script. Use `--tmux` or `--tab`.

Related: `tb-agent.md`, `agent-update.md`.
