# agent-update

Installs the latest Codex, Grok, Claude or omp CLI, or updates it if it is
already installed. Agents that are already current are left alone.

```
agent-update [--check] [--force] {codex|grok|claude|omp|all}...
```

Plebian-OS provides `/usr/bin/agent-update` in `plebian-os-tools`.

## Quick start

```bash
agent-update --check       # compare all four; change nothing
agent-update claude        # update one
agent-update grok omp      # update several
agent-update all           # update everything; may need sudo for Codex
```

## Options

| Option | Meaning |
|---|---|
| `-c`, `--check` | Show installed and latest versions. With no names, checks all four |
| `-f`, `--force` | Run the installer even if the agent is already current |
| `-h`, `--help` | Show the usage text |

Without `--check` you must name at least one agent, or `all`.

## Output

```
$ agent-update --check
AGENT   INSTALLED    LATEST       STATUS
codex   0.178.0      0.178.0      current
grok    1.0.112      1.0.112      current
claude  2.1.348      2.1.348      current
omp     19.1.1       19.7.0       update available
```

An update shows the installer's own output, then one line per agent:

```
claude: already current (2.1.348)
omp: 19.1.1 -> 19.7.0
```

After each update it reads the installed version again. If that is still older
than the latest release, the line says `FAILED` even if the installer claimed
success. One failure does not stop the remaining agents.

| Exit | Meaning |
|---|---|
| 0 | Everything named is current or was updated |
| 1 | An update failed, or `--check` could not look up a version |
| 2 | Bad arguments |
| 10 | `--check` found an update or an agent that is not installed |

## How each agent is handled

| Agent | Update | First install | Latest version from | Needs root |
|---|---|---|---|---|
| Codex | `install-codex.sh` | `install-codex.sh` | npm | For a system prefix |
| Claude | `update_claude.py` | `update_claude.py` | npm | No, with the native install |
| Grok | `grok update` | `x.ai/cli/install.sh` | `grok update --check` | No |
| omp | `omp update` | `omp.sh/install` | npm | No |

The package installs the two helpers under
`/usr/libexec/plebian-os/tools/agents/`. A first install of Grok, Claude or omp
can download and run a vendor installer. Review the provider and select
only the tools you intend to install. Installing or upgrading the OS
does not run these installers.

**Codex** uses Node.js and npm. If the global package directory needs
root access, run the command in a terminal where sudo can ask for a password.

**Claude** may delete old versions from `~/.local/share/claude/versions` as it
installs. Versions that running sessions were using have been kept.

**Grok** cannot report its latest version until it is installed, so `--check`
shows `-`.

## Running sessions

Agents that are already open keep the old version until you restart them.

While Codex is being replaced, the `codex` command can be missing for up to
about a minute. Avoid starting Codex sessions during that time.

After an update, `tb-agent` may meet a screen whose wording has changed. If it
starts reporting `needs_attention`, see Troubleshooting in `tb-agent.md`.

## Using it in scripts

```bash
# Say something only when there is an update
status=0
versions=$(agent-update --check) || status=$?
if [ "$status" -eq 10 ]; then printf '%s\n' "$versions"; fi
if [ "$status" -eq 1 ]; then printf '%s\n' "$versions" >&2; exit 1; fi
```

## Troubleshooting

**`codex needs a sudo password. Run this in a terminal`.** Run it from a normal
terminal or a tmux session, not from cron or another program.

**`could not check latest`.** The npm registry or Grok's update check did not
answer. Check your connection and try again. An update still runs in this case,
but it cannot confirm that you got the newest version.

**It seems to hang.** The downloads are large, around 200 to 330 MB for a full
Grok or omp install, and not every installer shows progress.

**`... is not on your PATH`.** The install worked. Open a new shell, or add the
directory shown to your `PATH`.

**`FAILED (still X, latest is Y)`.** The installer ran but the version did not
change enough. Run `type -a NAME` to look for a second copy earlier on your
`PATH`, then try `--force`.

Related: `agent-session.md`, `tb-agent.md`.
