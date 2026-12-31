# Releasing Plebian-OS

Plebian-OS, [pleb](https://github.com/itsmygithubacct/pleb),
[kilix](https://github.com/itsmygithubacct/kilix), and
[kilix-95](https://github.com/itsmygithubacct/kilix-95) are one coordinated
stack. A release uses one version across all four repositories and records its
pinned source, toolchain, and media inputs and its Debian package-source policy.

## Release media is not unattended VM media

Build publishable installation media only from the clean annotated release tag
and its authoritative manifest:

```sh
version=0.2.1
git clone --branch "v${version}" https://github.com/itsmygithubacct/plebian-os.git os
cd os
PLEBIAN_OS_RELEASE="${version}" build/remaster-iso.sh '' \
    "plebian-os-${version}-amd64.iso"
sha256sum "plebian-os-${version}-amd64.iso"
```

The empty source argument makes the builder fetch and hash-check the exact
netinst URL from `releases/<x.y.z>.env`; a local netinst path may be supplied
instead, but it must match that manifest checksum. For 0.2.1 the controlling
requirements retain archived Debian 13.5.0 media independently of the newer
package snapshot.

The 0.2.2 manifest selects Debian 13.7.0 netinst media and signed live Debian
package repositories. Its empty `PLEBIAN_OS_APT_SNAPSHOT` is an explicit policy,
not a missing pin. Live package versions can change between installations;
`/var/lib/plebian-os/packages.list` and `apt-sources.list` record the versions
and indexes actually used.

Plebian-OS 0.2.2 also requires the offline Ollama runtime carrier. Keep the
archive outside the source checkout and name it through the shared
`PLEBIAN_OS_OLLAMA_CARRIER` environment variable; every ISO-building wrapper
passes that value through. The remaster command also accepts the carrier as
argument 3. If both forms are set, they must resolve to the same file. The
existing size and SHA-256 pins in `releases/0.2.2.env` are the byte acceptance
check; no carrier download is performed.

From 0.2.3 the Kilix Ask command model (LFM2) is a first-use download and is
not put on the media. `PLEBIAN_OS_COMMAND_MODEL_BUNDLE` is retired: the
remaster refuses it when set, so a build cannot silently omit an archive its
operator meant to ship. The release still publishes the delivery's archive as a
kilix-needle release asset, at the URL `provision/command-model.json` pins,
before the image is released, because first use downloads it from there.

For 0.2.2 and later releases, remastering selects the carrier pins from
`releases/<VERSION>.env` and checks its declared version before accepting the
archive. The media carries that exact manifest as `ollama-release.env` for
preseed and firstboot. Maintenance versions use their own manifest, such as
`releases/0.2.2.1.env`. An explicit RC source tag does not change the numeric
OS version: `v0.2.3-rc1` with `VERSION=0.2.3` requires `releases/0.2.3.env`.
Prepare the matching manifest before building or updating; no older or
latest-release manifest is used as a fallback.

For example, from the clean `v0.2.2` checkout, with the release asset available
locally:

```sh
version=0.2.2
export PLEBIAN_OS_OLLAMA_CARRIER=/path/to/ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz
PLEBIAN_OS_RELEASE="$version" build/remaster-iso.sh '' \
    "plebian-os-${version}-amd64.iso"
sha256sum "plebian-os-${version}-amd64.iso"
```

The same variable is honored by `build/acceptance-vm.sh`, `build/make-usb.sh`,
`build/install-vm-from-usb-iso.sh`, and `build/build_usb_image.py`. This command
builds the USB-style ISO without flashing a device:

```sh
PLEBIAN_OS_OLLAMA_CARRIER=/path/to/ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz \
    build/make-usb.sh
```

Standalone Debian conversion uses the same offline release asset. Run
`bootstrap.sh --ollama-carrier /path/to/ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz`
or set `PLEBIAN_OS_OLLAMA_CARRIER` before invoking the provisioner. Its
preflight verifies the manifest and carrier before package changes, stages the
selected manifest and carrier with root ownership and mode 0644, and performs
no carrier download. `--dry-run` prints the verification and staging plan.

The `build/acceptance-release-iso.sh` lane consumes an already-built ISO and
reports the carrier input from the verified release manifest. It leaves the ISO unchanged.

The carrier is a deterministic archive of the verified Kilix Ollama source
closure and includes that closure's notices. Its 0.2.2 pin is **20,689,764
bytes**, SHA-256
`47cdb94ae64351242aee2e4391e87de1c7ff7f8cb579006b8dfd56353aaa6914`. Publish
`ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz` alongside the ISO as a release
asset, and include both files in `SHA256SUMS`. Anyone with the tagged source
checkout and this carrier asset can rebuild the ISO without rebuilding or
downloading the runtime binary.

The installer also publishes `/usr/share/doc/ollama-runtime/RELEASE-DISPOSITION`
(root:root, 0644) beside the carrier's `BUILD-CLOSURE` and the `notices/` tree.
It is OS-owned, not part of the carrier: its source is
`provision/ollama/RELEASE-DISPOSITION`, the same bytes are embedded in
`provision/plebian-os-install-kilix-ollama-runtime`, and the installer pins its
size and SHA-256. It records that 0.2.2 shipped the runtime with owner approval,
supersedes the `BUILD-CLOSURE` candidate disposition, and states that
reproducibility is only partial. Changing it means updating the embedded copy,
both pins and `tests/`; the `Ollama notices` acceptance check in
`build/build_vm_image.py` requires the installed bytes to match the pin.

Do not substitute an ISO from `artifacts/acceptance/`. Those images are
non-publishable test derivatives: they boot unattended, erase the target disk,
carry volume label `PLEBIAN-TEST-ERASES-DISK`, and have sibling warning files.
The release image retains the `PLEBIAN-OS <version> AMD64` volume identity and
interactive disk selection for real hardware.

## Installer personas and identity inventory

The 0.2.1 installer has four deliberately separate personas. Identity never
crosses between them implicitly.

| Persona | Identity and credential contract | Disk/network contract | Acceptance |
|---|---|---|---|
| Normal release ISO | Debian Installer asks for hostname, display name, Unix username, and a concealed password twice. The image carries no answered identity field and no known password. | Boot menus wait; partitioning and destructive confirmation remain interactive; SSH is absent. | Install a non-default 32-character account and hostname in both BIOS and UEFI lanes. |
| Unattended VM/CI derivative | The caller explicitly supplies username and hostname and either a crypt hash through a protected input or lets the harness generate a strong one-time credential. Plaintext is never an argument, environment value, build record, or log field. | Explicitly non-publishable; SSH, autoboot, and unattended partitioning are enabled only for this derivative. | The harness owns the temporary credential, verifies the guest, then expires it. |
| Upgrade from 0.2.0 | Existing username, uid, home, password hash, hostname, login policy, and ownership are retained. Installer questions never run during an upgrade. | The selected release closure moves transactionally. If the legacy default hash remains, password-based remote login is disabled for that account without disabling console login. | Run distinct retained-default-hash and changed-password fixtures through update and rollback. |
| Offline install | Uses the normal interactive identity flow. | Base installation completes from media; network-dependent firstboot work reports a bounded resumable failure and never changes identity. Optional models are not part of the base image. | Reach the login/recovery boundary with the recorded account intact, then resume core provisioning when networking is restored. |

Phase-0 inventory was frozen against `work/0.2.1-iso` commit
`3a05ea9cd31bbc0f8d153daa46734ac4b29212ed`. These are the fixed-identity or
credential-bearing sites that 0.2.1 must either remove from the normal image or
confine to the explicit automated/legacy persona:

| Baseline site | Assumption at the frozen baseline | Required disposition |
|---|---|---|
| `preseed/preseed.cfg:14-20,30,39-49` | Documents and answers hostname `plebian`, account `pleb`, display name, plaintext password, and weak-password policy. | Remove every normal-image identity answer and let Debian Installer ask. |
| `preseed/preseed.cfg:152-184` | Stages firstboot files but does not record which account Debian Installer created. | Atomically record the single DI-created account for firstboot. |
| `build/remaster-iso.sh:268-325` | Release mode requires `IMAGE_PASSWORD` and `RANDOM_PASSWORD`. | Refuse either key in release mode. |
| `build/remaster-iso.sh:386-461` | Derives every guest path from the preseeded username. | Permit an identity-free normal preseed; defer per-user paths to firstboot. |
| `build/remaster-iso.sh:1021-1110` | Generates/replaces the image password and asserts the shipped password as validity evidence. | Replace with interactive-versus-automated profile validation; never generate a release credential. |
| `build/build_vm_image.py:275-431,434-500,531-575,1706-1782` | Defaults the account, accepts plaintext `--password`/`IMAGE_PASSWORD`, and prints generated values. | Require explicit automated identity, protected credential input or harness-owned generation, and redact all output/evidence. |
| `build/build_usb_image.py:64-101,526-609` | Treats a physical USB build as a pre-answered identity image and accepts plaintext `--password`. | Make the default physical image interactive; require an explicit non-publishable automated profile for pre-answered identity. |
| `build/install-vm-from-usb-iso.sh:18-69` | Places the VM password in an environment variable and twice in process arguments. | Use one private, short-lived credential file and delete it on every exit. |
| `releases/0.2.0.env` | Publishes `IMAGE_PASSWORD=plebian` and `RANDOM_PASSWORD=0`. | Preserve as historical 0.2.0 evidence; omit and forbid both keys in 0.2.1. |
| `provision/plebian-os-provision.sh:328,529,627-652,2937-3025,3793-3801` | Has generic passwd/home validation, but silently chooses the lowest eligible uid and installs the legacy transition path on every fresh install. | Prefer the DI record, refuse ambiguous fallback, enforce Debian's username policy, and install the legacy transition only when its hash remains. |
| `provision/plebian-os-passwd:1-163` | Detects and changes the legacy default password through a narrow helper. | Retain only for 0.2.0 upgrades; add per-account remote-login neutralization and never use it as a fresh-install password API. |
| `provision/plebian-os-update.sh` and `provision/plebian-os-select-closure.sh` | Carry paths from the running user's home/session closure and do not rename accounts. | Preserve that behavior and reconcile the legacy remote-login policy during the adjacent release hop. |
| `tests/test_deferred_hardening.py`, `tests/test_disk_safety.py`, `tests/test_passwd_nag.py`, `tests/test_release_versioning.py`, `tests/test_remaster_contract.py`, `tests/test_build_vm_image.py`, `tests/test_build_usb_image.py` | Assert the outgoing fixed-credential behavior. | Replace with interactive-release, protected-automation, arbitrary-user, ambiguity, and legacy-upgrade regressions. |

Product-name uses of “Pleb” and storage names such as `/etc/pleb/session.env`
are not account assumptions. No `/home/pleb` path is present in the owned
provision/update/session scripts; the remaining numeric `1000` uses are uid
range policy and are not an equality assumption.

The release login session is the main Kilix instance, with its clickable page
strip and pane controls visibly present, Kilix 95 in its 95 flavor loaded as
page 1, and hard-kiosk respawn off. A bare first-page shell is an explicit
`--session shell` override, not the release default. Kilix Cap, Kilix TUI, and Kilix Land are
additional desktops whose immutable default source commits are
inherited through whichever Kilix commit a release selects; they do not receive
independent coordinated tags or top-level release-manifest keys. Adding a
desktop does not change the four-repository governance boundary.

The publishable image uses the `interactive-v1` identity profile: it contains no
answered hostname, display-name, username, or password question and carries no
known login. `IMAGE_PASSWORD`, `RANDOM_PASSWORD`, custom preseeds, SSH,
autoboot, and unattended disk selection are forbidden in release mode. The
separate `automated-v1` VM/CI derivative requires explicit identity plus a
protected mode-0600 credential input, or a harness-generated password that is
never logged and is expired after verification.

The first publishable version is **0.1.1**. The existing `v0.1.0` tags identify
an incomplete candidate and must never be moved or used for a published image.
The last published coordinated release is **0.2.3**, following nine release
candidates. Its tags and artifacts remain immutable. The next planned release is
**0.2.4**. Its media install the desktop and Kilix Ask from signed
Debian packages. The candidate manifest selects `PLEBIAN_OS_RELEASE_MODE=1`.
Publication still requires qualification of the exact candidate.

A maintenance release may append one positive decimal component without leading
zeroes: `MAJOR.MINOR.PATCH.MAINTENANCE`. Thus `0.2.2 < 0.2.2.1 < 0.2.3`.
This is the stack's release format, not Semantic Versioning. Three-part releases
remain valid. Release ordering, selectors and qualification tools accept both;
third-party Go and uv versions retain their existing validation.

Installed 0.2.2 tools cannot discover or select four-part releases. Bootstrap
with the selector extracted from the immutable target tag as described in
`releases/0.2.2.1-notes.md`. It deploys the target selector and updater within
the existing closure transaction. Do not replace installed source files by hand.


Two things 0.2.1 established that this procedure did not previously state, and
which bind every release after it:

- The release closure is no longer four components. 0.2.1 coordinates **nine**
  `*_REF` pins, including the system-monitor, desktop-SDK, IceWM, media-SDK and
  Waydroid roots. Advancing "all four coordinated `VERSION` files" is necessary
  and no longer sufficient.
- `PLEBIAN_OS_REF` in the release manifest must be the tag name itself
  (`v<x.y.z>`). The selector accepts only `v$TARGET` or the exact `$OS_COMMIT`,
  and no commit can contain its own SHA, so **a release-candidate commit is never
  promotable to the release tag** — finalizing always requires a new commit that
  sets this field.

Every release requires fresh-install acceptance. The source upgrade path
began at 0.1.7. **0.2.4 is a fresh-install baseline** for Debian packages.
Use the [package recovery checks](UPGRADING.md#release-gates) for this
target. The adjacent-release gate covers supported upgrade paths.

### Tags are created only by this procedure

A `vX.Y.Z` tag in any of the four repositories means "this commit is part of
published stack release X.Y.Z". Component repositories may bump their own
`VERSION` on `main` whenever their contract level changes, but **nobody pushes a
`vX.Y.Z` tag outside step 7 below**, and the four tags are pushed together.

### Published provenance corrections

If a published tag, note, manifest, or commit list disagrees with an immutable
artifact, do not move the tag and do not replace the original artifact. Establish
the artifact identity from its published checksum, embedded build info, and
checksummed source archive; verify that every recorded exact commit remains
fetchable. Then:

1. add a versioned provenance-correction document which records both the exact
   artifact closure and the conflicting public metadata;
2. correct the historical manifest to exact full commits and explain why a tag
   is not authoritative for that artifact;
3. update the release note, attach the correction as a new asset, and publish
   the correction asset's own SHA-256 without rewriting the original
   `SHA256SUMS`; and
4. add regression coverage for the corrected commits and correction-asset
   hash.

The correction must distinguish historical metadata from artifact identity and
state the authority order used for verification. Replacing one provenance error
with a moved public tag is forbidden.

### Why 0.1.3 through 0.1.6 do not exist as releases

The first two numbers were consumed by component `VERSION` bumps that marked Kilix SDK
levels 1.3 and 1.4 (and Kilix-95's adoption of them), without a closure, an
acceptance run, or an image. `0.1.3` was never tagged in any repository. `0.1.4`
was additionally pushed as a **Kilix-only** `v0.1.4` tag, before this rule
existed; that tag is published and is therefore left exactly where it is rather
than moved or reused. Neither number can become a coordinated release — a 0.1.4
closure would either have to pin Kilix at that tag, which no longer matches the
work the other three repositories depend on, or re-point a published tag. 
`0.1.5` failed differently, and is the more instructive case: it was prepared
in full — all four `VERSION` files mirrored, release notes written, and a
closure whose every upstream input was verified against its official source —
and then never built, accepted, or tagged while the components kept moving.
Preparation is not a release. Its notes and its verified pins were folded into
the 0.1.6 candidate rather than shipped under a number no artifact would carry,
and `releases/0.1.5.env` was renamed rather than kept: a closure file present
for a version with no image claims a reproducibility guarantee that does not
exist. 0.1.6 itself reached local candidate tags and an artifact, but neither
was published. Further flash-safety and acceptance fixes changed the intended
source before publication, so that candidate was retired and its work moved to
0.1.7 instead of moving or publishing a stale tag.

0.1.7 subsequently retired the candidate 0.1.6 closure and became the published
fresh-install baseline; no closure was back-filled for 0.1.3, 0.1.4, or 0.1.5.
`releases/<x.y.z>.env` is the reproducible input manifest for an image that was
actually built and accepted, not a changelog.

The lesson each of the four teaches is the same one: a version number is
spent the moment it appears in a `VERSION` file or a heading, whether or not
anything ships. Bump component `VERSION` files toward the release you are
actually cutting.

## Version commands

| Component | Command |
|---|---|
| Plebian-OS | `plebian-os-update --version`, `plebian-os-provision --version` |
| pleb | `pleb --version` |
| kilix | `kilix --kilix-version` (`kilix --version` reports its engine) |
| kilix-95 | `python3 main.py --version` |

## Release closure

`releases/<x.y.z>.env` must include:

- the coordinated source refs for all four repositories;
- for 0.2.1, complete exact-commit/canonical-repository/empty-branch tuples for
  `KILIX_SYSTEM_MONITOR`, `KILIX_DESKTOP_SDK`, `KILIX_ICEWM`,
  `KILIX_MEDIA_SDK`, and `KILIX_WAYDROID`. These are release-root selectors:
  component versions remain in their owner manifests and child gitlink commits
  remain facts of the selected Git trees rather than duplicate env pins;
- a stable Debian archive URL, SHA-256, and positive byte ceiling for the
  source netinst;
- an explicit `PLEBIAN_OS_APT_SNAPSHOT` declaration: empty selects signed live
  Debian `trixie`, `trixie-updates`, and `trixie-security` repositories, as in
  0.2.2; a `snapshot.debian.org` timestamp selects a historical install closure.
  Omitting the key is invalid. Installed machines track live Debian security
  and point-release suites after successful provisioning or migration;
- the fallback kitty bundle version and SHA-256;
- the exact Go version and either archive SHA-256 values for every supported
  build architecture or an exact authenticated Debian backports package version;
- pinned installer versions/checksums and a positive download byte bound for
  any optional network installers that are enabled (currently `uv`);
- when `PLEBIAN_OS_INSTALL_VOICE_MODEL=1`, the full Kilix Voice source ref,
  library version/URL/SHA-256, and acoustic-model URL/SHA-256. The flag records
  those pins. Speech weights are included as needed: `small-en-us` and
  `whistle` ship with the image and may be installed for the desktop user.
  `lgraph-en-us`, `vibevoice-asr-bitnet`, `whisper-small-en` and
  `whisper-medium-en` stay first-use pulls and are not downloaded unattended
  (from 0.2.3 an online upgrade also installs `whisper-medium-en` as a
  Playalong default unless the Playalong models were declined). The advertised
  `small-en-us` URL and SHA-256 must be the ones kilix-content's
  `vosk-model-small-en-us-0.15` asset record carries, because that record is
  what the first-use screen and the F100 carrier read. The pinned Voice source
  must expose the exact `kilix.speech.models/v1` document through download-free
  `kilix-stt --models --json`; a consumer-specific copied catalog is not a
  release substitute.

Release mode fails closed when a required key is missing, a value violates its
manifest policy or remains a placeholder, the checkout is dirty, or the
manifest's OS ref does not resolve to the checked-out Plebian-OS commit. The
image records the transformed preseed, source ISO, refs, runtime configuration,
and tool pins in `/etc/plebian-os/build-info.env`; final package and resolved
source/tool manifests are written under `/var/lib/plebian-os/`.

## Upgrade support

[`releases/upgrade-policy.json`](releases/upgrade-policy.json) is the
machine-readable contract and [UPGRADING.md](UPGRADING.md) is its normative
explanation. 0.1.7 must be installed fresh from any older build. Beginning with
the next published release, the supported default hop is from the immediately
previous published release, regardless of unused version numbers between them.
A skip over a published release is supported only when the exact path is named
and accepted.

The [0.2.4 release notes](releases/0.2.4-notes.md#install-and-update)
establish a fresh-install baseline for the move to Debian packages.
The `target_exceptions` entry for 0.2.4 applies only to this target.
Require fresh installation, package recovery and their provenance.
The 0.2.3 converter is best effort and unqualified. APT updates a
packaged system without providing checkout rollback.

A supported upgrade must move the complete release-controlled closure together while
preserving user files, application/game/provider state, shared settings,
operator session choices, and custom desktop state. An induced failure must
restore the prior coherent runtime and configuration. Reinstalling successfully
or passing fresh-install acceptance does not satisfy this gate.

### Closure selection for source releases through 0.2.3

Beginning with 0.2.2, `plebian-os-update` resolves the highest published stable
`vX.Y.Z` tag by default, extracts that target's
[`provision/plebian-os-select-closure.sh`](provision/plebian-os-select-closure.sh),
uses it to atomically select the target closure, and relaunches the target's
newly installed updater. `--revalidate-current` is the explicit no-hop recovery
mode. The selector reads `releases/<x.y.z>.env` out of the published target tag;
the target release therefore continues to own both the closure and the code
which validates it.

`releases/<x.y.z>.env` is the closure; the selector is what makes it selectable.
So a release is only shippable when the selector accepts its manifest —
completeness, exact 40-character component commits, empty branch keys, an
explicit live or timestamped Debian package-source policy, engine and Go pins,
an all-or-nothing optional closure such as Kilix Voice, and a
`PLEBIAN_OS_VERSION` that agrees with both the release identifier and the release
commit's `VERSION`. Selecting is the same discipline
`load_release_manifest` applies at build time, one step earlier in the operator's
hands. If a release introduces a new release-controlled key, add it to
`RELEASE_CONTROLLED_KEYS` in the selector (and to the required lists if the
release cannot build without it), to Pleb's F109 key-ledger/read surface, and
to the rendered `closure.env` contract in the same coordinated release change
that adds it to the manifest;
the selector adds keys the installed release never had, but only ones it knows
are release-controlled. The selector must prove that every selected component
commit is reachable from an advertised public head or tag; a server accepting
a fetch-by-SHA is not sufficient publication evidence. It compares the four
directly installed Git checkouts and verifies the five additional 0.2.1 release
roots through private advertised-ref mirrors before rendering the new
configuration, so a higher coordinated version cannot hide a component
downgrade or an unpublished pin.
`PLEBIAN_OS_DESKTOP` and `PLEBIAN_OS_KIOSK` are explicitly classified
differently: their manifest values are fresh-image defaults. The selector
validates and reports them, but never writes them to `closure.env`; the
installed operator policy in `/etc/default/plebian-os` remains unchanged.
It is installed on PATH as part of
the transactional OS layer beginning with 0.1.9. The selection
transaction also installs the exact target updater and backs up the prior
updater, selector, and session together. This is required whenever the target
changes the updater's payload set, dependency policy, validation, or final
provenance contract: replacing an already-running source-release updater later
cannot change the process which is performing that hop.

The target release notes put the operator's
`pleb update --to <x.y.z> --dry-run` and `pleb update --to <x.y.z>` block beside
the selector recovery block. The release gate exercises both shapes: an image
delegates through the installed OS updater, while a standalone Pleb install
uses its private Plebian-OS object cache and deploys no OS-layer tools. A new
release key is incomplete unless the manifest, selector classification,
Pleb read/ledger surface, split-closure rendering, and both-shape fixtures move
together.

## Cutting `<x.y.z>`

1. Update `VERSION` and each repository's release notes
   (`CHANGELOG.md` in Plebian-OS/Pleb and `docs/release-notes.md` in
   Kilix/Kilix-95). Create and review `releases/<x.y.z>.env`; verify every URL
   and checksum from its official upstream source. Advance
   `KILIX_COMMIT` in `kilix-95/.github/workflows/test.yml` to this release's
   Kilix commit: Kilix owns the SDK, so a stale pin leaves Kilix-95's CI testing
   an old pairing and reporting green while the shipped combination is untested.
   Its advisory `pairing` job runs the same suite against Kilix's branch head; a
   red result there is the early warning that this pin — or the provider — needs
   to move. Confirm the release manifest omits `IMAGE_PASSWORD` and
   `RANDOM_PASSWORD`; `remaster-iso.sh` must refuse either key and every custom
   identity input in release mode. For 0.2.4, document the fresh-install
   requirement, APT recovery and the limits of conversion. For releases
   supporting the source upgrade path, name the immediately
   previous published release as the supported upgrade source and reserve a
   provenance section for the upgrade acceptance result. Name any supported
   direct skip separately; silence means the skip is unsupported. Write the
   operator's exact closure-selection command into the release notes — the
   fetched-tag block in [UPGRADING.md](UPGRADING.md), with this version
   substituted throughout. A release whose notes do not carry that block has not
   shipped the mechanism UPGRADING.md requires; step 4 is where it gets proven.
2. Run each repository's complete test/lint suite and integration contract
   tests. Run them in a clean environment and outside a live Kilix session:
   exported `KILIX_*` values and a user's persisted `kilix.env`
   (`KILIX_DESKTOP_FLAVOR`, `KILIX_CHROME_*`) reach several suites and turn
   them red for reasons that have nothing to do with the code. Kilix-95's
   `tests/run.py` resolves Kilix from the shared source root, so
   its result reflects whatever is in that working tree. Confirm all four
   repositories also pass their 0.2.1 isolated-runner contract: a minimal,
   allowlisted environment; private HOME and XDG roots; no inherited Kilix
   session variables; bounded process, socket, service, display, input, audio,
   GPU, network, and clock dependencies; and no leaked state or child process.
   Record both clean-console and live-Kilix results in the release evidence.
   A suite that passes only because of the operator's ambient session is a
   release failure. Confirm all four `VERSION` files read the release version,
   confirm all four worktrees are
   clean, review their exact commits, and commit the coordinated changes.
   Immediately before tagging, confirm those
   commits are still the intended branch tips; classify any newer commit as
   either part of this release or explicitly post-release. For the pinned Kilix
   commit, inspect its `src/go.mod` `toolchain` line and pin an exact compiler
   that satisfies it. Archive selections require architecture hashes. Debian
   selections require the matching exact package version and live apt policy;
   verify that `GOTOOLCHAIN=local` and the selected compiler reach the engine
   build, so its declaration cannot trigger a second toolchain download.
3. Publish every dependency release asset the closure downloads **before**
   any OS tag, and verify each by anonymous download and SHA-256. For 0.2.3
   these are:
   - the kilix-needle `lfm2-kilix-commands-20261115-v10` release, with the
     archive `provision/command-model.json` pins;
   - the Go mirror release `debian-go-1.27.4-1-bpo13-1`;
   - the default-models bundle at the release-independent tag
     `default-models-0221` (the same bytes and SHA-256 that
     `provision/default-models.json` pins).

   An installed machine downloads them by URL from the closure, so a tag that
   names an unpublished asset ships an update that fails. Then push the
   reviewed commits **without tags**. Firstboot fetches the exact
   component SHAs from GitHub, so the pinned acceptance guest cannot test an
   unpublished object. A failed acceptance is fixed with new commits; no
   immutable release ref has been published at this point.
4. Create **local, annotated** `v<x.y.z>` candidate tags on the reviewed
   commits. Do not push the tags yet. This lets `PLEBIAN_OS_REF=v<x.y.z>` resolve
   while the strict release-image checkout guard is active.
   For 0.2.4, verify the manifest, the signed APT indexes and the
   package locks against the selected inputs. Check both architectures
   when staging the repository. Proceed to the fresh image build.

   For a supported source upgrade, validate the candidate selector on
   a machine installed from the previous release. Run this
   release's own `provision/plebian-os-select-closure.sh <x.y.z> --dry-run` out
   of the candidate tag and confirm it validates the closure and lists the
   release-controlled keys that move. A release whose own selector refuses its
   manifest is not cuttable — fix the manifest and retag rather than carrying an
   unselectable closure into the acceptance run.
5. Build the pinned artifact from the tagged Plebian-OS checkout:

   ```sh
   PLEBIAN_OS_RELEASE=<x.y.z> build/remaster-iso.sh '' \
       "plebian-os-<x.y.z>-amd64.iso"
   sha256sum "plebian-os-<x.y.z>-amd64.iso"
   ```

   Release builds read the image's offline payloads from local, verified input
   bundles. None of them is committed to the source repository. Supply each
   one by path before building; remaster checks it against its pin and refuses
   a mismatch:

   | Variable | Bundle | Pin |
   | --- | --- | --- |
   | `PLEBIAN_OS_DEFAULT_MODELS_BUNDLE` (required) | `default-models-0221.tar.xz`, the nine-model default bundle | `provision/default-models.json` |
   | `PLEBIAN_OS_DEMUCS_MODEL_BUNDLE` | `demucs-htdemucs-6s.tar` | `provision/demucs-model.json` |
   | `PLEBIAN_OS_PARADEE_MODEL_BUNDLE` and `PLEBIAN_OS_SPACY_MODEL_BUNDLE` (together) | Paradee 8M and `en_core_web_sm` | the image-model pins |
   | `PLEBIAN_OS_PP_OCR_DET_MODEL_BUNDLE`, `PLEBIAN_OS_PP_OCR_REC_MODEL_BUNDLE` | PP-OCRv6 small detector and recogniser | the image-model pins |
   | `PLEBIAN_OS_NEURONTE_ARCHIVE` | the slim Neuronte set | `provision/neuronte-payload.json` |
   | `PLEBIAN_OS_OLLAMA_CARRIER` (or argument 3) | the Ollama runtime carrier | `PLEBIAN_OS_OLLAMA_RUNTIME_*` |

   0.2.3 final ships LFM2 as a first-use download, so its ISO carries no
   command-model archive, and remaster refuses a set
   `PLEBIAN_OS_COMMAND_MODEL_BUNDLE`. Keep each bundle's
   SHA-256 in the build evidence; the provenance record names them.

   Set `PLEBIAN_OS_OLLAMA_CARRIER` to the local release asset specified
   by the selected manifest. **For 0.2.4**, use
   `ollama-0.40.16-kilix-unix-vulkan-amd64-r1.tar.xz`, exactly
   21,591,140 bytes with SHA-256
   `36da0d917dbbc7ae8751dc5ed181b5b3cc5c35c90a542e7138e9479084758101`.
   Check the name, size and digest in the strict ISO report. The image
   package contains the extracted runtime and notices. Keep the original
   archive beside the ISO and include both files in `SHA256SUMS`.

   For 0.2.2 and 0.2.3, the carrier is
   `ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz`.
   Those manifests require exactly 20,689,764 bytes with SHA-256
   `47cdb94ae64351242aee2e4391e87de1c7ff7f8cb579006b8dfd56353aaa6914`.
   The carrier is built from the verified Kilix Ollama source closure and
   carries its notices. Keep it next to the ISO for publication; it is an
   input asset and is never committed to the source repository. Generate the
   release checksum list from the directory containing both assets:

   ```sh
   sha256sum "plebian-os-0.2.2-amd64.iso" \
       "ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz" > SHA256SUMS
   ```

   Rebuild from a clean tagged source checkout using all inputs for the
   selected release. For 0.2.4 these include the locked packages and the
   model archives above.

Before the VM lanes, the bounded source controls can be recorded separately:

```sh
python3 build/acceptance-source.py --report <new-external-evidence-directory>
```

This requires a clean checkout and records its commit/tree, each suite's exit,
count, skips and log digest. It runs the existing install/update fault and
rollback controls, including the explicitly synthetic native package backend.
`passed-source-controls` does not satisfy an ISO, installed guest, adjacent
release upgrade, physical or human acceptance gate. Retain the report and
`SHA256SUMS` outside the source checkout.

6. Require automated guest verification and interactive acceptance of
   the exact release ISO. Use the same clean, tagged candidate for both.

   **Automated verification for 0.2.4.** Install the exact release ISO
   in separate disposable BIOS and UEFI guests without a network. Save
   a clean disk before the first login. Record the ISO SHA-256, tag
   object, commit, firmware, guest identity and each check's command,
   exit status and log digest in the report. Use a fresh copy for each
   recovery test. Verify the package signatures, installed versions,
   file ownership, embedded build record and offline Voice setup below.
   Check the desktop login, session and storage contracts. Complete
   firstboot with a connection and check the live Debian security
   sources, security-upgrade policy, a real APT update, restart,
   package recovery and clean builds of the installable catalog pins.
   Keep the before and after records, including all failures and skips.
   Require a passing report and its SHA-256 for every applicable gate.
   A missing result or a boot record alone leaves that gate open.

   The source wrapper clears release mode, omits the release Voice
   bundle and expects source checkouts, `/usr/local` paths and checkout
   rollback. It cannot qualify 0.2.4. Keep any results from that wrapper
   separately, including unsupported checks and failures.

   **Automated verification for source releases.** Run the instrumented
   wrapper from the candidate checkout.

   ```sh
   build/acceptance-vm.sh
   ```

   The wrapper refuses unless `HEAD`, `VERSION`, the manifest's OS ref, and the
   local candidate tag all identify the same clean commit. Only after proving
   that identity does it create a clearly non-publishable SSH/autoboot
   derivative while retaining the exact release-manifest media, Debian
   package-source policy, toolchain, component, voice, and provider pins.
   Clearing release mode for that derivative does not clear the release apt policy:
   `PLEBIAN_OS_LIVE_SECURITY_UPDATES=1` keeps live Debian security sources
   enabled after provisioning, moving historical snapshot installations to
   live sources when needed. Fresh 0.2.2 installs use live sources throughout,
   so the checks below test the policy users receive. VM, ISO, and report names
   include the release and candidate commit; an older candidate or unrelated
   `plebian-acceptance` VM is never deleted implicitly. Do not use `--replace`
   for an ordinary run. If a same-candidate rerun must replace evidence, inspect
   it first and opt in explicitly (or select new name/output/report overrides).

   The automated gate checks exact embedded build provenance, firstboot,
   component/session/storage contracts, live Debian security sources
   (`plebian-os-debian.sources`) with no global `Acquire::Check-Valid-Until`
   or `Acquire::Check-Date` override and the security-upgrade policy file, the
   voice setup, update/restart and clean builds of each installable
   catalog pin. For source installations it also checks the closure
   selector and byte-exact rollback after an induced OS-layer failure.
   Use each guest check's exit status to determine its result. The wrapper
   inherits the builder's 120-minute combined Debian-install and firstboot
   ceiling; pass a larger `--timeout` on a slower host or mirror. Retain the
   generated JSON and `.sha256`; only `status: "passed"` satisfies this lane.
   `--no-wait` or `--no-verify` is diagnostic and cannot satisfy release
   acceptance. The live switch also writes `plebian-os-debian-backports.sources`
   for `<codename>-backports`. The security-source check does not read that
   file, and apt's default priority leaves the suite unselected.

   **Interactive acceptance for all releases.** Validate and boot the
   exact, publishable bytes produced in step 5.

   ```sh
   build/acceptance-release-iso.sh \
       --iso "plebian-os-<x.y.z>-amd64.iso"
   ```

   This wrapper parses (never sources) the ISO's embedded build info,
   compares its complete recorded closure with `releases/<x.y.z>.env`, requires
   the candidate-tag commit, clean/release-mode provenance, disabled
   SSH/autoboot/unattended-disk flags, the release volume ID, and both BIOS and
   UEFI El Torito entries. It then starts distinct BIOS and EFI VMs using that
   exact ISO without remastering it. Its prebuilt-ISO harness uses the
   identity-free `--interactive-installer` mode and supplies no guest username,
   hostname, password, session, or sudo policy. Use `--dry-run` to perform every
   artifact validation and print both VM plans without creating anything. These
   strict installs are interactive by design; their JSON reports say
   `vm-started-no-verification` and are provenance/start records, not passing
   acceptance results.

   Complete the installer and the remaining operator checks in both strict ISO
   VMs before publication. Check the versioned Plebian-OS titles in the
   default, advanced, and accessible-dark menus, then enter the graphical
   installer and verify both banner variants. The angular-P mark must retain
   one eye, two hair strokes, and the complete orange `>_` cursor.
   Confirm the ISO volume ID is `PLEBIAN-OS <x.y.z> AMD64` and `/.disk/info`
   identifies Plebian-OS—not an unmodified “Official” Debian image.
   Mount the ISO and confirm both root READMEs identify an unofficial,
   non-endorsed Plebian-OS remaster, route derivative support to Plebian-OS,
   and retain Debian 13 base attribution. Check BIOS Help F1/F2/F9 and the
   text/graphical installer main menu for the same product boundary. F2 must
   list 4 GiB RAM, 20 GiB disk, and first-boot networking; F9 must distinguish
   `/cdrom/plebian-os/build-info.env` from `/etc/plebian-os/build-info.env`.
   Log into the installed guest and confirm the initial screen is Kilix-95 in
   page 1 of the main Kilix instance, with its page strip, status widgets, and
   pane controls visible—not a shell or content-only terminal. Confirm the
   provider is external Kilix-95 with the 95—not XP—flavor, and closing the
   Kilix OS window returns to LightDM rather than respawning.
   For 0.2.4, verify that the image package owns
   `/usr/share/plebian-os/kilix-voice.bundle` and
   `/usr/share/plebian-os/notices/kilix-voice/LICENSE`. Check the bundle
   against `KILIX_VOICE_BUNDLE_SHA256` in the image build record and
   require a single `refs/heads/main` at `KILIX_VOICE_REF`. Inspect the
   source and its history for unexpected assets before changing that pin.
   On an offline installation, run the read-aloud and catalogue checks
   below before any extra setup and again after Install. Use the installed
   user with no auxiliary source or voice overrides. Confirm that Install
   keeps the source origin and pin. Check that an incorrect speech
   setting or an altered bundle stops Install before APT changes.
   On a disposable copy, move the managed voice checkout aside while
   leaving the working runtime in place. Before firstboot completes,
   repeat `plebian-os-provision --prepare-offline-voice` as root and
   verify the restored revision and origin. Check the separate
   `/var/lib/plebian-os/offline-voice-prepared` record against the account
   and image. Require root ownership, mode `0600` and no firstboot
   completion marker. Verify a later Install preserves optional models
   present before it starts. Use controlled fixtures for model choices.
   Check that provisioning adds no optional models.
   Test an edited file and a
   changed origin separately. Each must stop setup and preserve the
   change. Restore the clean checkout and verify that setup succeeds.

   In an installed guest, complete these distribution-asset checks:

   - confirm VirtualBox audio input and output are enabled; run
     `kilix-tts --version`, `kilix-stt --version`, and
     `kilix-voiced --version`, then require `kilix-stt --print` to produce a
     dictation report. Require `kilix-stt --models --json` to pass the
     `kilix.speech.models/v1` schema gate with all six selected models
     (`small-en-us`, `lgraph-en-us`, `vibevoice-asr-bitnet`,
     `whisper-small-en`, `whisper-medium-en`, and `whistle`), exactly
     one selected default, truthful runtime-support flags, positive exact byte
     sizes, and the shared explicit install-and-default argv. This listing must
     not open the network or change installed/default state. Require the
     device-free acceptance smoke to synthesize a phrase with real espeak.
     **Include speech-model weights as needed.** Check `small-en-us`
     and `whistle` in the default Content bundle.
     After Install, verify both in the content store. Keep the read-aloud
     source bundle free of model weights. Fresh provisioning leaves Vosk's
     active model and library uninstalled; its stamp records
     `libvosk=skipped` and `model-small-en-us=skipped`.
     `lgraph-en-us`, `vibevoice-asr-bitnet`, `whisper-small-en`, and
     `whisper-medium-en` stay
     first-use pulls and must be absent as installed weights. Exercise that
     first-use path on `lgraph-en-us`: require the screen to show model id,
     upstream source URL and host, bytes, licence and licensor before any fetch;
     use `kilix models install vosk-model-en-us-0.22-lgraph` to display that
     licence screen. Decline once and prove no bytes or model directory
     appeared; then accept
     and require a receipt, verified download and atomic install matching that
     model's pinned catalog checksum. Do not download the 1.6 GiB VibeVoice
     weights to satisfy this paragraph. Old 0.2.1 receipts are not read, so accept
     again through the licence screen. Amp's unavailable-model refusal is
     silent. The supplied `--from DIR` installation records acceptance, but
     not file provenance. This guest check remains outstanding until a VM or
     ISO is built from the candidate; report it as untested until then, not as
     passed. Dictation itself requires the subsequently installed model and
     real weights. Grant VirtualBox host microphone permission and confirm the
     microphone stays closed with no explicit action;
   - on the pristine guest, exercise all five model-management surfaces against
     the same catalog. `kilix stt --models` and the Models tab must show both
     Vosk models, VibeVoice through the selected VibeASR provider, Whisper
     small.en and medium.en, and Whistle. Check runtime-support flags against the pinned
     catalog contract; support does not imply that model weights are installed.
     `kilix settings --section voice`, built-in WM Settings, and Kilix
     95 Settings must each offer **Install + use** for the selected model. Before
     installing `lgraph-en-us`, make it the pending default, click the terminal
     microphone, require the 124.5 MiB lazy-install confirmation, cancel it, and
     prove no model directory appeared. Before a covering Vosk receipt
     exists, an install action must refuse with the catalogue licence command;
     retain that result. Complete the explicit catalogue licence flow above,
     then retry **Install + use** through one settings surface. Require checksum
     verification and coherent Vosk/model defaulting,
     and use the other surfaces to verify the same installed/default state.
     Restore the release default before recording acceptance. Do not download
     the 1.6 GiB VibeVoice weights solely for this check; require the truthful
     runtime-support label and its explicit install/default action instead;
   - on 0.2.4 verify the installed `kilix-engine` package and its
     launchers against the signed index. On source installations,
     verify the Kilix engine is one physically contained
     `generations/build.*` directory selected by a relative `current`
     symlink, with regular executable `kitty` and `kitten` launchers,
     byte-exact `source-id`, and the single canonical
     `$KILIX_STATE_DIRECTORY/fork-built-ref`; reject any legacy Pleb-owned
     duplicate stamp;
   - exercise direct Kilix, Pleb, firstboot/provision, and whole-stack lock
     contention. On source installations, inject a failure after a
     same-source promotion and verify the
     exact prior `current`, `previous`, and stamp are restored while failed
     and otherwise unreferenced generations are safely collected;
   - verify `/usr/share/plebian-os/wallpapers/plebian-os.png` is
     `root:root`, mode `0644`, and has the expected tracked/build-info SHA-256;
   - verify `/etc/lightdm/lightdm-gtk-greeter.conf.d/50-plebian-os.conf` is
     `root:root`, mode `0644`, matches the build-info SHA-256, selects that
     wallpaper with `user-background=false`, and shows Plebian branding in both
     the normal greeter and the exhausted-firstboot recovery path;
   - open **Start > Help > Pleb Recovery Guide**, confirm it displays the
     installed `/usr/share/pleb/RECOVERY.md` on 0.2.4 or
     `/usr/local/share/doc/pleb/RECOVERY.md` on source installations.
     On 0.2.4, verify the guide describes APT repair, restoring a
     backup and repeating offline read-aloud setup. Check that it limits
     source selection and rollback to source installations. In the source
     instructions, verify both the full Plebian-OS dependency helper and
     the `libxxhash-dev` fallback;
   - verify a fresh Kilix desktop selects that stable wallpaper path, while an
     existing `.state.json` (including a custom wallpaper choice) remains
     byte-for-byte unchanged across reprovisioning and update;
   - for 0.2.4 verify the installed desktop package paths, versions
     and user data root. For source installations, verify firstboot records
     `~/.local/gpu_terminal/sources/{plebian-os,pleb,kilix}` plus
     `~/.local/gpu_terminal/sources/kilix-desktops/kilix-95` as the coordinated
     source layout and `~/.local/gpu_terminal/` as the data root in build info,
     session defaults, and final provenance; confirm `external`, `builtin`, and
     both `auto` outcomes seed only Pleb's `data/desktop` state, while launching
     Kilix-95 standalone uses its own packaged default wallpaper, independently
     of Pleb's desktop state;
   - verify the shared data root and its `pleb`, `kilix`, `kilix-95`, and
     `plebian-os` component roots are real, target-user-owned directories with
     mode `0700`; check every persisted category below them, including Pleb's
     config/state/cache/session/data and canonical `data/desktop`, Kilix's
     config/state/cache/session/build/data and every component of the configured
     prebuilt path, Kilix-95's config/state/cache/session/data, and Plebian-OS's
     session directory. Repeat after `pleb update`, `plebian-os-update`, and a
     reboot, preserving sentinel files throughout. Exercise Kilix-95 directly
     under a conventional umask, confirm its categories remain private, verify
     an external desktop override is not chmodded. On source installations
     only, verify that `plebian-os-update` refuses to run as root. On
     packaged systems a root invocation can upgrade packages. Exercise
     the APT transaction only in the disposable guest.
   - on source installations, exercise an update of every staged
     OS-layer file and an induced failure. Confirm rollback restores
     the prior wallpaper, LightDM greeter
     override, attribution, license, scripts, Pleb recovery guide (or removes
     newly introduced files/directories), and state;
   - verify the installed
     `/usr/share/plebian-os/notices/installer/ATTRIBUTION.md` and
     `/usr/share/plebian-os/notices/COPYING.GPL-2` are `root:root`, mode
     `0644`, match their expected hashes, and retain the attribution's working
     relative `../COPYING.GPL-2` reference.

   **For 0.2.4**, record the fresh BIOS and UEFI installs, packaged login,
   package versions and recovery from backup. Save a verified backup
   before changing the disposable guest. Check `pleb update --help` and
   `plebian-os-update --help` for the interrupted installation and
   package repair instructions. Neither should recommend uninstalling
   packages to repair them. Check that Preview refers to the release
   manifest for missing settings and does not suggest running the
   checkout selector. Reinstall an exact package
   from the signed repository and check its files, the user settings,
   `dpkg --audit` and `apt-get check`. Restore the backup to a separate
   disk and verify its contents. Record any earlier 0.2.4 package trial
   separately and identify any manual repair. Check that the 0.2.3 caller
   receives fresh-install guidance from the 0.2.4 selector during both
   dry run and apply, with no change to the installed closure. Do not claim
   a 0.2.3 upgrade or rollback. The selector and two-VM upgrade tests below
   apply to supported source upgrades. Neither 0.1.7 nor 0.2.4 has a
   supported upgrade source.

   For a supported source upgrade, also install the immediately previous
   published ISO in a fresh VM and complete all six gates in
   [UPGRADING.md](UPGRADING.md): verify the starting artifact/commits, create
   preservation sentinels, prove rollback under an induced failure, select the
   target closure with this release's own
   `provision/plebian-os-select-closure.sh` and then
   complete the upgrade and reboot, verify the target closure plus preserved
   choices, and record the exact result in release notes/provenance. Gate 4 runs
   the selector and the updater in that order and nothing privileged between
   them. Perform this using the path documented for installed users, not an
   unpublished developer checkout. A failed or missing upgrade run blocks
   publication.

   For that source upgrade, run F109's two-VM controller with an
   image guest installed from the immediately previous published ISO and a
   standalone Debian guest pinned to that ISO's exact Pleb and Kilix commits.
   Both guests must permit non-interactive reboot through the qualification
   account. Run as that installed Pleb user, without sudo. Keep their host keys
   in a dedicated known-hosts file:

   ```sh
   build/acceptance-release-hop-host.sh \
     --from <previous-x.y.z> --target <x.y.z> \
     --source-iso plebian-os-<previous-x.y.z>-amd64.iso \
     --source-sha256sums SHA256SUMS \
     --image-guest releaseci@<image-host> \
     --standalone-guest releaseci@<standalone-host> \
     --known-hosts <qualification-known-hosts> \
     --report <host-evidence-directory>
   ```

   The controller verifies the published ISO checksum, compares its embedded
   build information byte-for-byte with the image guest, derives all four
   starting commits from that artifact, and requires 2/2 distinct VM machine
   identities. In each guest it streams `acceptance-release-hop.sh`, which
   refuses a dirty or wrong-shaped installation, proves the exact starting
   closure, runs the target dry-run before mutation, plants 13/13 modified,
   untracked, license, asset, and catalog sentinels, induces a closure-commit
   failure, proves compensation, and then executes exactly one successful
   `pleb update --to` command. The image lane first proves the whole-stack
   dirty-checkout refusal without advancing the closure, then explicitly moves
   its ten checkout fixtures outside the checkouts with verified checksums,
   as required by [UPGRADING.md](UPGRADING.md). Those operator-resolved files
   are distinguished from the standalone lane's automatic preservation.
   The controller retrieves and verifies both
   `SHA256SUMS`, reboots each successful guest, and verifies the target release
   after reboot. The checksummed guest verifier also rechecks the exact installed
   source commits (all four on an image), selected closure, engine selectors and
   payloads, canonical engine stamp, configuration and all preservation sentinels.
   Engine, settings, checkout and preservation paths come from the installed
   Pleb checkout's configuration resolver at the same user privileges as the CLI,
   including persisted overrides. The runner records this binding and resolves
   it again during engine checks and after reboot; missing, unsupported or changed
   bindings fail instead of falling back to absent default paths. Both source
   generation payloads and prebuilt engine launchers are fingerprinted. Explicit
   session/closure file options must match the files selected by that resolver.
   A matching version string alone cannot pass the reboot gate.
   Retain the combined report and both 2/2 guest evidence sets;
   any runner, retrieval, checksum, reboot, or post-reboot failure leaves that
   lane at 0/1.
7. Re-check that every local tag resolves to the reviewed commit and that all
   worktrees remain clean. Only then push the four tags and publish the strict
   release artifacts and their checksum list. For 0.2.2, attach the ISO and
   `ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz` together; the carrier is exactly
   20,689,764 bytes with SHA-256
   `47cdb94ae64351242aee2e4391e87de1c7ff7f8cb579006b8dfd56353aaa6914`, and
   `SHA256SUMS` must cover both. The carrier is built from the Kilix Ollama
   source closure and contains its notices, so a user can rebuild the ISO from
   the tagged source plus that asset. Also publish a checksummed release source
   archive containing the exact tracked artwork, editable source, attribution,
   license text, and provenance records used for the image. Publish that source
   archive and provenance alongside the ISO as release assets, rather than
   relying only on a mutable branch checkout. These records support review and
   redistribution; they are evidence of the release inputs, not a legal
   opinion or guarantee.

If validation fails before publication, fix the problem in new commits and
delete/recreate only the **unpublished local candidate tags**. Once any tag is
published, never move or reuse it; increment the patch version instead.

## Installed version and update semantics

On 0.2.4, check installed package versions and the configured APT
repository. See [Installing 0.2.4](UPGRADING.md#installing-024). The
following source-update instructions apply through 0.2.3.

### Source installations

Release images keep exact refs in `/etc/pleb/session.env`. Consequently
`plebian-os-update` verifies and rechecks those same commits; it does not drift
to branch heads. To intentionally move an installed machine to another release,
select the target release's complete coordinated closure, then run
`plebian-os-update --restart`. Never mix pins from different releases. The
supported source versions, preservation guarantees, rollback behavior, and
release gate are defined in [UPGRADING.md](UPGRADING.md); anything older than
0.1.7 requires a fresh install.


### Updating an unpublished tagged candidate

A candidate image may run `plebian-os-update --restart` before its stable tag is
published. The updater permits this only when release mode is enabled, the selected
version is exact `X.Y.Z`, `PLEBIAN_OS_REF=vX.Y.Z`, the local tag is annotated, its
`VERSION` and manifest match the selected release-controlled values, and the
installed selector and updater are byte-for-byte those in that tag. This check
does not require checkout HEAD to equal the candidate: selecting a closure reads
the tag object and leaves the source checkout untouched. Development selections
and any mismatch remain refused.

### Explicit RC upgrade qualification

The release-hop host and guest runners accept `--release-tag vX.Y.Z-rcN`
alongside numeric `--target X.Y.Z`. This identity is forwarded to every dry-run,
induced failure and successful hop, checked in the successful release state,
and retained in the post-reboot checks. Stable `--latest` selection is unchanged.

An immutable older CLI such as the one shipped in 0.2.2 cannot parse this new
option. For that baseline, stage a separate verified Pleb checkout containing
`bin/pleb-release-hop` in each disposable guest and supply its same literal
absolute path with `--bootstrap-driver PATH --bootstrap-driver-ref COMMIT`.
The driver must be outside the participating installed checkout. It reads the
installed configuration and uses the installed checkout as the update target;
no preparatory checkout replacement is allowed. Reports distinguish
`explicit-legacy-bootstrap` from `installed-cli` and retain the exact driver
commit. A successful bootstrap lane qualifies that migration route only, not
an unavailable capability of the old installed CLI. Source fixture tests do
not qualify either image or standalone guests, reboot, rollback or user data.

An installed RC of the same version hops to its final without a bootstrap
driver. RC9's Pleb already accepts `--release-tag`, and its closure has no
`PLEBIAN_OS_RELEASE_TAG` because selectors before 0.2.3 did not write one.
Pass the published RC ISO, its manifest, the published RC tag object, and the
staged final tag object. `--source-sha256sums` must list the manifest; the
host checks `--from-release-manifest` against that line before the guest
sees the file. The guest runner reads the installed RC: from the closure
when the selector wrote one, or from build-info when a fresh image has no
`closure.env` and those bytes equal the RC ISO. On that fresh image,
`pleb update --show` resolves `PLEBIAN_OS_REF` from `session.env`, which
stores the commit, while build-info stores the RC tag. The build-info
`PLEBIAN_OS_COMMIT` peels the tag so the two compare. An upgraded image
guest still has its predecessor ISO's build-info. That hash must be the
single `build-info.env` named by `--predecessor-sha256sums` (the published
0.2.2 `SHA256SUMS` for the 0.2.2 disks). Any other build-info fails. The
guest shell-sources the closure and requires its Neuronte, Go, and satellite
keys to match `pleb update --show` and the RC manifest. After the hop the
closure's tag object must equal `--release-tag-object`. Rollback must restore
the session, closure, settings, the selector and updater, the engine
generation, and every component checkout HEAD, and must leave no
`release-hop` record (`active`, `phase`, `baseline`, `unselected-checkouts`). Pleb keeps one generation
of rollback: a record that a guest carried from an earlier completed hop is
replaced when the new hop starts and is not restored by the rollback. A fresh image has
no closure file, and the byte comparison is not recorded for that absence.
A standalone guest has no selector or updater, and those paths must stay
absent. Image recovery records are root-only and are read with `sudo -n`.
A `selection_tag=` line must equal `--from-release-tag-object`. A record that
still cannot be read is recorded as unreadable with status not-verified and
is not a pass. The hop then runs again and those
paths must match the post-hop record. The host's post-reboot
version check cannot tell the installed RC from the final, because both
report 0.2.3. The tag pin in the guest reboot verifier, and the
`PLEBIAN_OS_RELEASE_TAG` line in `show-after-reboot.txt`, carry that
distinction.

```sh
build/acceptance-release-hop-host.sh \
  --from 0.2.3 --target 0.2.3 \
  --release-tag v0.2.3 --from-release-tag v0.2.3-rc9 \
  --from-release-tag-object 532d238f65c4bc1dc82a817bab01a467e287ba16 \
  --release-tag-object <staged-v0.2.3-tag-object> \
  --source-iso plebian-os-0.2.3-rc9-amd64.iso \
  --source-sha256sums SHA256SUMS \
  --predecessor-sha256sums <published-0.2.2-SHA256SUMS> \
  --from-release-manifest plebian-os-0.2.3-rc9.env \
  --image-guest releaseci@<image-host> \
  --standalone-guest releaseci@<standalone-host> \
  --known-hosts <qualification-known-hosts> \
  --report <host-evidence-directory>
```

### Release identity: candidates and their final

From 0.2.3, a selection records the exact release tag and tag object it
selected, as `PLEBIAN_OS_RELEASE_TAG` and `PLEBIAN_OS_RELEASE_TAG_OBJECT` in
`closure.env`. An image built from a release tag records them in
`build-info.env`, `firstboot.env` and `session.env`. A recorded candidate
(`vX.Y.Z-rcN`) therefore moves to the published `vX.Y.Z` on a plain
`pleb update --latest` or `plebian-os-update`. A final never moves to a
candidate. A candidate moves to another candidate only through an explicit
`--release-tag`.

Machines selected before 0.2.3 record no tag. The 0.2.3 RC1–RC9 machines are
the last of these, so their notes tell them to move once with
`pleb update --to 0.2.3`. Before each final, confirm that:
- the final's `releases/<x.y.z>.env` names `PLEBIAN_OS_REF=v<x.y.z>`, because
  the selector refuses a manifest whose REF is neither the selected tag nor its
  commit;
- the built image records the tag and its object.
