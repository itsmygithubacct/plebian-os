"""Accepted and rejected release pins, including the kilix-ml ancestor rule."""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

from source_release import source_release

from qual.pin_generate import generate
from qual.pins import allowed_ref, classify_commit, render_env

ROOT = Path(__file__).resolve().parents[1]


def git(repo, *args, check=True):
    return subprocess.run(
        ["git", "-C", str(repo), *args],
        check=check,
        capture_output=True,
        text=True,
    )


def init_repo(path, branch="main"):
    path.mkdir(parents=True)
    git(path, "init", "-q", "-b", branch)
    git(path, "config", "user.email", "itsmygithubacct@users.noreply.github.com")
    git(path, "config", "user.name", "itsmygithubacct")
    (path / "README").write_text("one\n")
    git(path, "add", "README")
    git(path, "commit", "-q", "-m", "init")
    return git(path, "rev-parse", "HEAD").stdout.strip()


def commit_file(path, name, text, message):
    (path / name).write_text(text)
    git(path, "add", name)
    git(path, "commit", "-q", "-m", message)
    return git(path, "rev-parse", "HEAD").stdout.strip()


def bare_clone(src, dest):
    subprocess.run(["git", "clone", "--bare", "-q", str(src), str(dest)], check=True)


def file_url(path):
    return "file://" + str(path)


class AllowedRefTests(unittest.TestCase):
    def test_release_and_integration_refs_are_allowed(self):
        self.assertTrue(allowed_ref("refs/heads/main"))
        self.assertTrue(allowed_ref("refs/heads/master"))
        self.assertTrue(allowed_ref("refs/tags/v0.2.4"))
        self.assertTrue(allowed_ref("refs/heads/work/0.2.4-integration"))

    def test_side_branches_are_not_allowed(self):
        self.assertFalse(allowed_ref("refs/heads/work/rc9-userns-owner-check"))
        self.assertFalse(allowed_ref("refs/heads/work/0.2.4-debian-kilix-ml"))
        self.assertFalse(allowed_ref("work/0.2.4-integration"))


class ClassifyTests(unittest.TestCase):
    def test_same_commit_on_main_and_a_side_branch_is_accepted(self):
        shared = "a" * 40
        status, refs = classify_commit(
            shared,
            {"refs/heads/main": shared, "refs/heads/work/topic": shared},
            lambda _older, _newer: False,
        )
        self.assertEqual(status, "accepted")
        self.assertIn("refs/heads/main", refs)

    def test_side_branch_only_is_rejected_even_when_it_contains_the_required_commit(self):
        side = "b" * 40
        required = "c" * 40
        main = "d" * 40

        def ancestor(older, newer):
            return older == required and newer == side

        status, refs = classify_commit(
            side,
            {"refs/heads/main": main, "refs/heads/work/0.2.4-debian-kilix-ml": side},
            ancestor,
        )
        self.assertEqual(status, "side-branch")
        self.assertEqual(refs, ["refs/heads/work/0.2.4-debian-kilix-ml"])

    def test_local_only_commit_is_rejected(self):
        status, refs = classify_commit("e" * 40, {"refs/heads/main": "f" * 40}, lambda *_args: False)
        self.assertEqual(status, "local-only")
        self.assertEqual(refs, [])


class GenerateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.base = self.root / "base.env"
        self.base.write_text(
            "PLEBIAN_OS_VERSION=0.2.4\n"
            "PLEBIAN_OS_RELEASE_MODE=0\n"
            "PLEBIAN_OS_MPV_SOURCE_REF=af73e2f4a6eb0676fe20c628efaa83ed2229323c\n"
            "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256=47cdb94ae64351242aee2e4391e87de1c7ff7f8cb579006b8dfd56353aaa6914\n"
        )
        self.out = self.root / "releases" / "0.2.4~rc1.env"
        self.scratch = self.root / "scratch"

    def catalog(self, rows):
        path = self.root / "catalog.json"
        path.write_text(json.dumps({"pins": rows}))
        return path

    def test_base_pin_is_checked_even_when_an_allowed_branch_has_a_newer_tip(self):
        repo = self.root / "component"
        pinned = init_repo(repo)
        commit_file(repo, "later.txt", "later\n", "later")
        bare = self.root / "component.git"
        bare_clone(repo, bare)
        self.base.write_text(f"COMPONENT_REF={pinned}\n")
        catalog = self.catalog([{"key": "COMPONENT_REF", "url": file_url(bare),
                                 "from_base": True}])
        status, report = generate("rc1", catalog, self.base, self.out, {}, self.scratch)
        self.assertEqual(status, 0, report)
        self.assertIn(f"COMPONENT_REF={pinned}\n", self.out.read_text())
        self.assertEqual(report["omitted_base_refs"], {})
        self.base.write_text("COMPONENT_REF=main\n")
        with self.assertRaisesRegex(SystemExit, "exact commit"):
            generate("rc1", catalog, self.base, self.out, {}, self.scratch)

    def test_release_tip_is_written_and_unchecked_refs_are_dropped(self):
        repo = self.root / "widget"
        tip = init_repo(repo)
        bare = self.root / "widget.git"
        bare_clone(repo, bare)
        url = file_url(bare)
        status, report = generate(
            "0.2.4~rc1",
            self.catalog([{"key": "WIDGET_REF", "url": url, "fallback": "release"}]),
            self.base,
            self.out,
            {url: repo},
            self.scratch,
        )
        self.assertEqual(status, 0, report)
        text = self.out.read_text()
        self.assertIn("PLEBIAN_OS_RELEASE_MODE=0\n", text)
        self.assertIn("PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256=47cdb94a", text)
        self.assertNotIn("PLEBIAN_OS_MPV_SOURCE_REF", text)
        self.assertEqual(report["omitted_base_refs"], {
            "PLEBIAN_OS_MPV_SOURCE_REF": "af73e2f4a6eb0676fe20c628efaa83ed2229323c",
        })
        self.assertIn(f"WIDGET_REF={tip}\n", text)
        self.assertIn("PLEBIAN_OS_CANDIDATE=0.2.4~rc1\n", text)
        self.assertNotIn("PLEBIAN_QUAL_FIXTURE", text)

    def test_stale_local_main_does_not_hide_a_live_ancestor(self):
        repo = self.root / "moving"
        older = init_repo(repo)
        bare = self.root / "moving.git"
        bare_clone(repo, bare)
        local = self.root / "moving-local"
        subprocess.run(["git", "clone", "-q", str(bare), str(local)], check=True)
        git(repo, "checkout", "-q", "-b", "work/topic")
        git(repo, "checkout", "-q", "main")
        commit_file(repo, "later.txt", "later\n", "later")
        subprocess.run(["git", "--git-dir", str(bare), "fetch", str(repo), "+refs/heads/*:refs/heads/*"], check=True)
        url = file_url(bare)
        status, report = generate(
            "0.2.4~rc1",
            self.catalog([{"key": "MOVE_REF", "url": url, "fallback": "release"}]),
            self.base,
            self.out,
            {url: local},
            self.scratch,
            {"MOVE_REF": older},
        )
        self.assertEqual(status, 0, report)
        self.assertEqual(report["decisions"][0]["status"], "accepted")
        self.assertIn("refs/heads/main", report["decisions"][0]["refs"])

    def test_named_phase_branch_wins_over_older_integration_branches(self):
        repo = self.root / "phase"
        init_repo(repo, "work/0.2.2-selected-integration")
        git(repo, "checkout", "-q", "-b", "work/0.2.4-integration")
        tip = commit_file(repo, "phase.txt", "phase\n", "phase")
        bare = self.root / "phase.git"
        bare_clone(repo, bare)
        url = file_url(bare)
        status, report = generate(
            "0.2.4~rc1",
            self.catalog(
                [
                    {
                        "key": "PHASE_REF",
                        "url": url,
                        "fallback": "none",
                        "integration_branch": "work/0.2.4-integration",
                    }
                ]
            ),
            self.base,
            self.out,
            {url: repo},
            self.scratch,
        )
        self.assertEqual(status, 0, report)
        self.assertEqual(report["decisions"][0]["commit"], tip)
        self.assertIn("refs/heads/work/0.2.4-integration", report["decisions"][0]["refs"])

    def test_integration_tip_is_accepted_without_a_release_branch(self):
        repo = self.root / "only-integration"
        tip = init_repo(repo, "work/0.2.4-integration")
        bare = self.root / "only-integration.git"
        bare_clone(repo, bare)
        url = file_url(bare)
        status, report = generate(
            "0.2.4~rc1",
            self.catalog([{"key": "ONLY_REF", "url": url, "fallback": "none"}]),
            self.base,
            self.out,
            {url: repo},
            self.scratch,
        )
        self.assertEqual(status, 0, report)
        self.assertIn(f"ONLY_REF={tip}\n", self.out.read_text())

    def test_side_branch_explicit_pin_does_not_write_a_partial_file(self):
        repo = self.root / "side"
        init_repo(repo)
        git(repo, "checkout", "-q", "-b", "work/rc9-userns-owner-check")
        side = commit_file(repo, "side.txt", "side\n", "side")
        bare = self.root / "side.git"
        bare_clone(repo, bare)
        url = file_url(bare)
        self.out.parent.mkdir(parents=True, exist_ok=True)
        self.out.write_text("OLD\n")
        status, report = generate(
            "0.2.4~rc1",
            self.catalog([{"key": "SIDE_REF", "url": url, "fallback": "release"}]),
            self.base,
            self.out,
            {url: repo},
            self.scratch,
            {"SIDE_REF": side},
        )
        self.assertEqual(status, 1)
        self.assertEqual(report["decisions"][0]["status"], "side-branch")
        self.assertEqual(self.out.read_text(), "OLD\n")

    def test_annotated_tag_does_not_hide_a_local_only_commit(self):
        repo = self.root / "tagged"
        init_repo(repo)
        git(repo, "checkout", "-q", "-b", "release")
        release = commit_file(repo, "release.txt", "release\n", "release")
        git(repo, "tag", "-a", "v0.2.3", "-m", "v0.2.3")
        git(repo, "checkout", "-q", "main")
        bare = self.root / "tagged.git"
        bare_clone(repo, bare)
        local_only = commit_file(repo, "local.txt", "local\n", "local only")
        url = file_url(bare)
        catalog = self.catalog([{"key": "LOCAL_REF", "url": url, "fallback": "release"}])
        status, report = generate(
            "0.2.4~rc1",
            catalog,
            self.base,
            self.out,
            {url: repo},
            self.scratch,
            {"LOCAL_REF": local_only},
        )
        self.assertEqual(status, 1, report)
        self.assertEqual(report["decisions"][0]["status"], "local-only")
        self.assertFalse(self.out.exists())
        accepted = self.root / "tagged-accepted.env"
        status, report = generate(
            "0.2.4~rc1",
            self.catalog([{"key": "RELEASE_REF", "url": url, "fallback": "none"}]),
            self.base,
            accepted,
            {url: repo},
            self.scratch / "tagged-release",
            {"RELEASE_REF": release},
        )
        self.assertEqual(status, 0, report)
        self.assertEqual(report["decisions"][0]["status"], "accepted")
        self.assertIn("refs/tags/v0.2.3", report["decisions"][0]["refs"])
        self.assertIn(f"RELEASE_REF={release}\n", accepted.read_text())

    def test_local_only_pin_is_rejected(self):
        repo = self.root / "local"
        init_repo(repo)
        bare = self.root / "local.git"
        bare_clone(repo, bare)
        publisher = self.root / "publisher"
        git(self.root, "clone", "-q", str(bare), str(publisher))
        git(publisher, "config", "user.name", "Fixture")
        git(publisher, "config", "user.email", "fixture@example.invalid")
        commit_file(publisher, "upstream.txt", "published\n", "published advance")
        git(publisher, "push", "-q", "origin", "HEAD:main")
        commit_file(publisher, "merge.txt", "temporary merge\n", "review merge")
        git(publisher, "push", "-q", "origin", "HEAD:refs/pull/1/merge")
        local_only = commit_file(repo, "local.txt", "local\n", "local only")
        url = file_url(bare)
        status, report = generate(
            "0.2.4~rc1",
            self.catalog([{"key": "LOCAL_REF", "url": url, "fallback": "release"}]),
            self.base,
            self.out,
            {url: repo},
            self.scratch,
            {"LOCAL_REF": local_only},
        )
        self.assertEqual(status, 1)
        self.assertEqual(report["decisions"][0]["status"], "local-only")
        self.assertFalse(self.out.exists())

    def test_ancestor_of_main_is_accepted_and_a_side_branch_that_contains_it_is_not(self):
        repo = self.root / "ml"
        required = init_repo(repo)
        main_tip = commit_file(repo, "later.txt", "later\n", "later")
        git(repo, "checkout", "-q", "-b", "work/0.2.4-debian-kilix-ml", required)
        side = commit_file(repo, "side.txt", "side\n", "side")
        git(repo, "checkout", "-q", "main")
        bare = self.root / "ml.git"
        bare_clone(repo, bare)
        url = file_url(bare)
        catalog = self.catalog(
            [{"key": "KILIX_ML_REF", "url": url, "fallback": "release", "contains": required}]
        )
        status, report = generate(
            "0.2.4~rc1", catalog, self.base, self.out, {url: repo}, self.scratch
        )
        self.assertEqual(status, 0, report)
        self.assertIn(required, report["decisions"][0]["detail"])
        self.assertIn(f"KILIX_ML_REF={main_tip}\n", self.out.read_text())
        rejected = self.root / "rejected.env"
        rejected.write_text("KEEP\n")
        status, report = generate(
            "0.2.4~rc1",
            catalog,
            self.base,
            rejected,
            {url: repo},
            self.scratch / "again",
            {"KILIX_ML_REF": side},
        )
        self.assertEqual(status, 1)
        self.assertEqual(report["decisions"][0]["status"], "side-branch")
        self.assertTrue(git(repo, "merge-base", "--is-ancestor", required, side).returncode == 0)
        self.assertEqual(rejected.read_text(), "KEEP\n")

    def test_missing_ancestor_on_a_release_branch_is_rejected(self):
        repo = self.root / "missing"
        init_repo(repo)
        other = self.root / "other"
        init_repo(other)
        required = commit_file(other, "required.txt", "required-only\n", "required")
        bare = self.root / "missing.git"
        bare_clone(repo, bare)
        url = file_url(bare)
        status, report = generate(
            "0.2.4~rc1",
            self.catalog([{"key": "KILIX_ML_REF", "url": url, "fallback": "release", "contains": required}]),
            self.base,
            self.out,
            {url: repo},
            self.scratch,
        )
        self.assertEqual(status, 1)
        self.assertEqual(report["decisions"][0]["status"], "missing-ancestor")
        self.assertFalse(self.out.exists())

    def test_side_branch_submodule_rejects_the_parent(self):
        child = self.root / "child"
        init_repo(child)
        git(child, "checkout", "-q", "-b", "work/side-only")
        side = commit_file(child, "side.txt", "side\n", "side")
        child_bare = self.root / "child.git"
        bare_clone(child, child_bare)
        parent = self.root / "parent"
        init_repo(parent)
        (parent / ".gitmodules").write_text(
            '[submodule "third_party/child"]\n'
            "\tpath = third_party/child\n"
            f"\turl = {file_url(child_bare)}\n"
        )
        git(parent, "add", ".gitmodules")
        git(parent, "update-index", "--add", "--cacheinfo", f"160000,{side},third_party/child")
        git(parent, "commit", "-q", "-m", "link side submodule")
        parent_bare = self.root / "parent.git"
        bare_clone(parent, parent_bare)
        url = file_url(parent_bare)
        status, report = generate(
            "0.2.4~rc1",
            self.catalog([{"key": "KILIX_REF", "url": url, "fallback": "release", "submodules": True}]),
            self.base,
            self.out,
            {url: parent, file_url(child_bare): child},
            self.scratch,
        )
        self.assertEqual(status, 1, report)
        self.assertEqual(report["decisions"][0]["submodules"][0]["status"], "side-branch")
        self.assertFalse(report["decisions"][0]["accepted"])
        self.assertFalse(self.out.exists())

        local_commit = commit_file(parent, "local.txt", "local\n", "local parent")
        status, report = generate(
            "0.2.4~rc1",
            self.catalog([{"key": "KILIX_REF", "url": url, "submodules": True}]),
            self.base,
            self.out,
            {url: parent},
            self.scratch / "local-parent",
            {"KILIX_REF": local_commit},
        )
        self.assertEqual(status, 1, report)
        decision, = report["decisions"]
        self.assertEqual(decision["status"], "local-only")
        child_decision, = decision["submodules"]
        self.assertEqual(child_decision["commit"], side)
        self.assertEqual(child_decision["status"], "side-branch")
        self.assertFalse(self.out.exists())

    def test_published_submodule_is_accepted(self):
        child = self.root / "child-ok"
        child_tip = init_repo(child)
        child_bare = self.root / "child-ok.git"
        bare_clone(child, child_bare)
        parent = self.root / "parent-ok"
        init_repo(parent)
        (parent / ".gitmodules").write_text(
            '[submodule "third_party/child"]\n'
            "\tpath = third_party/child\n"
            f"\turl = {file_url(child_bare)}\n"
        )
        git(parent, "add", ".gitmodules")
        git(parent, "update-index", "--add", "--cacheinfo", f"160000,{child_tip},third_party/child")
        git(parent, "commit", "-q", "-m", "link published submodule")
        parent_bare = self.root / "parent-ok.git"
        bare_clone(parent, parent_bare)
        url = file_url(parent_bare)
        status, report = generate(
            "0.2.4~rc1",
            self.catalog([{"key": "KILIX_REF", "url": url, "fallback": "release", "submodules": True}]),
            self.base,
            self.out,
            {url: parent, file_url(child_bare): child},
            self.scratch,
        )
        self.assertEqual(status, 0, report)
        self.assertTrue(report["decisions"][0]["submodules"][0]["accepted"])
        self.assertIn("KILIX_REF=", self.out.read_text())

    def test_cli_rejects_a_side_pin_and_accepts_a_release_pin(self):
        repo = self.root / "cli"
        tip = init_repo(repo)
        git(repo, "checkout", "-q", "-b", "work/topic")
        side = commit_file(repo, "side.txt", "side\n", "side")
        git(repo, "checkout", "-q", "main")
        bare = self.root / "cli.git"
        bare_clone(repo, bare)
        url = file_url(bare)
        catalog = self.catalog([{"key": "CLI_REF", "url": url, "fallback": "release"}])
        script = ROOT / "qual" / "release-pins"
        rejected = self.root / "nope.env"
        rejected.write_text("OLD\n")
        failed = subprocess.run(
            [
                "python3",
                str(script),
                "--candidate",
                "0.2.4~rc1",
                "--catalog",
                str(catalog),
                "--base",
                str(self.base),
                "--out",
                str(rejected),
                "--scratch",
                str(self.scratch / "cli-reject"),
                "--local",
                f"{url}={repo}",
                "--commit",
                f"CLI_REF={side}",
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(failed.returncode, 0, failed.stdout + failed.stderr)
        self.assertEqual(rejected.read_text(), "OLD\n")
        accepted = self.root / "yes.env"
        passed = subprocess.run(
            [
                "python3",
                str(script),
                "--candidate",
                "0.2.4~rc1",
                "--catalog",
                str(catalog),
                "--base",
                str(self.base),
                "--out",
                str(accepted),
                "--scratch",
                str(self.scratch / "cli-accept"),
                "--local",
                f"{url}={repo}",
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(passed.returncode, 0, passed.stdout + passed.stderr)
        self.assertIn(f"CLI_REF={tip}\n", accepted.read_text())


class TreeGuardTests(unittest.TestCase):
    def test_release_manifest_names_the_release_and_its_tag(self):
        self.assertEqual((ROOT / "VERSION").read_text().strip(), "0.2.4")
        text = (ROOT / "releases" / "0.2.4.env").read_text()
        self.assertIn("PLEBIAN_OS_RELEASE_MODE=1\n", text)
        self.assertIn("PLEBIAN_OS_REF=v0.2.4\n", text)
        self.assertEqual(source_release(ROOT), "0.2.4")

    def test_renderer_rejects_a_path_shaped_candidate(self):
        with self.assertRaises(ValueError):
            render_env("PLEBIAN_OS_RELEASE_MODE=0\n", "../elsewhere", [])


if __name__ == "__main__":
    unittest.main()
