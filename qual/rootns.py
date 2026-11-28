"""A3 helper: identity, read-only root, and an unprivileged suite.

The installed command is ``/usr/local/libexec/plebian-qual-rootns`` plus the
sudoers line in ``qual/sudoers.d/plebian-qual``. Installing those files is an
owner action. This module does not write to ``/usr`` or ``/etc``.

Root, when the owner runs the installed copy, only builds the mount
namespace. It does not run git in the publication checkout. The suite user
checks that the tree is clean and HEAD is the requested commit before any
suite runs. The suite itself runs as the unprivileged ``pleb`` user. A
user-namespace probe can show the mount shape; it is not the release
namespace, because that namespace keeps the host uid map.

Evidence is written beside the publication clone. The read-only remount of
``/`` would reject that write, and a tmpfs over ``/tmp``, ``/etc/pleb`` or
``~/.local`` would discard it when the namespace exits. The namespace
therefore bind-mounts the evidence directory onto itself first, and refuses
a publication path those tmpfs mounts would hide.
"""

from __future__ import annotations

import errno
import os
import pwd
import re
import stat
import subprocess
from pathlib import Path

from qual.gitutil import porcelain, rev_parse

SHA = re.compile(r"[0-9a-f]{40}")
INSTALLED = "/usr/local/libexec/plebian-qual-rootns"
PUBLICATION_FILE = "/etc/plebian-qual/publication"
INSIDE = "PLEBIAN_QUAL_INSIDE"
SUITE_SCRATCH = "PLEBIAN_QUAL_SUITE_SCRATCH"


def publication_path(euid: int, environ: dict[str, str], etc_file: str = PUBLICATION_FILE) -> Path:
    if euid == 0:
        path = Path(etc_file)
        if not path.is_file():
            raise SystemExit(f"refusing: {etc_file} is missing")
        return Path(path.read_text().strip())
    raw = environ.get("PLEBIAN_QUAL_PUBLICATION")
    if not raw:
        raise SystemExit("refusing: unprivileged invocation needs PLEBIAN_QUAL_PUBLICATION")
    return Path(raw)


def identity(repo: Path, commit: str) -> tuple[bool, str]:
    if not SHA.fullmatch(commit):
        return False, "commit is not 40 hex"
    head = rev_parse(repo, "HEAD")
    if head != commit:
        return False, f"HEAD {head} != {commit}"
    dirty = porcelain(repo).strip()
    if dirty:
        return False, "publication tree is not clean"
    return True, "identity ok"


def mount_lines(local_mount: str) -> list[str]:
    return [
        "mount --make-rslave /",
        "mount -o remount,bind,ro /",
        "mount -t tmpfs -o mode=1777 tmpfs /tmp",
        "mount -t tmpfs tmpfs /etc/pleb",
        f"mount -t tmpfs tmpfs {local_mount}",
    ]


def evidence_gates(publication: Path) -> Path:
    """Directory that holds one commit's helper evidence, beside the clone."""

    path = Path(publication).parent / "qual" / "gates"
    if path.is_relative_to(Path(publication)):
        raise SystemExit("refusing: evidence would land inside the publication clone")
    return path


def hidden_mount(path: Path, local_mount: str) -> str | None:
    """Return the namespace tmpfs that would hide ``path``, if one would.

    ``/tmp``, ``/etc/pleb`` and the suite user's ``~/.local`` are covered by
    fresh tmpfs mounts. A file written there is gone when the namespace
    exits, so it cannot be the release evidence.
    """

    try:
        resolved = Path(path).resolve()
    except OSError:
        resolved = Path(path)
    for raw in ("/tmp", "/etc/pleb", local_mount):
        root = Path(raw).resolve()
        if resolved == root or root in resolved.parents:
            return raw
    return None


def namespace_shell(script: Path, commit: str, local_mount: str, publication: Path) -> str:
    """Root builds this command. The publication path is the one root read.

    The caller's environment is not copied into the command. ``runuser`` then
    starts the suite as ``pleb``.

    The evidence directory is created by that user and bind-mounted onto
    itself before ``/`` is remounted read-only. The bind keeps its own
    read-write mount flag, and the write lands on the host filesystem, so
    the evidence is still there after the namespace exits. The publication
    tree stays on the read-only root.
    """

    import shlex

    evidence = evidence_gates(publication)
    for label, path in (("publication", Path(publication)), ("evidence", evidence)):
        hidden = hidden_mount(path, local_mount)
        if hidden:
            raise SystemExit(f"refusing: {label} {path} is under {hidden}, which the namespace hides")
    mounts = "\n".join(mount_lines(local_mount))
    pub = shlex.quote(str(publication))
    script_q = shlex.quote(str(script))
    commit_q = shlex.quote(commit)
    evidence_q = shlex.quote(str(evidence))
    return (
        "set -euo pipefail\n"
        f"/usr/sbin/runuser -u pleb -- /bin/mkdir -p {evidence_q}\n"
        f"mount --bind {evidence_q} {evidence_q}\n"
        f"{mounts}\n"
        "exec /usr/sbin/runuser -u pleb -- /usr/bin/env "
        f"{INSIDE}=1 PLEBIAN_QUAL_PUBLICATION={pub} "
        f"/usr/bin/python3 -u {script_q} {commit_q}\n"
    )


def host_uid_map() -> str:
    return " ".join(Path("/proc/self/uid_map").read_text().split())


def mount_shape_ok(facts: dict) -> bool:
    """Read-only root means the write failed with EROFS, not a permission miss.

    A normal login cannot create ``/qual-ro-probe`` either. That EACCES result
    is not the release namespace. The hidden local directory is the tmpfs the
    helper mounts over the operator's ``~/.local``.
    """

    return (
        facts.get("root_writable") is False
        and facts.get("root_errno") == errno.EROFS
        and facts.get("tmp_writable") is True
        and str(facts.get("tmp_mode")) == "1777"
        and facts.get("session_env_exists") is False
        and facts.get("local_hidden") is True
    )


