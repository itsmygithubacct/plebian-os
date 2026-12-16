#!/usr/bin/env python3
"""Update Claude Code to the latest version, or install it if missing.

Detects whether the active `claude` CLI was installed via the native installer
(`~/.local/share/claude/versions/`) or as an npm global package, then runs the
matching updater and reports the version change. If nothing is installed,
offers a fresh install via the official native installer (claude.ai/install.sh,
no node/npm required), falling back to npm. Standard library only.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile

NPM_PKG = "@anthropic-ai/claude-code"
INSTALL_URL = "https://claude.ai/install.sh"
VERSION_RE = re.compile(r"\d+\.\d+\.\d+(?:\.\d+)?")


def _run(cmd, capture=True):
    return subprocess.run(
        cmd,
        text=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
    )


def native_version(claude_path):
    """Read the version from the native symlink target (.../versions/<X.Y.Z>).

    This is more reliable than `claude --version`, which reports the *running*
    session's version when invoked from inside an existing Claude Code session.
    """
    base = os.path.basename(os.path.realpath(claude_path))
    return base if VERSION_RE.fullmatch(base) else None


def cli_version(claude_path):
    """Fallback: parse `claude --version`."""
    try:
        cp = _run([claude_path, "--version"])
    except OSError:
        return None
    if cp.returncode != 0:
        return None
    m = VERSION_RE.search(cp.stdout)
    return m.group(0) if m else None


def npm_version(npm):
    """Installed version of the npm global package, or None if not installed."""
    cp = _run([npm, "ls", "-g", "--depth=0", NPM_PKG])
    m = re.search(re.escape(NPM_PKG) + r"@(" + VERSION_RE.pattern + r")", cp.stdout)
    return m.group(1) if m else None


def detect():
    """Return (method, claude_path_or_None, npm_path_or_None)."""
    claude_path = shutil.which("claude")
    npm = shutil.which("npm")
    if claude_path and "/claude/versions/" in os.path.realpath(claude_path):
        return "native", claude_path, npm
    if npm and npm_version(npm):
        return "npm", claude_path, npm
    if claude_path:
        # Unknown layout but `claude` exists; the built-in updater is safest.
        return "native", claude_path, npm
    return None, claude_path, npm


def update_native(claude_path):
    before = native_version(claude_path) or cli_version(claude_path)
    print("Install method : native (~/.local/share/claude)")
    print(f"Current version: {before or 'unknown'}")
    print("Running: claude update\n")
    rc = _run([claude_path, "update"], capture=False).returncode
    after = native_version(claude_path) or cli_version(claude_path)
    return rc, before, after


def install_native():
    """Fresh install via the official native installer (no node/npm needed)."""
    print("Install method : native installer (claude.ai/install.sh)")
    with tempfile.TemporaryDirectory() as directory:
        path = os.path.join(directory, "install.sh")
        fetch = ["curl", "--proto", "=https", "--proto-redir", "=https", "-fsSL",
                 "--max-time", "120", "-o", path, INSTALL_URL]
        if (_run(fetch, capture=False).returncode or not os.path.isfile(path)
                or not os.path.getsize(path)):
            print("Could not download the installer", file=sys.stderr)
            return 1, None
        rc = _run(["bash", path], capture=False).returncode

    claude_path = shutil.which("claude") or os.path.expanduser("~/.local/bin/claude")
    after = None
    if os.path.exists(claude_path):
        after = native_version(claude_path) or cli_version(claude_path)
        if not shutil.which("claude"):
            print(f"\nnote: {claude_path} is not on PATH in this shell; "
                  "log out and back in (Debian's ~/.profile picks up ~/.local/bin), "
                  'or run: export PATH="$HOME/.local/bin:$PATH"')
    return rc, after


def update_npm(npm):
    before = npm_version(npm)
    print(f"Install method : npm global ({NPM_PKG})")
    print(f"Current version: {before or 'unknown'}")
    print(f"Running: npm install -g {NPM_PKG}@latest\n")
    rc = _run([npm, "install", "-g", f"{NPM_PKG}@latest"], capture=False).returncode
    after = npm_version(npm)
    return rc, before, after


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--method",
        choices=["auto", "native", "npm"],
        default="auto",
        help="Force an install method instead of auto-detecting (default: auto).",
    )
    parser.add_argument(
        "-y", "--yes", "--install",
        action="store_true",
        dest="yes",
        help="If Claude Code is missing, install it without prompting.",
    )
    args = parser.parse_args()

    method, claude_path, npm = detect()
    if args.method != "auto":
        method = args.method

    before = after = None
    if method == "native" and claude_path:
        rc, before, after = update_native(claude_path)
    elif method == "npm":
        if not npm:
            print(
                "error: npm method requested but `npm` is not on PATH."
                " Use --method native for the no-npm installer.",
                file=sys.stderr,
            )
            return 1
        rc, before, after = update_npm(npm)
    else:
        # Nothing installed (or --method native with no `claude`): fresh install.
        if not args.yes:
            try:
                answer = input("No Claude Code install found. Install it now? [y/N] ")
            except EOFError:
                answer = ""
            if answer.strip().lower() not in ("y", "yes"):
                print("Nothing to do.")
                return 1
        rc, after = install_native()
        if (rc != 0 or not after) and npm:
            print("\nNative installer failed; falling back to npm.\n", file=sys.stderr)
            rc, before, after = update_npm(npm)

    print()
    if rc != 0:
        print(f"Update command failed (exit {rc}). Version still {after or before or 'unknown'}.", file=sys.stderr)
        return rc
    if before and after and before == after:
        print(f"Already up to date at {after}.")
    elif after and not before:
        print(f"Installed {after}.")
    elif after:
        print(f"Updated {before} -> {after}.")
    else:
        print("Update finished, but the new version could not be read.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
