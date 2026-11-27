"""Run qual/qualify against the pins in releases/<candidate>.env.

A fixture command list is honored only when the process environment sets
PLEBIAN_QUAL_FIXTURE=1. The pin file is not allowed to carry that marker.
Production A3 does not pass unless identity, read-only isolation, the suite,
and the root-built namespace all hold. This unprivileged runner records the
mount-recipe probe and leaves the release row failed.
"""

from __future__ import annotations

import datetime
import json
import os
import re
import shutil
import stat
import subprocess
import tempfile
from pathlib import Path

from qual import gates, lanes, rootns
from qual.gitutil import gitlinks, gitmodule_urls, porcelain, rev_parse, run
from qual.pins import SHA, load_catalog, parse_env
from qual.upstream import open_objects, resolve_submodule_url

FIXTURE_KEY = "PLEBIAN_QUAL_FIXTURE"
CANDIDATE_NAME = re.compile(r"[0-9A-Za-z.~+-]+")
A2_CONTEXTS = ("live", "clean-console")


def utc_now() -> str:
    return datetime.datetime.now(datetime.timezone.utc).isoformat()


def load_candidate(root: Path, candidate: str) -> tuple[Path, dict[str, str]]:
    if not CANDIDATE_NAME.fullmatch(candidate):
        raise SystemExit(f"refusing candidate name {candidate!r}")
    path = root / "releases" / f"{candidate}.env"
    if not path.is_file():
        raise SystemExit(f"refusing: no pin file {path}")
    values = parse_env(path.read_text())
    if FIXTURE_KEY in values:
        raise SystemExit("refusing: fixture marker is not a release pin")
    return path, values


def _umask_022() -> None:
    os.umask(0o022)


def _inside_worktree(path: Path) -> bool:
    current = path if path.exists() else path.parent
    for candidate in [current, *current.parents]:
        if (candidate / ".git").exists():
            return True
    return False


def _make_dirs(path: Path, mode: int, *, tighten_existing: bool) -> None:
    missing: list[Path] = []
    cursor = path
    while not cursor.exists():
        missing.append(cursor)
        if cursor.parent == cursor:
            break
        cursor = cursor.parent
    for directory in reversed(missing):
        directory.mkdir(mode=mode)
        directory.chmod(mode)
    if tighten_existing and path.is_dir():
        path.chmod(mode)


def _private_dir(path: Path) -> None:
    _make_dirs(path, 0o700, tighten_existing=True)


def _ensure_clone_parent(parent: Path) -> None:
    if _inside_worktree(parent):
        _make_dirs(parent, 0o755, tighten_existing=False)
        return
    _private_dir(parent)


def _git_022(args: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        text=True,
        capture_output=True,
        check=False,
        preexec_fn=_umask_022,
    )


def scratch_clone(source: Path, dest: Path, commit: str) -> None:
    if dest.exists():
        raise SystemExit(f"refusing to reuse scratch clone {dest}")
    _ensure_clone_parent(dest.parent)
    cloned = _git_022(
        ["git", "clone", "--local", "--no-hardlinks", "--no-checkout", str(source), str(dest)]
    )
    if cloned.returncode != 0:
        detail = cloned.stderr.strip() or cloned.stdout.strip()
        raise SystemExit(f"git clone failed ({cloned.returncode}): {detail}")
    checked = _git_022(
        ["git", "-c", "submodule.recurse=false", "-C", str(dest), "checkout", "--detach", commit]
    )
    if checked.returncode != 0:
        detail = checked.stderr.strip() or checked.stdout.strip()
        raise SystemExit(f"git checkout failed ({checked.returncode}): {detail}")
    head = rev_parse(dest, "HEAD")
    if head != commit:
        raise SystemExit(f"refusing: scratch HEAD {head} != {commit}")
    if porcelain(dest).strip():
        raise SystemExit(f"refusing: scratch tree {dest} is not clean")


# A transient user service does not inherit the caller's working directory or
# its stdout/stderr. These flags are the service-side equivalents.


