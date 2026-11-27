"""Small git wrappers. Callers decide when a command is allowed to fail."""

from __future__ import annotations

import subprocess
from pathlib import Path


def run(repo: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    completed = subprocess.run(
        ["git", "-c", "submodule.recurse=false", "-C", str(repo), *args],
        text=True,
        capture_output=True,
        check=False,
    )
    if check and completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip()
        raise RuntimeError(f"git {' '.join(args)} failed ({completed.returncode}): {detail}")
    return completed


def rev_parse(repo: Path, rev: str) -> str | None:
    completed = run(repo, "rev-parse", "--verify", "--quiet", f"{rev}^{{commit}}", check=False)
    if completed.returncode != 0:
        return None
    value = completed.stdout.strip()
    return value or None


def is_ancestor(repo: Path, ancestor: str, descendant: str) -> bool:
    completed = run(repo, "merge-base", "--is-ancestor", ancestor, descendant, check=False)
    return completed.returncode == 0


def porcelain(repo: Path) -> str:
    return run(repo, "status", "--porcelain", "--ignore-submodules=none").stdout


def gitlinks(repo: Path, commit: str) -> list[tuple[str, str]]:
    rows: list[tuple[str, str]] = []
    for line in run(repo, "ls-tree", "-r", commit).stdout.splitlines():
        mode, kind, rest = line.split(None, 2)
        if mode != "160000" or kind != "commit":
            continue
        sha, path = rest.split("\t", 1)
        rows.append((path, sha))
    return rows


def gitmodule_urls(repo: Path, commit: str) -> dict[str, str]:
    completed = run(repo, "show", f"{commit}:.gitmodules", check=False)
    if completed.returncode != 0:
        return {}
    urls: dict[str, str] = {}
    path: str | None = None
    url: str | None = None
    for raw in completed.stdout.splitlines():
        line = raw.strip()
        if line.startswith("path = "):
            path = line.split("=", 1)[1].strip()
        elif line.startswith("url = "):
            url = line.split("=", 1)[1].strip()
        if path and url:
            urls[path] = url
            path = None
            url = None
    return urls
