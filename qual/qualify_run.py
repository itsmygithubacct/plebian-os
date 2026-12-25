"""Run qual/qualify against the pins in releases/<candidate>.env.

A fixture command list is honored only when the process environment sets
PLEBIAN_QUAL_FIXTURE=1. The pin file is not allowed to carry that marker.
Production A3 invokes ``sudo -n /usr/local/libexec/plebian-qual-rootns``
with the candidate commit when that helper is installed. The release row
passes only when that command's evidence is new, names this commit, exited
0, and records the host-uid namespace, a clean published tree and the
suite, and the workflow rows passed. The user-namespace probe is recorded
and is not that namespace. A missing helper leaves the release row closed.
"""

from __future__ import annotations

import datetime
import errno
import json
import os
import re
import secrets
import shutil
import stat
import subprocess
import tempfile
from contextlib import contextmanager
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


def _complete_history(repo: Path, commit: str) -> bool:
    if rev_parse(repo, commit) != commit:
        return False
    shallow = run(repo, "rev-parse", "--is-shallow-repository", check=False)
    if shallow.returncode != 0 or shallow.stdout.strip() != "false":
        return False
    return run(repo, "rev-list", "--quiet", commit, check=False).returncode == 0


def scratch_clone(source: Path, dest: Path, commit: str) -> None:
    if dest.exists():
        raise SystemExit(f"refusing to reuse scratch clone {dest}")
    if not _complete_history(source, commit):
        raise SystemExit(f"refusing: source has incomplete history for {commit}: {source}")
    _ensure_clone_parent(dest.parent)
    # The recursive hygiene scanner examines all refs. Fetch only the pinned
    # commit and its ancestry so source checkout branches cannot enter a run.
    for command in (
        ["git", "init", "--quiet", str(dest)],
        ["git", "-C", str(dest), "remote", "add", "origin", str(source.resolve())],
        ["git", "-C", str(dest), "fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "origin", commit],
    ):
        result = _git_022(command)
        if result.returncode != 0:
            detail = result.stderr.strip() or result.stdout.strip()
            raise SystemExit(f"could not stage {commit} from {source} ({result.returncode}): {detail}")
    checked = _git_022(
        ["git", "-c", "submodule.recurse=false", "-C", str(dest), "checkout", "--detach", commit]
    )
    if checked.returncode != 0:
        detail = checked.stderr.strip() or checked.stdout.strip()
        raise SystemExit(f"git checkout failed ({checked.returncode}): {detail}")
    head = rev_parse(dest, "HEAD")
    if head != commit:
        raise SystemExit(f"refusing: scratch HEAD {head} != {commit}")
    if not _complete_history(dest, commit):
        raise SystemExit(f"refusing: scratch history is incomplete for {commit}")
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


def _a2_temporary_directory() -> tempfile.TemporaryDirectory:
    # Broker and D-Bus tests put Unix sockets beneath TMPDIR. Keep the
    # directory short and use A3's writable /tmp when /var/tmp is read-only.
    try:
        return tempfile.TemporaryDirectory(prefix="pq-", dir="/var/tmp")
    except OSError as error:
        if error.errno not in (errno.EACCES, errno.ENOENT, errno.EROFS):
            raise
        return tempfile.TemporaryDirectory(prefix="pq-", dir="/tmp")


# The kilix-tui-utils QEMU tests name their VMs after the case under test, and
# the longest of their socket paths only fits sun_path when TMPDIR is at most
# nine bytes long.
SHORT_TMPDIR_LANES = frozenset({"kilix-tui-utils"})


@contextmanager
def _short_temporary_directory():
    """A private directory named /tmp/ and four random hexadecimal digits."""
    for _attempt in range(100):
        path = f"/tmp/{secrets.token_hex(2)}"
        try:
            os.mkdir(path, 0o700)  # exclusive: never adopts an existing name
        except FileExistsError:
            continue
        break
    else:
        raise FileExistsError(errno.EEXIST, "no free short name in /tmp")
    try:
        yield path
    finally:
        shutil.rmtree(path)


def _lane_temporary_directory(lane: str):
    return _short_temporary_directory() if lane in SHORT_TMPDIR_LANES else _a2_temporary_directory()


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


def _kilix_test_fixtures(repo: Path, scratch: Path, log: Path, runner) -> dict[str, str]:
    steps, missing = lanes.workflow_commands(repo, lanes.KILIX_FIXTURE_WORKFLOW)
    if missing:
        raise ValueError("workflow fixture steps missing: " + ", ".join(missing))
    _private_dir(scratch)
    home = scratch / "home"
    _private_dir(home)
    assignments = scratch / "fixture.env"
    assignments.touch(mode=0o600, exist_ok=False)
    env = _job_env({"HOME": str(home), "GITHUB_ENV": str(assignments), "RUNNER_TEMP": str(scratch)})
    body = "\n".join(steps[key] for key, _title in lanes.KILIX_FIXTURE_WORKFLOW)
    status, _output = runner(["bash", "-e", "-c", body], repo, log, env)
    if status != 0:
        raise ValueError(f"pinned Kilix test fixture setup exited {status}. See {log}")
    expected = lanes.kilix_fixture_variables(steps)
    sources = {}
    for entry in assignments.read_text().splitlines():
        key, separator, value = entry.partition("=")
        path = Path(value)
        if (not separator or key not in expected or key in sources
                or not path.is_absolute() or not path.resolve().is_relative_to(scratch.resolve())
                or not (path / ".git").is_dir()):
            raise ValueError("invalid source assignment from the Kilix fixture workflow")
        sources[key] = str(path.resolve())
    missing_keys = expected - sources.keys()
    if missing_keys:
        raise ValueError("Kilix test fixtures missing: " + ", ".join(sorted(missing_keys)))
    return sources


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
        if source is None or not _complete_history(source, sha):
            source = open_objects(url, sha, None, scratch / "submodules")
        if source is None:
            return f"submodule {path} {sha} is not available"
        target = dest / path
        try:
            # Git leaves an empty directory for an uninitialized gitlink.
            # Keep refusing any populated directory or symlink.
            if target.is_dir() and not target.is_symlink():
                target.rmdir()
            scratch_clone(source, target, sha)
        except (OSError, SystemExit, subprocess.CalledProcessError) as error:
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
    helper=None,
    publication_file: Path | None = None,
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
    evidence = evidence.resolve()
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
        clones[key] = dest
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
        fixture_env = {}
        if lane == "kilix" and not fixture:
            setup_log = log_dir / "fixture-setup.log"
            try:
                fixture_env = _kilix_test_fixtures(dest, scratch / "kilix-test-fixtures", setup_log, runner)
            except (OSError, ValueError) as error:
                for context in A2_CONTEXTS:
                    rows.append(_failed(
                        "A2", commit, log_dir / context / "fixtures.log", str(error) + "\n",
                        lane=lane, context=context, name="fixtures",
                    ))
                continue
        for context in A2_CONTEXTS:
            home = scratch / "environment" / lane / context / "home"
            _private_dir(home)
            with _lane_temporary_directory(lane) as temp:
                command_env = _job_env({
                    **fixture_env,
                    "HOME": str(home),
                    "TMPDIR": temp,
                    "QUAL_COMMIT": commit,
                    "QUAL_CONTEXT": context,
                })
                if lane == "kilix" and not fixture:
                    command_env["KILIX_STATE_LIBRARY"] = str(
                        home / ".local/gpu_terminal/kilix/build/libraries/kilix-state/libkilix-state.so"
                    )
                if lane == "kilix-95" and not fixture:
                    kilix_source = clones.get("KILIX_REF")
                    if kilix_source is None:
                        rows.append(_failed(
                            "A2", commit, log_dir / context / "runtime.log",
                            "The pinned Kilix checkout was not staged.\n",
                            lane=lane, context=context, name="full-with-runtime",
                        ))
                        continue
                    command_env["KILIX_HOME"] = str(kilix_source)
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

    rows.extend(
        _a3(
            os_clone,
            os_commit,
            evidence,
            fixture_spec,
            runner,
            probe,
            helper=helper,
            publication_file=publication_file,
        )
    )
    rows.extend(_a4(os_clone, os_commit, evidence, fixture_spec, runner))
    rows.extend(_stage_a6_sources(values, catalog, sources, clones, scratch, object_scratch, evidence))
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
    if local is not None and _complete_history(local, commit):
        return local
    spec = catalog.get(key)
    if spec is None:
        raise SystemExit(f"refusing: {key} is not in the catalog")
    opened = open_objects(spec.url, commit, None, scratch)
    if opened is None:
        raise SystemExit(f"refusing: {key} {commit} is not available from {spec.url}")
    return opened


def _stage_a6_sources(values, catalog, sources, clones, scratch, object_scratch, evidence) -> list[dict]:
    """Include catalog pins that have no A2 test lane."""
    failures = []
    for key, spec in catalog.items():
        if key in clones:
            continue
        commit = values.get(key, "")
        log = evidence / "a6" / f"{key}.log"
        if not SHA.fullmatch(commit):
            failures.append(_a6_record(log, commit, key, 2, f"missing or invalid pin {key}\n", ""))
            continue
        dest = scratch / "a6" / key.lower()
        try:
            source = _source_for(key, commit, sources, catalog, object_scratch)
            scratch_clone(source, dest, commit)
            problem = _materialize_submodules(dest, sources, object_scratch, spec.url)
        except SystemExit as error:
            problem = str(error)
        if problem:
            failures.append(_a6_record(log, commit, key, 2, problem + "\n", ""))
        else:
            clones[key] = dest
    return failures


def _file_stamp(path: Path):
    try:
        info = path.stat()
    except OSError:
        return None
    if not stat.S_ISREG(info.st_mode):
        return None
    return (info.st_dev, info.st_ino, info.st_mtime_ns, info.st_size)


def _configured_publication(publication_file: Path | None) -> Path | None:
    file = Path(rootns.PUBLICATION_FILE) if publication_file is None else Path(publication_file)
    try:
        text = file.read_text()
    except OSError:
        return None
    line = text.strip()
    if not line or any(char in line for char in "\n\0"):
        return None
    return Path(line)


def _load_helper_payload(path: Path) -> dict | None:
    try:
        payload = json.loads(path.read_text())
    except (OSError, json.JSONDecodeError):
        return None
    if not isinstance(payload, dict):
        return None
    return payload


def _helper_decision(
    commit: str,
    exit_status: int | None,
    before_json,
    after_json,
    before_suite,
    after_suite,
    payload: dict | None,
    host_map: str,
) -> tuple[bool, str]:
    """Decide whether this helper invocation produced releasable evidence.

    A file that was already there and did not change is stale, including a
    previous pass. A changed file for another commit is not this run. A
    nonzero exit is not overridden by a payload that claims success.
    """

    if exit_status is None:
        return False, "root helper is not installed; release A3 stays closed"
    if after_json is None or payload is None:
        return False, "helper evidence is missing"
    if before_json is not None and after_json == before_json:
        return False, "helper evidence is stale"
    if payload.get("commit") != commit:
        return False, f"helper evidence commit {payload.get('commit')} != {commit}"
    if exit_status != 0:
        return False, f"helper exited {exit_status}"
    if payload.get("identity_ok") is not True:
        return False, "published tree identity failed"
    facts = payload.get("facts")
    if (
        not isinstance(facts, dict)
        or payload.get("isolation_ok") is not True
        or not rootns.release_isolation_ok(facts, host_map)
    ):
        return False, "helper isolation is not the host-uid release namespace"
    if payload.get("root_namespace") is not True:
        return False, "helper did not record the root namespace"
    if after_suite is None:
        return False, "suite evidence is missing"
    if before_suite is not None and after_suite == before_suite:
        return False, "suite evidence is stale"
    if payload.get("suite_ran") is not True or payload.get("suite_exit") != 0 or payload.get("passed") is not True:
        return False, "helper suite did not pass"
    return True, "helper evidence accepted"


def _call_a3_helper(commit: str, log_dir: Path, runner, helper) -> tuple[int | None, str]:
    log = log_dir / "helper.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    if helper is not None:
        status = helper(commit)
        if not isinstance(status, int):
            raise SystemExit("refusing: simulated helper did not return an exit status")
        text = f"helper exit {status}\n"
        log.write_text(text)
        return status, text
    installed = Path(rootns.INSTALLED)
    if not _is_executable(installed):
        text = "root helper is not installed; release A3 stays closed\n"
        log.write_text(text)
        return None, text
    return runner(["sudo", "-n", str(installed), commit], log_dir, log, _job_env({}))


def _a3(
    os_clone,
    os_commit,
    evidence,
    fixture_spec,
    runner,
    probe,
    helper=None,
    publication_file: Path | None = None,
) -> list[dict]:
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
    probe_facts = probe() if probe is not None else rootns.probe_mount_shape()
    probe_log = log_dir / "probe.log"
    probe_log.write_text(json.dumps(probe_facts, indent=2) + "\n")
    host_map = rootns.host_uid_map()
    try:
        rootns.assert_not_root_suite(os.geteuid())
        suite_blocked = False
        blocked_text = ""
    except SystemExit as error:
        suite_blocked = True
        blocked_text = str(error) + "\n"
    found, missing = lanes.workflow_commands(os_clone, lanes.OS_WORKFLOW)
    workflow_rows: list[dict] = []
    workflow_ok = not missing and not suite_blocked
    if suite_blocked:
        for key, _body in found.items():
            workflow_rows.append(
                _failed(
                    "A3",
                    os_commit,
                    log_dir / f"{key}.log",
                    blocked_text,
                    name=key,
                    extra={"euid": os.geteuid()},
                )
            )
        workflow_ok = False
    else:
        for key, body in found.items():
            status, text = runner(["bash", "-e", "-c", body], os_clone, log_dir / f"{key}.log", _job_env({}))
            workflow_rows.append(
                gates.gate_row(
                    "A3",
                    os_commit,
                    status,
                    log_dir / f"{key}.log",
                    name=key,
                    text=text,
                    passed=status == 0,
                    extra={"euid": os.geteuid()},
                )
            )
            workflow_ok = workflow_ok and status == 0
    for title in missing:
        workflow_rows.append(
            _failed(
                "A3",
                os_commit,
                log_dir / f"missing-{title.replace(' ', '_')}.log",
                f"workflow step missing: {title}\n",
                name=title,
            )
        )
        workflow_ok = False

    # A missing installed helper must not call sudo and must not consult the
    # host publication file. A simulated helper supplies publication_file.
    publication = None
    if not suite_blocked and (helper is not None or _is_executable(Path(rootns.INSTALLED))):
        publication = _configured_publication(publication_file)
    json_path = None
    suite_path = None
    if publication is not None:
        gates_dir = rootns.evidence_gates(publication) / os_commit
        json_path = gates_dir / "a3-helper.json"
        suite_path = gates_dir / "suite.log"
    before_json = _file_stamp(json_path) if json_path is not None else None
    before_suite = _file_stamp(suite_path) if suite_path is not None else None
    if suite_blocked:
        exit_status, helper_text = None, blocked_text
        (log_dir / "helper.log").write_text(blocked_text)
        accepted, helper_reason = False, blocked_text.strip()
    else:
        exit_status, helper_text = _call_a3_helper(os_commit, log_dir, runner, helper)
        after_json = _file_stamp(json_path) if json_path is not None else None
        after_suite = _file_stamp(suite_path) if suite_path is not None else None
        payload = _load_helper_payload(json_path) if json_path is not None and after_json is not None else None
        fresh_json = after_json is not None and after_json != before_json
        accepted, helper_reason = _helper_decision(
            os_commit,
            exit_status,
            before_json,
            after_json,
            before_suite,
            after_suite,
            payload,
            host_map,
        )
    if suite_blocked:
        after_json = after_suite = None
        payload = None
        fresh_json = False
    published_ok = False
    published_detail = "publication path is not configured"
    if publication is not None:
        published_ok, published_detail = rootns.identity(publication, os_commit)
        if not published_ok:
            ok = False
            detail = published_detail
            ident_log.write_text(detail + "\n")
            rows[0] = gates.gate_row(
                "A3",
                os_commit,
                1,
                ident_log,
                name="identity",
                text=detail,
                passed=False,
            )
    facts = probe_facts
    if fresh_json and isinstance(payload, dict) and isinstance(payload.get("facts"), dict):
        facts = payload["facts"]
    shape = rootns.mount_shape_ok(facts)
    real = bool(accepted and rootns.real_uid_ok(facts, host_map) and facts.get("euid") not in (None, 0) and shape)
    if facts.get("euid") == 0:
        real = False
    isolation_log = log_dir / "isolation.log"
    isolation_log.write_text(json.dumps(facts, indent=2) + "\n")
    suite_log = log_dir / "suite.log"
    suite_text = ""
    suite_passed = False
    suite_euid = facts.get("euid") if facts is not probe_facts else None
    if accepted and suite_path is not None and after_suite is not None:
        suite_text = suite_path.read_text(errors="replace")
        suite_log.write_text(suite_text)
        suite_passed = True
        suite_euid = facts.get("euid")
    elif fresh_json and suite_path is not None and after_suite is not None and after_suite != before_suite:
        suite_text = suite_path.read_text(errors="replace")
        suite_log.write_text(suite_text)
        suite_passed = False
        suite_euid = facts.get("euid")
    else:
        suite_text = helper_text if helper_text else "suite evidence is missing\n"
        suite_log.write_text(suite_text)
        suite_passed = False
    suite_extra = {}
    if suite_euid is not None:
        suite_extra["euid"] = suite_euid
    helper_suite_ok = suite_passed and suite_euid not in (None, 0)
    rows.insert(
        1,
        gates.gate_row(
            "A3",
            os_commit,
            0 if shape and (real or not accepted) else 1,
            isolation_log,
            name="isolation",
            text=isolation_log.read_text(),
            passed=shape and (real or facts is probe_facts),
            extra={"uid_map_is_host": real, "host_uid_map": host_map, "root_namespace": bool(accepted)},
        ),
    )
    rows.append(
        gates.gate_row(
            "A3",
            os_commit,
            0 if helper_suite_ok else 1,
            suite_log,
            name="suite",
            text=suite_text,
            passed=helper_suite_ok,
            extra=suite_extra or None,
        )
    )
    rows.extend(workflow_rows)
    release = a3_release_passed(ok and published_ok, real, helper_suite_ok and workflow_ok, root_namespace=accepted)
    reasons = []
    if not ok:
        reasons.append(detail)
    if not accepted:
        reasons.append(helper_reason)
    elif not published_ok:
        reasons.append(published_detail)
    if not workflow_ok:
        reasons.append("workflow evidence failed")
    if suite_blocked:
        reasons.append(blocked_text.strip())
    release_log = log_dir / "release-gate.log"
    if release:
        release_text = "release namespace accepted\n"
    else:
        release_text = "\n".join(reason for reason in reasons if reason) + "\n"
    release_log.write_text(release_text)
    rows.append(
        gates.gate_row(
            "A3",
            os_commit,
            0 if release else 1,
            release_log,
            name="release-gate",
            text=release_text,
            passed=release,
            extra={"root_namespace": bool(release)},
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