def _user_runtime_dir() -> str | None:
    """Directory systemd-run --user needs in order to reach the user manager.

    The client environment often has neither XDG_RUNTIME_DIR nor
    DBUS_SESSION_BUS_ADDRESS. The session bus address is not invented.
    /run/user/<uid> is used only when that directory already holds the
    user manager socket.
    """
    current = os.environ.get("XDG_RUNTIME_DIR", "")
    if current and Path(current).is_dir():
        return current
    candidate = Path("/run/user") / str(os.getuid())
    if (candidate / "systemd" / "private").exists() or (candidate / "bus").exists():
        return str(candidate)
    return None


def _environment_assignment(key: str, value: str) -> str:
    if not key or any(char in key for char in "= \n\0") or any(char in value for char in "\n\0"):
        raise SystemExit(f"refusing environment assignment {key!r}")
    return f"{key}={value}"


def _clean_payload(env: dict[str, str], command: list[str]) -> list[str]:
    """Start ``command`` with only the assignments in ``env``.

    GNU env treats the first argument without ``=`` as the command. A command
    name that itself contains ``=`` would be consumed as another assignment.
    """
    if not command or "=" in command[0]:
        raise SystemExit("refusing: transient command name must not contain '='")
    argv = ["/usr/bin/env", "-i", "--"]
    for key, value in env.items():
        argv.append(_environment_assignment(key, value))
    argv.extend(command)
    return argv


def systemd_user_argv(unit: str, command: list[str], cwd: Path, env: dict[str, str]) -> list[str]:
    directory = Path(cwd).resolve()
    argv = [
        "systemd-run",
        "--user",
        "--wait",
        "--collect",
        "--quiet",
        "--pipe",
        "--expand-environment=no",
        f"--working-directory={directory}",
        f"--unit={unit}",
        "-p",
        "Nice=10",
        "-p",
        "UMask=0022",
    ]
    for key, value in env.items():
        argv.append(f"--setenv={_environment_assignment(key, value)}")
    # The user manager copies its environment into every user service.
    # --setenv adds the job variables on top of that block. The payload
    # command therefore starts under env -i with only ``env``: the documented
    # build/test environment, or the private test environment when the caller
    # passed one. Expansion stays off so those assignments remain literal.
    # The systemd-run client is a separate process and keeps the runtime
    # directory and session bus address in its own block.
    argv.append("--")
    argv.extend(_clean_payload(env, command))
    return argv


def _run(command: list[str], cwd: Path, log: Path, env: dict[str, str]) -> tuple[int, str]:
    log.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    with log.open("w") as stream:
        completed = subprocess.run(
            command,
            cwd=cwd,
            env=env,
            stdin=subprocess.DEVNULL,  # --pipe attaches service stdin; gate commands must not wait on it
            stdout=stream,
            stderr=subprocess.STDOUT,
            check=False,
            preexec_fn=_umask_022,
        )
    return completed.returncode, log.read_text(errors="replace")


def _job_env(base: dict[str, str]) -> dict[str, str]:
    env = {
        "PATH": "/usr/local/bin:/usr/bin:/bin",
        "LANG": "C.UTF-8",
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_ASKPASS": "/bin/true",
    }
    runtime = _user_runtime_dir()
    if runtime:
        env["XDG_RUNTIME_DIR"] = runtime
    bus = os.environ.get("DBUS_SESSION_BUS_ADDRESS")
    if bus:
        env["DBUS_SESSION_BUS_ADDRESS"] = bus
    env.update(base)
    return env


def _command_list(value) -> list[str]:
    if not isinstance(value, list) or not value or not all(isinstance(part, str) and part for part in value):
        raise SystemExit("refusing: fixture command is not a list of strings")
    return value


def run_checks(
    gate_id: str,
    commit: str,
    cwd: Path,
    checks: list[tuple[str, list[str]]],
    log_dir: Path,
    *,
    lane: str | None,
    context: str | None,
    runner,
    env: dict[str, str],
) -> list[dict]:
    rows = []
    for name, command in checks:
        log = log_dir / f"{gate_id}-{lane or 'os'}-{context or 'direct'}-{name}.log"
        status, text = runner(command, cwd, log, env)
        rows.append(
            gates.gate_row(
                gate_id,
                commit,
                status,
                log,
                lane=lane,
                context=context,
                name=name,
                text=text,
            )
        )
    return rows


def a3_release_passed(identity_ok: bool, isolation_ok: bool, suite_ok: bool, root_namespace: bool) -> bool:
    return bool(identity_ok and isolation_ok and suite_ok and root_namespace)


