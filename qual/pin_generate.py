"""Generate releases/<candidate>.env from the catalog and live refs."""

from __future__ import annotations

import argparse
import json
from dataclasses import replace
from pathlib import Path

from qual.gitutil import rev_parse
from qual.pins import (
    BEGIN,
    SHA,
    Decision,
    PinSpec,
    attach_submodule,
    load_catalog,
    parse_env,
    render_env,
    resolve_spec,
)
from qual.upstream import (
    ls_remote,
    open_objects,
    resolve_submodule_url,
    tracking_note,
)


def decision_dict(decision: Decision) -> dict:
    return {
        "key": decision.key,
        "url": decision.url,
        "commit": decision.commit,
        "status": decision.status,
        "accepted": decision.accepted,
        "refs": decision.refs,
        "detail": decision.detail,
        "submodules": [decision_dict(item) for item in decision.submodules],
    }


def _note(decision: Decision, extra: str) -> None:
    if not extra:
        return
    decision.detail = f"{decision.detail}; {extra}" if decision.detail else extra


def classify_tree(
    spec: PinSpec,
    local: Path | None,
    scratch: Path,
    overrides: dict[str, str],
) -> Decision:
    if spec.key in overrides:
        spec = replace(spec, commit=overrides[spec.key])
    advertised = ls_remote(spec.url)
    preview = resolve_spec(spec, advertised, None)
    if preview.commit is None or preview.status not in {"accepted", "side-branch", "local-only"}:
        # ``resolve_spec`` without objects can only accept an advertised tip.
        # Any other preview is already a closed failure, except an ancestor
        # that still needs objects. Re-run with objects when a commit exists.
        if preview.commit is None:
            return preview
    repo = open_objects(spec.url, preview.commit, local, scratch, list(advertised.values()))
    if repo is None:
        if preview.status == "accepted" and not spec.contains and not spec.submodules:
            _note(preview, tracking_note(local, preview.refs[0] if preview.refs else None, preview.commit))
            return preview
        preview.status = "unreachable"
        preview.detail = "could not materialize objects for the chosen commit"
        return preview
    decision = resolve_spec(spec, advertised, repo)
    _note(decision, tracking_note(local, decision.refs[0] if decision.refs else None, decision.commit))
    if not decision.submodules:
        return decision
    from qual.pins import submodule_urls

    urls = submodule_urls(repo, decision.commit or "")
    for child in list(decision.submodules):
        raw = urls.get(child.key, "")
        if not raw:
            child.status = "unreachable"
            child.detail = "gitlink has no url in .gitmodules"
            continue
        try:
            url = resolve_submodule_url(spec.url, raw)
        except SystemExit as error:
            child.status = "unreachable"
            child.detail = str(error)
            continue
        nested = None
        if local is not None:
            candidate = local / child.key
            if (candidate / ".git").exists() and rev_parse(candidate, child.commit or "") == child.commit:
                nested = candidate
        try:
            sub_advertised = ls_remote(url)
        except SystemExit as error:
            child.status = "unreachable"
            child.url = url
            child.detail = str(error)
            continue
        sub_repo = open_objects(
            url,
            child.commit or "",
            nested,
            scratch,
            list(sub_advertised.values()),
        )
        attach_submodule(decision, child.key, sub_advertised, sub_repo, url)
        if sub_repo is None and child.status != "accepted":
            child.status = "unreachable"
            child.detail = "could not materialize submodule objects"
    return decision


def generate(
    candidate: str,
    catalog_path: Path,
    base_path: Path,
    out_path: Path,
    locals_by_url: dict[str, Path],
    scratch: Path,
    overrides: dict[str, str] | None = None,
) -> tuple[int, dict]:
    overrides = dict(overrides or {})
    specs = load_catalog(catalog_path)
    base = base_path.read_text()
    base_values = parse_env(base)
    for spec in specs:
        if spec.from_base:
            chosen = overrides.setdefault(spec.key, base_values.get(spec.key, ""))
            if not SHA.fullmatch(chosen):
                raise SystemExit(f"refusing: expected an exact commit for {spec.key} in the base manifest")
    decisions = [
        classify_tree(spec, locals_by_url.get(spec.url), scratch, overrides) for spec in specs
    ]
    checked_keys = {item.key for item in decisions}
    omitted_refs = {
        key: value for key, value in base_values.items()
        if key.endswith("_REF") and key not in checked_keys
    }
    accepted = all(item.accepted for item in decisions)
    report = {
        "candidate": candidate,
        "wrote": None,
        "accepted": accepted,
        "decisions": [decision_dict(item) for item in decisions],
        "omitted_base_refs": omitted_refs,
    }
    if not accepted:
        return 1, report
    text = render_env(
        base,
        candidate,
        [(item.key, item.commit or "") for item in decisions],
    )
    if "PLEBIAN_QUAL_FIXTURE" in text or BEGIN not in text:
        raise SystemExit("refusing: rendered pins are not a release file")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    temporary = out_path.with_suffix(out_path.suffix + ".tmp")
    temporary.write_text(text)
    temporary.replace(out_path)
    report["wrote"] = str(out_path)
    return 0, report


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Write releases/<candidate>.env from published refs.")
    parser.add_argument("--candidate", default="0.2.4~rc1")
    parser.add_argument("--catalog", type=Path, default=Path("qual/catalog.json"))
    parser.add_argument("--base", type=Path, default=Path("releases/0.2.4.env"))
    parser.add_argument("--out", type=Path, default=None)
    parser.add_argument("--scratch", type=Path, default=Path("/tmp/plebian-release-pins"))
    parser.add_argument("--local", action="append", default=[], metavar="URL=PATH")
    parser.add_argument("--commit", action="append", default=[], metavar="KEY=SHA")
    args = parser.parse_args(argv)
    out = args.out or Path("releases") / f"{args.candidate}.env"
    locals_by_url: dict[str, Path] = {}
    for item in args.local:
        if "=" not in item:
            raise SystemExit(f"refusing: --local must be URL=PATH, got {item!r}")
        url, raw = item.split("=", 1)
        path = Path(raw)
        if not path.exists():
            raise SystemExit(f"refusing: local checkout does not exist: {path}")
        locals_by_url[url] = path
    overrides: dict[str, str] = {}
    for item in args.commit:
        if "=" not in item:
            raise SystemExit(f"refusing: --commit must be KEY=SHA, got {item!r}")
        key, sha = item.split("=", 1)
        overrides[key] = sha
    status, report = generate(
        args.candidate,
        args.catalog,
        args.base,
        out,
        locals_by_url,
        args.scratch,
        overrides,
    )
    print(json.dumps(report, indent=2))
    return status
