"""Exercise the packaged launchers without a tmux server, credentials or network."""
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock


TOOLS = Path(__file__).resolve().parents[1] / "tools/agents"


class AgentTools(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name)
        self.bin = self.home / "usr/bin"
        self.bin.mkdir(parents=True)
        private = self.home / "usr/libexec/plebian-os/tools/agents"
        private.mkdir(parents=True)
        for name in ("tb-agent", "agent-session", "agent-update"):
            shutil.copy2(TOOLS / name, self.bin / name)
        for name in ("install-codex.sh", "update_claude.py"):
            shutil.copy2(TOOLS / name, private / name)
        # Only the listed programs and our fixtures are reachable. Never use
        # the developer's installed providers, sudo, tmux, curl, node or npm.
        for program in ("bash sh python3 grep head tail sort dirname basename readlink "
                        "cat mktemp rmdir rm id").split():
            (self.bin / program).symlink_to(shutil.which(program))
        self.env = {"PATH": str(self.bin), "HOME": str(self.home), "LANG": "C.UTF-8",
                    "TMPDIR": str(self.home)}

    def script(self, name, body):
        target = self.bin / name
        target.write_text("#!/bin/bash\nset -eu\n" + body + "\n")
        target.chmod(0o755)

    def invoke(self, *argv, data="", status=0):
        result = subprocess.run(argv, cwd=self.home, env=self.env, text=True, input=data,
                                capture_output=True, timeout=15)
        self.assertEqual(result.returncode, status, result.stderr + result.stdout)
        return result.stdout

    def test_session_preview_needs_no_provider_or_key_and_writes_nothing(self):
        for name in ("claude", "codex", "grok", "minimax", "gemini"):
            with self.subTest(name=name):
                plan = json.loads(self.invoke("agent-session", name, "-i", "--tmux",
                                              "--effort", "medium", "--dry-run", "-p", "brief"))
                self.assertFalse(plan["executable_found"])
                self.assertIn("medium", " ".join(plan["argv"]))
                if name in ("codex", "grok", "claude"):
                    self.assertEqual(plan["prompt_via"], "tb-agent")
                    self.assertNotIn("brief", plan["argv"])
                self.assertFalse(Path(plan["run_dir"]).exists())
        self.invoke("agent-session", "codex", "--foreground", "-p", "brief", status=2)
        self.assertFalse((self.home / ".local").exists())

    def test_private_receipts_and_provider_failure(self):
        root = self.home / "state"
        self.env["XDG_STATE_HOME"] = str(root)
        self.script("claude", """read -r brief
[[ $brief == 'review this' ]]
echo '{"type":"result","result":"reviewed"}'""")
        self.invoke("agent-session", "claude", "--foreground", data="review this\n")
        run, = (root / "agent-session/runs").iterdir()
        self.assertEqual((run / "prompt.txt").read_text(), "review this\n")
        self.assertEqual((run / "final.txt").read_text().strip(), "reviewed")
        self.assertEqual(json.loads((run / "run.json").read_text())["status"], "completed")
        for item in (run, *run.iterdir()):
            self.assertEqual(item.stat().st_mode & 0o077, 0)
        self.script("claude", "exit 9")
        self.invoke("agent-session", "claude", "--foreground", "-p", "brief", status=9)
        failed, = [p for p in run.parent.iterdir() if p != run]
        self.assertEqual(json.loads((failed / "run.json").read_text())["status"], "failed")

    def test_new_session_rejects_collision_and_race_without_typing(self):
        self.script("codex", "exit 97")
        for exists in ("true", "false"):
            with self.subTest(exists=exists):
                self.script("tb", """
case $2 in
    exists) echo '{"ok":true,"data":{"exists":%s}}' ;;
    new) echo '{"ok":false,"code":"EEXIST","error":"collision"}'; exit 4 ;;
    *) echo "$2" > "$HOME/unexpected"; exit 9 ;;
esac""" % exists)
                receipt = json.loads(self.invoke("tb-agent", "busy", "codex", "--new",
                                                 "--prompt", "-", data="brief", status=6))
                self.assertEqual(receipt["state"], "conflict")
                self.assertFalse(receipt["prompt_sent"])
                self.assertFalse((self.home / "unexpected").exists())

    def test_a_replaced_worker_pane_does_not_restart_or_receive_input(self):
        self.script("tb", """
if [[ $2 == show ]]; then
    echo '{"ok":true,"data":{"panes":[{"pane_id":"%45"}]}}'
else
    echo "$2" > "$HOME/unexpected"; exit 9
fi""")
        receipt = json.loads(self.invoke("tb-agent", "busy", "codex", "--expect-pane", "%42",
                                         "--prompt", "-", data="brief", status=6))
        self.assertEqual(receipt["state"], "conflict")
        self.assertFalse((self.home / "unexpected").exists())

    def test_no_input_box_or_an_existing_draft_blocks_paste(self):
        launch = runpy.run_path(str(TOOLS / "tb-agent"))
        send = launch["send_prompt"]
        for draft in (None, "a private draft"):
            with mock.patch.dict(send.__globals__, input_text=lambda pane: draft), \
                    mock.patch.object(subprocess, "run") as execute:
                with self.assertRaises(launch["Stop"]) as error:
                    send({}, "brief")
                self.assertEqual(error.exception.state, "needs_attention")
                self.assertNotIn("private draft", str(error.exception))
                execute.assert_not_called()

    def test_update_checks_are_read_only_and_deduplicate_names(self):
        self.script("curl", """echo '{"version":"2.0.0"}'""")
        self.script("codex", """[[ $1 == --version ]]; echo 'codex 1.0.0'""")
        self.script("grok", """if [[ $1 == --version ]]; then echo 2.0.0
elif [[ "$*" == "update --check --json" ]]; then echo '{"latestVersion":"2.0.0"}'
else exit 99; fi""")
        out = self.invoke("agent-update", "--check", "all", "codex", status=10)
        self.assertEqual(out.count("update available"), 1)
        self.assertEqual(out.count("not installed"), 2)
        self.assertIn("current", out)
        self.invoke("agent-update", "--check", "grok")
        self.invoke("agent-update", status=2)
        self.invoke("agent-update", "unknown", status=2)
        self.script("curl", "exit 22")
        for first, second in (("claude", "codex"), ("codex", "claude")):
            self.invoke("agent-update", "--check", first, second, status=1)

    def test_installed_update_helpers_use_only_the_selected_provider(self):
        self.script("curl", """echo '{"version":"1.2.3"}'""")
        self.script("node", "echo 22")
        self.script("npm", """case $1 in
    config) echo "$HOME/usr" ;;
    view) echo 1.2.3 ;;
    ls) exit 1 ;;
    install) [[ $* == 'install -g @openai/codex@latest' ]]; echo codex >> "$HOME/updates" ;;
    *) exit 9 ;;
esac""")
        self.script("codex", "echo 1.2.3")
        for name in ("claude", "grok", "omp"):
            self.script(name, """case $1 in
    --version) echo 1.2.3 ;;
    update) if [[ $* == 'update --check --json' ]]; then echo '{"latestVersion":"1.2.3"}'
            else basename "$0" >> "$HOME/updates"; fi ;;
    *) exit 9 ;;
esac""")
        self.invoke("agent-update", "all")
        self.assertFalse((self.home / "updates").exists())
        self.invoke("agent-update", "--force", "all", "codex")
        self.assertEqual((self.home / "updates").read_text().splitlines(),
                         ["codex", "grok", "claude", "omp"])

    def test_partial_installers_are_never_executed(self):
        self.script("curl", """while (($#)); do
    if [[ $1 == -o ]]; then echo 'echo bad > "$HOME/ran"' > "$2"; exit 18; fi
    shift
done
echo '{"version":"1.2.3"}'""")
        self.invoke("agent-update", "claude", "grok", "omp", status=1)
        self.assertFalse((self.home / "ran").exists())