def _failed(gate_id: str, commit: str, log: Path, text: str, **kwargs) -> dict:
    log.parent.mkdir(parents=True, exist_ok=True)
    log.write_text(text)
    return gates.gate_row(gate_id, commit, 1, log, text=text, passed=False, **kwargs)


def _materialize_submodules(dest: Path, sources: dict[str, Path], scratch: Path, parent_url: str) -> str | None:
    commit = rev_parse(dest, "HEAD")
    if commit is None:
        return "scratch clone has no HEAD"
    for path, sha in gitlinks(dest, commit):
        raw = gitmodule_urls(dest, commit).get(path, "")
        if not raw:
            return f"gitlink {path} has no url"
        try:
            url = raw if raw.startswith(("https://", "http://", "file:")) else resolve_submodule_url(parent_url, raw)
        except SystemExit as error:
            return str(error)
        source = sources.get(url) or sources.get(path)
        if source is None or rev_parse(source, sha) != sha:
            source = open_objects(url, sha, source, scratch / "submodules")
        if source is None:
            return f"submodule {path} {sha} is not available"
        target = dest / path
        try:
            scratch_clone(source, target, sha)
        except (SystemExit, subprocess.CalledProcessError) as error:
            return f"submodule {path}: {error}"
    return None


def qualify(
    candidate: str,
    root: Path,
    evidence: Path,
    sources: dict[str, Path],
    *,
    fixture_spec: dict | None = None,
    runner=None,
    probe=None,
) -> int:
    _pin_path, values = load_candidate(root, candidate)
    fixture = os.environ.get(FIXTURE_KEY) == "1"
    if fixture_spec is not None and not fixture:
        raise SystemExit("refusing fixture spec without PLEBIAN_QUAL_FIXTURE=1")
    if fixture_spec is None and fixture:
        raw = os.environ.get("PLEBIAN_QUAL_FIXTURE_SPEC")
        if not raw:
            raise SystemExit("refusing fixture candidate without PLEBIAN_QUAL_FIXTURE_SPEC")
        fixture_spec = json.loads(Path(raw).read_text())
    if fixture_spec is not None:
        for lane in lanes.LANES:
            if lane not in fixture_spec.get("lanes", {}):
                raise SystemExit(f"refusing: fixture spec omits {lane}")
            _command_list(fixture_spec["lanes"][lane]["command"])
        for gate in ("a3", "a4", "a6"):
            if gate not in fixture_spec:
                raise SystemExit(f"refusing: fixture spec omits {gate}")
            _command_list(fixture_spec[gate]["command"])
    runner = runner or _run
    _private_dir(evidence)
    scratch = evidence / "scratch"
    object_scratch = evidence / "objects"
    clones: dict[str, Path] = {}
    rows: list[dict] = []
    catalog = {spec.key: spec for spec in load_catalog(root / "qual" / "catalog.json")}
    os_commit = values.get("PLEBIAN_OS_REF", "")
    if not SHA.fullmatch(os_commit or ""):
        raise SystemExit("refusing: PLEBIAN_OS_REF is not a 40-hex commit")
    os_source = _source_for("PLEBIAN_OS_REF", os_commit, sources, catalog, object_scratch)
    os_clone = scratch / "plebian-os"
    scratch_clone(os_source, os_clone, os_commit)
    clones["PLEBIAN_OS_REF"] = os_clone

    for lane in lanes.LANES:
        key = lanes.LANE_KEYS[lane]
        commit = values.get(key, "")
        log_dir = evidence / "a2" / lane
        if not SHA.fullmatch(commit):
            missing = log_dir / "missing.log"
            for context in A2_CONTEXTS:
                rows.append(
                    _failed(
                        "A2",
                        commit,
                        missing,
                        f"missing pin {key}\n",
                        lane=lane,
                        context=context,
                        name="pin",
                    )
                )
            continue
        source = _source_for(key, commit, sources, catalog, object_scratch)
        dest = scratch / lane
        scratch_clone(source, dest, commit)
        clones[key] = dest
        parent_url = catalog[key].url if key in catalog else ""
        problem = _materialize_submodules(dest, sources, object_scratch, parent_url)
        if problem:
            for context in A2_CONTEXTS:
                rows.append(
                    _failed(
                        "A2",
                        commit,
                        log_dir / context / "submodules.log",
                        problem + "\n",
                        lane=lane,
                        context=context,
                        name="submodules",
                    )
                )
            continue
        if fixture_spec is not None:
            spec = fixture_spec["lanes"][lane]
            checks = [(spec.get("name", "fixture"), _command_list(spec["command"]))]
            missing_steps: list[str] = []
        else:
            found, missing_steps = lanes.workflow_commands(dest, lanes.REQUIRED_WORKFLOW.get(lane, ()))
            checks = lanes.commands_for(lane, found)
        for title in missing_steps:
            for context in A2_CONTEXTS:
                rows.append(
                    _failed(
                        "A2",
                        commit,
                        log_dir / context / f"missing-{title.replace(' ', '_')}.log",
                        f"workflow step missing: {title}\n",
                        lane=lane,
                        context=context,
                        name=title,
                    )
                )
        for context in A2_CONTEXTS:
            command_env = _job_env({"QUAL_COMMIT": commit, "QUAL_CONTEXT": context})
            if context == "clean-console":
                unit = f"plebian-qual-a2-{lane}-{commit[:12]}"
                wrapped = []
                for name, command in checks:
                    argv = systemd_user_argv(f"{unit}-{name}", command, dest, command_env)
                    if fixture and os.environ.get("PLEBIAN_QUAL_SYSTEMD_RUN"):
                        argv = [os.environ["PLEBIAN_QUAL_SYSTEMD_RUN"], *argv]
                    wrapped.append((name, argv))
                use = wrapped
            else:
                use = checks
            rows.extend(
                run_checks(
                    "A2",
                    commit,
                    dest,
                    use,
                    log_dir / context,
                    lane=lane,
                    context=context,
                    runner=runner,
                    env=command_env,
                )
            )

    rows.extend(_a3(os_clone, os_commit, evidence, fixture_spec, runner, probe))
    rows.extend(_a4(os_clone, os_commit, evidence, fixture_spec, runner))
    rows.extend(_a6(clones, evidence, fixture_spec, runner))
    passed = all(row["passed"] for row in rows)
    release_evidence = (not fixture) and any(
        row.get("id") == "A3" and row.get("name") == "release-gate" and row.get("passed") and row.get("root_namespace")
        for row in rows
    )
    payload = {
        "candidate": candidate,
        "commit": os_commit,
        "generated": utc_now(),
        "fixture": fixture,
        "release_evidence": release_evidence,
        "pins": {key: values[key] for key in values if key.endswith("_REF")},
        "gates": rows,
        "passed": passed,
    }
    gates.write_gates(evidence / "GATES.json", payload)
    return 0 if passed else 1


