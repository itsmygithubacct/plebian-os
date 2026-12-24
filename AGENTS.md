# Working on Plebian-OS

## Launch a subagent

Use `tb-agent` to launch Claude, Codex or Grok in a named tmux session.
Use a trusted working directory and a task the user has authorized. These
launchers bypass provider approval prompts. Interactive tmux setup can accept
folder, hook and MCP server trust prompts. Install and authenticate the chosen
CLI separately. A login prompt needs the user.

```bash
tb-agent review codex --new -C "$PWD" --prompt - < brief.md
tb-agent docs claude --new -C "$PWD" --prompt 'Review the guide' -- --model claude-opus-5-5 --effort medium
tb-agent review codex
tb attach review
```

Use `--new` for a fresh subagent. A name collision leaves the existing
session alone. Omit it to return to a known session. Check the reported
agent, directory and permission mode before reusing a session. Preserve
the user's requested model and effort. A prompt receipt proves submission.
Inspect the result and verify the work before reporting success.

For a plain-language launch, use
`kilix grammar agents --dry-run 'start a Codex subagent named lint here to review the diff'`.
To act, an agent replaces `--dry-run` with `--agent`. Without `--agent`, the
launch waits for a person to answer yes, and `--yes` does not replace that
answer. The same request works with `kilix-needle agents --baseline` and the
`kilix_agents_plan` and `kilix_agents_act` tools, which need no flag.
Subagent requests always create a fresh session.

Use `agent-session` for a fresh run with a private run directory, a batch
of briefs, or a Kilix pane. It defaults to a headless run in Kilix.
Use `--tmux -i` for an interactive tmux run with `tb-agent` handling the
first prompt for Claude, Codex and Grok. Preview the command first if needed.

```bash
agent-session codex --tmux -C "$PWD" -f brief.md --dry-run
agent-session codex --tmux -C "$PWD" -f brief.md
agent-session claude --tmux -i --name docs-review -C "$PWD" -f brief.md
```

Keep briefs, receipts, screen captures and logs private. Use
`agent-update --check` for a version check. Only install or update a
provider when requested. Plebian-OS ships the three command guides under
`/usr/share/doc/plebian-os-tools/` as `tb-agent.md`, `agent-session.md`
and `agent-update.md`.
