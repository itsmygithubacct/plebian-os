# Release closure files

`<version>.env` is the complete, authoritative coordinated release closure.
It is the only file whose values are embedded in a release image.

`<version>.requirements` records exact decisions made before the rest of a
release closure can be finalized. Every key in it must also appear with the
same value in `<version>.env`. The ISO manifest loader and the installed
closure selector both enforce that equality; requirements never override or
silently supply a missing manifest value.

This separation lets a release policy be locked while component commit pins
are still moving, without publishing a misleading, incomplete release
manifest.

Beginning with 0.2.1, the closure also carries five repository-root tuples:
`KILIX_SYSTEM_MONITOR`, `KILIX_DESKTOP_SDK`, `KILIX_ICEWM`,
`KILIX_MEDIA_SDK`, and `KILIX_WAYDROID`. Each tuple has an exact 40-character
`_REF`, its canonical HTTPS `_REPO`, and a declared-empty `_BRANCH`. Component
versions and child gitlink SHAs are not duplicated here; they are verified from
the manifests and Git trees selected by those root commits.

The 0.2.2 terminal player selection uses `PLEBIAN_OS_MPV_URL`, `_SHA256`,
`_BYTES`, `_VERSION`, `_SOURCE_REF` and `_LAUNCHER_REF`. The requirements file
binds the exact published package; partial selections are refused by the image,
selector, provisioner and updater. Installation verifies the archive and payload,
retains the prior package for outer-transaction rollback, and records installed
file hashes. `plebian-os-mpv-runtime --verify` checks that installed selection.

## Selecting the default model archive

The 0.2.5 requirements pair the tuned Needle 2 panes weights with the
existing runtime. The nine previous model manifests stay the same.
With `VERSION` set to `0.2.5`, the image build, carrier generator, source
updater and Debian package build use `provision/default-models-0.2.5.json`.
The 0.2.4 inventory stays in `provision/default-models.json`. The installed
package carries just the selected inventory under the name `default-models.json`.

Run `python3 provision/install-default-models.py --print-pin` in the source
tree to find the inventory for the checkout. For 0.2.5, set
`PLEBIAN_OS_DEFAULT_MODELS_BUNDLE` to the local
`default-models-025-needle-v1.tar.xz`. The URL in the inventory is the
publication target. Verify the published download before releasing an image.

When cutting 0.2.5, advance the Kilix and Kilix 95 versions together and
refresh the desktop test pin. The release needs the corresponding project
packages and disc lock, apt sources, complete manifest and reviewed model
carrier. The installer checks that Kilix reports the same model inventory
as the image. Packaged systems continue to use apt for upgrades.