def _source_for(key: str, commit: str, sources: dict[str, Path], catalog: dict, scratch: Path) -> Path:
    local = sources.get(key)
    if local is not None and rev_parse(local, commit) == commit:
        return local
    spec = catalog.get(key)
    if spec is None:
        raise SystemExit(f"refusing: {key} is not in the catalog")
    opened = open_objects(spec.url, commit, None, scratch)
    if opened is None:
        raise SystemExit(f"refusing: {key} {commit} is not available from {spec.url}")
    return opened


def _a3(os_clone, os_commit, evidence, fixture_spec, runner, probe) -> list[dict]:
    log_dir = evidence / "a3"
    ok, detail = rootns.identity(os_clone, os_commit)
    ident_log = log_dir / "identity.log"
    ident_log.parent.mkdir(parents=True, exist_ok=True)
    ident_log.write_text(detail + "\n")
    rows = [
        gates.gate_row(
            "A3",
            os_commit,
            0 if ok else 1,
            ident_log,
            name="identity",
            text=detail,
            passed=ok,
        )
    ]
    if fixture_spec is not None:
        command = _command_list(fixture_spec["a3"]["command"])
        status, text = runner(command, os_clone, log_dir / "suite.log", _job_env({}))
        rows.append(gates.gate_row("A3", os_commit, status, log_dir / "suite.log", name="suite", text=text))
        return rows
    facts = probe() if probe is not None else rootns.probe_mount_shape()
    probe_log = log_dir / "isolation.log"
    probe_log.write_text(json.dumps(facts, indent=2) + "\n")
    shape = rootns.mount_shape_ok(facts)
    host_map = rootns.host_uid_map()
    real = rootns.real_uid_ok(facts, host_map) and facts.get("euid") != 0 and shape
    # The user-namespace probe maps the caller to uid 0. real stays false there.
    if facts.get("euid") == 0:
        real = False
    try:
        rootns.assert_not_root_suite(os.geteuid())
        suite_blocked = False
    except SystemExit as error:
        suite_blocked = True
        (log_dir / "suite.log").write_text(str(error) + "\n")
    found, missing = lanes.workflow_commands(os_clone, lanes.OS_WORKFLOW)
    checks = [("suite", ["python3", "-m", "unittest", "discover", "-s", "tests", "-v"])]
    for key, body in found.items():
        checks.append((key, ["bash", "-e", "-c", body]))
    suite_ok = True
    if suite_blocked:
        rows.append(
            gates.gate_row(
                "A3",
                os_commit,
                1,
                log_dir / "suite.log",
                name="suite",
                text=(log_dir / "suite.log").read_text(),
                passed=False,
                extra={"euid": os.geteuid()},
            )
        )
        suite_ok = False
    else:
        for name, command in checks:
            status, text = runner(command, os_clone, log_dir / f"{name}.log", _job_env({}))
            rows.append(
                gates.gate_row(
                    "A3",
                    os_commit,
                    status,
                    log_dir / f"{name}.log",
                    name=name,
                    text=text,
                    passed=status == 0,
                    extra={"euid": os.geteuid()},
                )
            )
            suite_ok = suite_ok and status == 0
    for title in missing:
        rows.append(
            _failed("A3", os_commit, log_dir / f"missing-{title.replace(' ', '_')}.log", f"workflow step missing: {title}\n", name=title)
        )
        suite_ok = False
    rows.insert(
        1,
        gates.gate_row(
            "A3",
            os_commit,
            0 if shape else 1,
            probe_log,
            name="isolation",
            text=probe_log.read_text(),
            passed=shape,
            extra={"uid_map_is_host": real, "host_uid_map": host_map, "root_namespace": False},
        ),
    )
    release = a3_release_passed(ok, shape and real, suite_ok, root_namespace=False)
    release_log = log_dir / "release-gate.log"
    release_log.write_text("root helper is not installed; release A3 stays closed\n")
    rows.append(
        gates.gate_row(
            "A3",
            os_commit,
            0 if release else 1,
            release_log,
            name="release-gate",
            text=release_log.read_text(),
            passed=release,
            extra={"root_namespace": False},
        )
    )
    return rows


