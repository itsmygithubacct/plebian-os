"""Fetch advertised refs without using caller credentials.

``GIT_CONFIG_GLOBAL`` and ``GIT_CONFIG_SYSTEM`` are discarded so a local
insteadOf rule or credential helper cannot turn a public read into a
private one. SSH remotes are refused.
"""

from __future__ import annotations

import hashlib
import os
import subprocess
from pathlib import Path

from qual.gitutil import rev_parse, run


def git_env() -> dict[str, str]:
    path = os.environ.get("PATH", "/usr/local/bin:/usr/bin:/bin")
    home = os.environ.get("HOME", "/tmp")
    return {
        "PATH": path,
        "HOME": home,
        "LANG": "C.UTF-8",
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_ASKPASS": "/bin/true",
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_CONFIG_SYSTEM": "/dev/null",
        "GIT_CONFIG_COUNT": "1",
        "GIT_CONFIG_KEY_0": "submodule.recurse",
        "GIT_CONFIG_VALUE_0": "false",
    }


def assert_fetchable(url: str) -> None:
    if url.startswith(("git@", "ssh://")) or ("://" not in url and url.startswith("git:")):
        raise SystemExit(f"refusing ssh remote {url}")
    if not url.startswith(("https://", "http://", "file:")):
        raise SystemExit(f"refusing remote {url}")


def resolve_submodule_url(parent: str, url: str) -> str:
    if url.startswith(("https://", "http://", "file:", "git@", "ssh://")):
        return url
    if url.startswith("../"):
        base = parent.rsplit("/", 1)[0]
        return f"{base}/{url[3:]}"
    if url.startswith("./"):
        base = parent.rsplit("/", 1)[0]
        return f"{base}/{url[2:]}"
    raise SystemExit(f"refusing relative submodule url {url}")


def ls_remote(url: str) -> dict[str, str]:
    assert_fetchable(url)
    completed = subprocess.run(
        ["git", "ls-remote", url, "refs/heads/*", "refs/tags/*"],
        text=True,
        capture_output=True,
        check=False,
        env=git_env(),
    )
    if completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip()
        raise SystemExit(f"refusing: ls-remote failed for {url}: {detail}")
    advertised: dict[str, str] = {}
    for line in completed.stdout.splitlines():
        if not line.strip():
            continue
        sha, ref = line.split(None, 1)
        advertised[ref] = sha
    return advertised


def _slug(url: str) -> str:
    return hashlib.sha256(url.encode()).hexdigest()[:16]


def _has(repo: Path, sha: str) -> bool:
    """True when ``sha`` is an object in ``repo``.

    ``rev-parse SHA^{commit}`` peels an annotated tag to a different commit, so
    that equality test reports a present tag object as missing. A missing tag
    object then makes a complete local checkout look incomplete, and a
    local-only commit is reported as unreachable.
    """
    if not sha:
        return False
    completed = run(repo, "cat-file", "-e", sha, check=False)
    return completed.returncode == 0


def open_objects(
    url: str,
    commit: str,
    local: Path | None,
    scratch: Path,
    required: list[str] | None = None,
) -> Path | None:
    """Return a repo that contains ``commit`` and any required tip objects.

    A local checkout is used only when it already has the commit and every
    advertised tip. A stale local main must not hide that the commit is an
    ancestor of the live tip. An explicit candidate may exist only locally.
    """

    assert_fetchable(url)
    needed = [sha for sha in (required or []) if sha]

    def complete(repo: Path) -> bool:
        return rev_parse(repo, commit) == commit and all(_has(repo, sha) for sha in needed)

    if local is not None and complete(local):
        return local
    dest = scratch / _slug(url)
    dest.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    env = git_env()
    if not (dest / "HEAD").is_file():
        subprocess.run(["git", "init", "--bare", "-q", str(dest)], check=True, env=env)
    if not complete(dest):
        completed = subprocess.run(
            [
                "git",
                "-C",
                str(dest),
                "fetch",
                "-q",
                "--no-tags",
                url,
                "+refs/heads/*:refs/heads/*",
                "+refs/tags/*:refs/tags/*",
            ],
            text=True,
            capture_output=True,
            check=False,
            env=env,
        )
        if completed.returncode != 0:
            return None
        if rev_parse(dest, commit) != commit and local is not None and rev_parse(local, commit) == commit:
            # Import the candidate object only. Publication is still decided
            # against the refs advertised by the remote, never a local branch.
            fetched = subprocess.run(
                ["git", "-C", str(dest), "fetch", "-q", "--no-tags",
                 str(local.resolve()), commit],
                capture_output=True, check=False, env=env,
            )
            if fetched.returncode != 0:
                return None
        if not complete(dest):
            return None
    return dest


def tracking_note(local: Path | None, ref: str | None, expected: str | None) -> str:
    if local is None or not ref or not ref.startswith("refs/heads/") or not expected:
        return ""
    tracking = "refs/remotes/origin/" + ref.removeprefix("refs/heads/")
    found = rev_parse(local, tracking)
    if found is None:
        return "local remote-tracking ref is absent"
    if found != expected:
        return "local remote-tracking ref does not match ls-remote"
    return "local remote-tracking ref matches ls-remote"