def real_uid_ok(facts: dict, host_map: str) -> bool:
    observed = " ".join(str(facts.get("uid_map", "")).split())
    return facts.get("euid") not in (None, 0) and observed == host_map


def release_isolation_ok(facts: dict, host_map: str) -> bool:
    return mount_shape_ok(facts) and real_uid_ok(facts, host_map)


def probe_mount_shape() -> dict:
    """Run the mount recipe in a child user namespace and report the shape.

    The child is mapped to root inside that namespace. Callers must not treat
    this result as the host-uid release namespace.
    """

    script = r"""
set -eu
mount --make-rslave /
mount -o remount,bind,ro /
mount -t tmpfs -o mode=1777 tmpfs /tmp
mount -t tmpfs tmpfs /etc/pleb
mount -t tmpfs tmpfs /root/.local
python3 - <<'PY'
import pathlib
path = pathlib.Path("/qual-ro-probe")
try:
    path.write_text("x")
except OSError as error:
    print("ROOT_WRITABLE=0")
    print(f"ROOT_ERRNO={error.errno}")
else:
    path.unlink()
    print("ROOT_WRITABLE=1")
    print("ROOT_ERRNO=0")
PY
if touch /tmp/qual-tmp-probe; then echo TMP_WRITABLE=1; else echo TMP_WRITABLE=0; fi
mode=$(stat -c %a /tmp)
echo TMP_MODE=$mode
if [ -e /etc/pleb/session.env ]; then echo SESSION_ENV=1; else echo SESSION_ENV=0; fi
if [ -e /root/.local/gpu_terminal ]; then echo LOCAL_HIDDEN=0; else echo LOCAL_HIDDEN=1; fi
echo EUID=$(id -u)
echo UID_MAP=$(tr '\n' ' ' < /proc/self/uid_map)
"""
    completed = subprocess.run(
        ["unshare", "--user", "--map-root-user", "--mount", "--propagation", "private", "bash", "-c", script],
        text=True,
        capture_output=True,
        check=False,
    )
    facts: dict = {
        "exit_status": completed.returncode,
        "stdout": completed.stdout,
        "stderr": completed.stderr,
        "root_writable": None,
        "root_errno": None,
        "local_hidden": None,
        "tmp_writable": None,
        "tmp_mode": None,
        "session_env_exists": None,
        "euid": None,
        "uid_map": "",
    }
    if completed.returncode != 0:
        return facts
    for line in completed.stdout.splitlines():
        if line.startswith("ROOT_WRITABLE="):
            facts["root_writable"] = line.endswith("1")
        elif line.startswith("ROOT_ERRNO="):
            facts["root_errno"] = int(line.split("=", 1)[1] or "0")
        elif line.startswith("LOCAL_HIDDEN="):
            facts["local_hidden"] = line.endswith("1")
        elif line.startswith("TMP_WRITABLE="):
            facts["tmp_writable"] = line.endswith("1")
        elif line.startswith("TMP_MODE="):
            facts["tmp_mode"] = line.split("=", 1)[1]
        elif line.startswith("SESSION_ENV="):
            facts["session_env_exists"] = line.endswith("1")
        elif line.startswith("EUID="):
            facts["euid"] = int(line.split("=", 1)[1])
        elif line.startswith("UID_MAP="):
            facts["uid_map"] = line.split("=", 1)[1].strip()
    return facts


def current_mount_facts(local_mount: str | None = None) -> dict:
    """Facts for the namespace this process is already in."""

    local = Path(local_mount or pleb_local_mount())
    probe = Path("/qual-ro-probe")
    try:
        probe.write_text("x")
    except OSError as error:
        root_writable = False
        root_errno = error.errno
    else:
        probe.unlink(missing_ok=True)
        root_writable = True
        root_errno = 0
    tmp = Path("/tmp/qual-tmp-probe")
    try:
        tmp.write_text("x")
        tmp_writable = True
        tmp.unlink(missing_ok=True)
    except OSError:
        tmp_writable = False
    return {
        "root_writable": root_writable,
        "root_errno": root_errno,
        "tmp_writable": tmp_writable,
        "tmp_mode": format(stat.S_IMODE(os.lstat("/tmp").st_mode), "o"),
        "session_env_exists": Path("/etc/pleb/session.env").exists(),
        "local_hidden": not (local / "gpu_terminal").exists(),
        "euid": os.geteuid(),
        "uid_map": host_uid_map(),
    }


def assert_not_root_suite(euid: int) -> None:
    if euid == 0:
        raise SystemExit("refusing: the suite runs unprivileged")


def pleb_local_mount() -> str:
    try:
        home = pwd.getpwnam("pleb").pw_dir
    except KeyError:
        home = "/home/pleb"
    return f"{home}/.local"


def installed_invocation_uses_env(euid: int) -> bool:
    """Root ignores the caller's publication override. sudoers resets the environment too."""

    return euid != 0


def evidence_dir(publication: Path, commit: str) -> Path:
    """Pleb-owned gate directory beside the publication clone, not inside it."""

    path = evidence_gates(publication) / commit
    path.mkdir(parents=True, mode=0o700, exist_ok=True)
    return path


def write_owned(path: Path, text: str, uid: int | None) -> None:
    path.write_text(text)
    os.chmod(path, stat.S_IRUSR | stat.S_IWUSR)
    if uid is not None and hasattr(os, "chown"):
        try:
            os.chown(path, uid, -1)
        except PermissionError:
            pass