def _configured_temp_dir() -> Path:
    """Writable temporary directory named by the process, or the platform default."""
    for key in ("TMPDIR", "TEMP", "TMP"):
        value = os.environ.get(key, "")
        if value and Path(value).is_dir() and os.access(value, os.W_OK):
            return Path(value)
    return Path(tempfile.gettempdir())


def _a4_scratch(evidence: Path) -> Path:
    """Where release A4 writes mutation copies.

    A normal qualification run already has ``evidence/scratch``. A direct
    call uses configured temporary storage.
    """
    scratch = Path(evidence) / "scratch"
    if scratch.is_dir() and os.access(scratch, os.W_OK):
        return scratch
    return _configured_temp_dir()


def _a4(os_clone, os_commit, evidence, fixture_spec, runner) -> list[dict]:
    log = evidence / "a4" / "mutations.log"
    if fixture_spec is not None:
        command = _command_list(fixture_spec["a4"]["command"])
    else:
        # Historical selector mutants remain in tests/run_f109_guard_mutations.py.
        # Release A4 kills the packaged update and install guards.
        command = ["python3", "tests/run_current_a4_mutations.py"]
    env = _job_env({})
    if fixture_spec is None:
        env["TMPDIR"] = str(_a4_scratch(evidence))
    status, text = runner(command, os_clone, log, env)
    return [gates.gate_row("A4", os_commit, status, log, name="mutations", text=text)]


# Scrubbed job PATH cannot see a user bin. These two locations are the
# authoritative installation. Anything else is resolved from the parent PATH
# before that scrub, then executed by absolute path.
_TRUSTED_HYGIENE_SCANNERS = (
    Path("/usr/local/bin/hygiene-scan"),
    Path("/usr/bin/hygiene-scan"),
)


