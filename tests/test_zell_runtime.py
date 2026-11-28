import hashlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('zell_runtime', ROOT/'provision/install-zell-runtime.py')
runtime = importlib.util.module_from_spec(SPEC); SPEC.loader.exec_module(runtime)
ARCHIVE = ROOT/'provision/bundles/zell-0.1.1-x86_64.tar.xz'
PIN = ROOT/'provision/zell-runtime.json'


class ZellRuntimeTests(unittest.TestCase):
    def test_real_carrier_installs_offline_with_complete_dependencies(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = runtime.install(ARCHIVE, PIN, root/'app', root/'bin', root/'units')
            self.assertEqual(manifest['version'], '0.1.1')
            self.assertTrue((root/'bin/zell').is_file())
            for name in ('zell_os','zell_system','zell_files','zell_schedule','zell_devices','zell_audio','zell_paths', 'zell_agents', 'zell_mana'):
                self.assertTrue((root/'app/tools'/(name+'.py')).is_file())
            subprocess.run([sys.executable, '-I', '-c',
                'import sys; sys.path.insert(0, sys.argv[1]); import zell_os, zell_mana; zell_os.load_tasks()',
                str(root/'app/tools')], check=True, capture_output=True, timeout=20)
            unit = (root/'units/kilix-secrets.service').read_text()
            self.assertIn(str(root/'app/libexec/kilix-secretsd'), unit)
            self.assertIn('ProtectSystem=strict', unit)
            self.assertFalse((root/'app/state').exists())
            self.assertFalse((root/'app/vault').exists())

    def test_provenance_requires_matching_pin_and_v9_weights(self):
        commit = 'a' * 40
        for weights, pinned, error in (
            ('weights/neuronte-split-v9.nrt', commit, None),
            ('weights/neuronte-split-v9.nrt', 'b' * 40, 'commit does not match'),
            ('weights/neuronte-split-v4.nrt', commit, 'missing weights/neuronte-split-v9'),
        ):
            with self.subTest(weights=weights, pinned=pinned), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                bundle = root/'zell.tar.xz'
                pin = json.loads(PIN.read_text())
                payload = {name: b'fixture' for name in runtime.REQUIRED | {weights}}
                payload['VERSION'] = (pin['version'] + '\n').encode()
                inventory = {name: dict(bytes=len(data), mode=0o644, sha256=hashlib.sha256(data).hexdigest())
                             for name, data in payload.items()}
                payload['runtime.json'] = json.dumps(dict(
                    schema='kilix.zell.runtime/v1', version=pin['version'], architecture=pin['architecture'],
                    neuronte_commit=commit, files=inventory,
                )).encode()
                with tarfile.open(bundle, 'w:xz') as archive:
                    for name, data in payload.items():
                        info = tarfile.TarInfo(name)
                        info.size = len(data)
                        archive.addfile(info, io.BytesIO(data))
                pin.update(bytes=bundle.stat().st_size, sha256=hashlib.sha256(bundle.read_bytes()).hexdigest(),
                           neuronte_commit=pinned)
                path = root/'pin.json'
                path.write_text(json.dumps(pin))
                stage = root/'stage'
                stage.mkdir()
                if error:
                    with self.assertRaisesRegex(ValueError, error):
                        runtime.unpack(bundle, path, stage)
                else:
                    self.assertEqual(runtime.unpack(bundle, path, stage)['neuronte_commit'], commit)

    def test_corrupt_bundle_leaves_previous_install_untouched(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory); app = root/'app'; app.mkdir()
            (app/'existing').write_text('unchanged')
            bad = root/'bad.tar.xz'; bad.write_bytes(b'bad')
            with self.assertRaisesRegex(ValueError, 'size mismatch'):
                runtime.install(bad, PIN, app)
            self.assertEqual((app/'existing').read_text(), 'unchanged')

    def test_pinned_archive_still_refuses_links_and_path_traversal(self):
        for name, kind in [('../outside', tarfile.REGTYPE), ('link', tarfile.SYMTYPE), ('hard', tarfile.LNKTYPE)]:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as directory:
                root = Path(directory); bundle = root/'bad.tar.xz'
                with tarfile.open(bundle, 'w:xz') as archive:
                    info = tarfile.TarInfo(name); info.type=kind; info.mode=0o644; info.linkname='/tmp/outside'
                    archive.addfile(info, io.BytesIO())
                pin = json.loads(PIN.read_text())
                pin.update(bytes=bundle.stat().st_size, sha256=hashlib.sha256(bundle.read_bytes()).hexdigest())
                path = root/'pin.json'; path.write_text(json.dumps(pin))
                stage=root/'stage'; stage.mkdir()
                with self.assertRaisesRegex(ValueError, 'Unsafe'):
                    runtime.unpack(bundle, path, stage)

    def test_default_image_omits_the_carrier_and_the_upgrade_keeps_it(self):
        remaster = (ROOT/'build/remaster-iso.sh').read_text()
        preseed = (ROOT/'preseed/preseed.cfg').read_text()
        provision = (ROOT/'provision/plebian-os-provision.sh').read_text()
        update = (ROOT/'provision/plebian-os-update.sh').read_text()
        self.assertNotIn(
            'install -m 0644 "$HERE/provision/bundles/zell-0.1.1-x86_64.tar.xz"',
            remaster)
        self.assertNotIn(
            '--payload "$EXTRACT/plebian-os/zell-0.1.1-x86_64.tar.xz:zell-0.1.1-x86_64.tar.xz"',
            remaster)
        self.assertIn(
            '--payload-if "$EXTRACT/plebian-os/zell-0.1.1-x86_64.tar.xz:zell-0.1.1-x86_64.tar.xz"',
            remaster)
        self.assertNotIn('cp /cdrom/plebian-os/zell-0.1.1-x86_64.tar.xz', preseed)
        self.assertNotIn('cp /cdrom/plebian-os/zell-runtime.json', preseed)
        self.assertNotIn('cp /cdrom/plebian-os/install-zell-runtime.py', preseed)
        gate = provision.index('PLEBIAN_OS_ZELL_CARRIER')
        self.assertLess(gate, provision.index('cat > /usr/local/bin/zell'))
        self.assertLess(gate, provision.index('RC9 Zell runtime pin is missing'))
        self.assertIn('no default carrier', provision)
        self.assertIn('install_zell_runtime', update)
        self.assertIn('bundles/zell-0.1.1-x86_64.tar.xz', update)
        self.assertEqual(remaster.count('/usr/libexec/kilix-zell'), 1)
        self.assertIn('does not claim /usr/libexec/kilix-zell', remaster)
        self.assertNotIn('/usr/libexec/kilix-zell', preseed)
        self.assertNotIn('/usr/libexec/kilix-zell', update)
        self.assertEqual(provision.count('/usr/libexec/kilix-zell'), 1)
        self.assertIn('never writes /usr/libexec/kilix-zell', provision)
        install_map = (ROOT / 'debian/install-map').read_text()
        self.assertIn('/usr/share/plebian-os/zell-runtime.json', install_map)
        self.assertIn('/usr/sbin/install-zell-runtime.py', install_map)
        self.assertNotIn('/usr/libexec/kilix-zell', install_map)
        self.assertIn('python3-numpy', preseed)
        deps=(ROOT/'provision/install-deps.sh').read_text()
        for package in ('upower','bluez','scrot','brightnessctl','power-profiles-daemon','nftables','wtmpdb','smartmontools'):
            self.assertIn(package,preseed)
            self.assertIn(package,deps)
        plan=subprocess.run(['bash',str(ROOT/'provision/install-deps.sh'),'--dry-run'],
                            check=True,capture_output=True,text=True,timeout=30).stdout
        installs=[line.split() for line in plan.splitlines() if 'apt-get install ' in line]
        self.assertTrue(any('smartmontools' in command for command in installs))


if __name__ == '__main__':
    unittest.main()
