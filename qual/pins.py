"""Choose release pins from published release and integration refs.

A pin is accepted only when the commit is reachable from an advertised
release ref (main, master, or a tag) or from a ``work/*-integration``
branch. A commit that is advertised only on another branch is side-branch
only. A commit that is not advertised at all is local-only. ``contains``
requires that commit to be an ancestor of the pin.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from pathlib import Path

from qual.gitutil import gitlinks, gitmodule_urls, is_ancestor, rev_parse

SHA = re.compile(r"^[0-9a-f]{40}$")
KEY = re.compile(r"^[A-Z][A-Z0-9_]*$")
REF_LINE = re.compile(r"^[A-Z0-9_]+_REF=")
BEGIN = "# BEGIN release-pins\n"
END = "# END release-pins\n"


@dataclass(frozen=True)
class PinSpec:
    key: str
    url: str
    fallback: str = "none"
    contains: str | None = None
    submodules: bool = False
    commit: str | None = None
    integration_branch: str | None = None
    from_base: bool = False


@dataclass
class Decision:
    key: str
    url: str
    commit: str | None
    status: str
    refs: list[str] = field(default_factory=list)
    detail: str = ""
    submodules: list[Decision] = field(default_factory=list)

    @property
    def accepted(self) -> bool:
        return self.status == "accepted" and all(item.accepted for item in self.submodules)


def allowed_ref(ref: str) -> bool:
    if ref in {"refs/heads/main", "refs/heads/master"} or ref.startswith("refs/tags/"):
        return True
    name = ref.removeprefix("refs/heads/")
    return name.startswith("work/") and name.endswith("-integration") and name != ref


def load_catalog(path: Path) -> list[PinSpec]:
    payload = json.loads(path.read_text())
    phase = payload.get("integration_branch")
    specs = []
    for row in payload["pins"]:
        specs.append(
            PinSpec(
                key=row["key"],
                url=row["url"],
                fallback=row.get("fallback", "none"),
                contains=row.get("contains"),
                submodules=bool(row.get("submodules")),
                commit=row.get("commit"),
                from_base=row.get("from_base", False),
                integration_branch=row.get("integration_branch", phase),
            )
        )
    return specs


def integration_refs(advertised: dict[str, str]) -> list[str]:
    return [
        ref
        for ref in advertised
        if ref.startswith("refs/heads/work/") and ref.endswith("-integration")
    ]


def choose_tip(
    advertised: dict[str, str],
    fallback: str,
    integration_branch: str | None = None,
) -> tuple[str | None, str | None, str]:
    """Pick one tip.

    A named phase branch wins when it is advertised. Older
    ``work/*-integration`` branches do not compete with it. When no phase
    branch is configured, more than one integration branch is ambiguous.
    A missing phase branch is not replaced by a different integration branch.
    """

    if integration_branch:
        exact = "refs/heads/" + integration_branch
        if not allowed_ref(exact):
            return None, None, "invalid-integration-branch"
        if exact in advertised:
            return advertised[exact], exact, "integration"
        if integration_refs(advertised):
            return None, None, "missing-phase-branch"
    else:
        found = integration_refs(advertised)
        if len(found) > 1:
            return None, None, "ambiguous-integration"
        if len(found) == 1:
            ref = found[0]
            return advertised[ref], ref, "integration"
    if fallback == "release":
        for ref in ("refs/heads/main", "refs/heads/master"):
            if ref in advertised:
                return advertised[ref], ref, "release"
    return None, None, "no-allowed-branch"


def classify_commit(
    commit: str,
    advertised: dict[str, str],
    ancestor,
) -> tuple[str, list[str]]:
    allowed: list[str] = []
    side: list[str] = []
    for ref, tip in advertised.items():
        if tip == commit or ancestor(commit, tip):
            (allowed if allowed_ref(ref) else side).append(ref)
    if allowed:
        return "accepted", allowed
    if side:
        return "side-branch", side
    return "local-only", []


def resolve_spec(spec: PinSpec, advertised: dict[str, str], repo: Path | None) -> Decision:
    """Classify one catalog row. ``repo`` is required for ancestry and submodules."""

    def ancestor(older: str, newer: str) -> bool:
        if repo is None:
            return False
        return is_ancestor(repo, older, newer)

    if spec.commit:
        chosen, via, how = spec.commit, None, "explicit"
        if not SHA.fullmatch(spec.commit):
            return Decision(spec.key, spec.url, None, "missing", detail="explicit commit is not 40 hex")
    else:
        chosen, via, how = choose_tip(advertised, spec.fallback, spec.integration_branch)
        if chosen is None:
            return Decision(spec.key, spec.url, None, how, detail=how)
    status, refs = classify_commit(chosen, advertised, ancestor)
    if via and via not in refs:
        refs = [via, *refs]
    decision = Decision(spec.key, spec.url, chosen, status, refs, how)
    if status == "accepted" and spec.contains:
        if repo is None:
            decision.status = "missing-ancestor"
            decision.detail = f"{spec.contains} could not be resolved"
            return decision
        required = rev_parse(repo, spec.contains)
        if required is None:
            decision.status = "missing-ancestor"
            decision.detail = f"{spec.contains} does not resolve"
            return decision
        if not is_ancestor(repo, required, chosen):
            decision.status = "missing-ancestor"
            decision.detail = f"{chosen} does not contain {required}"
            return decision
        decision.detail = f"contains {required}"
    if spec.submodules:
        if repo is None:
            if status == "accepted":
                decision.status = "unreachable"
                decision.detail = "submodule check has no local objects"
            return decision
        decision.submodules = [
            Decision(path, "", sha, "pending", detail="gitlink")
            for path, sha in gitlinks(repo, chosen)
        ]
    return decision


def attach_submodule(
    parent: Decision,
    path: str,
    advertised: dict[str, str],
    repo: Path | None,
    url: str,
) -> None:
    for child in parent.submodules:
        if child.key != path:
            continue
        status, refs = classify_commit(
            child.commit or "",
            advertised,
            (lambda older, newer: repo is not None and is_ancestor(repo, older, newer)),
        )
        child.status = status
        child.refs = refs
        child.url = url
        return
    raise KeyError(path)


def render_env(base: str, candidate: str, accepted: list[tuple[str, str]]) -> str:
    if not re.fullmatch(r"[0-9A-Za-z.~+-]+", candidate) or "/" in candidate:
        raise ValueError(f"refusing candidate name {candidate!r}")
    kept: list[str] = []
    skipping = False
    for line in base.splitlines(True):
        if line == BEGIN:
            skipping = True
            continue
        if line == END:
            skipping = False
            continue
        if skipping or REF_LINE.match(line) or line.startswith("PLEBIAN_OS_CANDIDATE="):
            continue
        kept.append(line if line.endswith("\n") else line + "\n")
    if kept and not kept[-1].endswith("\n"):
        kept[-1] += "\n"
    block = [BEGIN, f"PLEBIAN_OS_CANDIDATE={candidate}\n"]
    for key, sha in accepted:
        if not KEY.fullmatch(key) or not SHA.fullmatch(sha):
            raise ValueError(f"refusing pin {key}={sha}")
        block.append(f"{key}={sha}\n")
    block.append(END)
    return "".join(kept) + "".join(block)


def parse_env(text: str) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in text.splitlines():
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        values[key] = value
    return values


def submodule_urls(repo: Path, commit: str) -> dict[str, str]:
    return gitmodule_urls(repo, commit)