def _is_executable(path: Path) -> bool:
    try:
        info = path.stat()
    except OSError:
        return False
    return stat.S_ISREG(info.st_mode) and os.access(path, os.X_OK)


def _resolve_hygiene_scan(parent_path: str) -> Path | None:
    for candidate in _TRUSTED_HYGIENE_SCANNERS:
        if _is_executable(candidate):
            return candidate.resolve()
    found = shutil.which("hygiene-scan", path=parent_path)
    if found is None:
        return None
    resolved = Path(found).resolve()
    if not _is_executable(resolved):
        return None
    return resolved


def _path_inside(path: Path, roots: list[Path]) -> bool:
    resolved = path.resolve()
    for root in roots:
        try:
            resolved.relative_to(Path(root).resolve())
        except ValueError:
            continue
        return True
    return False


# The scanner reads its reviewed allowlists from $HOME and fails closed under
# `set -u` when HOME is absent. These overrides are the scanner's own settings.
# Nothing else from the parent environment is copied into the runner.
_SCANNER_ENV_KEYS = (
    "HYGIENE_ALLOW",
    "HYGIENE_VENDORED_FORK",
    "HYGIENE_SUBMODULE_ALLOW",
    "HYGIENE_PUBLICATION_ROOT",
)


def _scanner_env() -> dict[str, str]:
    env = _job_env({})
    home = os.environ.get("HOME", "")
    if not home:
        try:
            home = str(Path.home())
        except RuntimeError:
            home = ""
    if home:
        env["HOME"] = home
    for key in _SCANNER_ENV_KEYS:
        value = os.environ.get(key)
        if value:
            env[key] = value
    return env


def _missing_scanner_text() -> str:
    checked = "\n".join(f"checked {path}" for path in _TRUSTED_HYGIENE_SCANNERS)
    return (
        "hygiene-scan: not found\n"
        f"{checked}\n"
        "checked the parent PATH before the runner environment replaced PATH\n"
        "A6 did not run\n"
    )


def _refused_scanner_text(scanner: Path) -> str:
    return (
        f"hygiene-scan: refusing {scanner}\n"
        "the resolved scanner is inside a tree under test\n"
        "A6 did not run\n"
    )


def _a6_record(log: Path, commit: str, key: str, status: int, text: str, scanner: str) -> dict:
    log.parent.mkdir(parents=True, exist_ok=True)
    log.write_text(text)
    extra: dict = {"recursive": True}
    if scanner:
        extra["scanner"] = scanner
    return gates.gate_row(
        "A6",
        commit,
        status,
        log,
        name=key,
        text=text,
        passed=False,
        extra=extra,
    )


def _a6(clones: dict[str, Path], evidence: Path, fixture_spec, runner) -> list[dict]:
    rows = []
    scanner = None
    if fixture_spec is None:
        scanner = _resolve_hygiene_scan(os.environ.get("PATH", ""))
    missing = _missing_scanner_text() if fixture_spec is None and scanner is None else ""
    for key, repo in clones.items():
        commit = rev_parse(repo, "HEAD") or ""
        log = evidence / "a6" / f"{key}.log"
        if fixture_spec is not None:
            command = _command_list(fixture_spec["a6"]["command"])
            status, text = runner(command, repo, log, _job_env({}))
            rows.append(
                gates.gate_row("A6", commit, status, log, name=key, text=text, extra={"recursive": True})
            )
            continue
        if scanner is None or _path_inside(scanner, [repo]):
            text = missing if scanner is None else _refused_scanner_text(scanner)
            rows.append(_a6_record(log, commit, key, 2, text, "" if scanner is None else str(scanner)))
            continue
        command = [str(scanner), "--recurse"]
        scan_env = _scanner_env()
        if "HOME" not in scan_env:
            text = "hygiene-scan: HOME is not set\nA6 did not run\n"
            rows.append(_a6_record(log, commit, key, 2, text, command[0]))
            continue
        try:
            status, text = runner(command, repo, log, scan_env)
        except FileNotFoundError as error:
            text = f"hygiene-scan: not found\n{error}\nA6 did not run\n"
            rows.append(_a6_record(log, commit, key, 2, text, command[0]))
            continue
        rows.append(
            gates.gate_row(
                "A6",
                commit,
                status,
                log,
                name=key,
                text=text,
                extra={"recursive": True, "scanner": command[0]},
            )
        )
    return rows
