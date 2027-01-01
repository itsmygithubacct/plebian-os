import hashlib
import importlib.util
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('default_models_installer', ROOT / 'provision/install-default-models.py')
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class DefaultModelSelectionTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.provision = self.root / 'provision'
        self.provision.mkdir()
        self.script = self.provision / 'install-default-models.py'
        self.old = self.provision / 'default-models.json'
        self.next = self.provision / 'default-models-0.2.5.json'
        for target in (self.old, self.next, self.script):
            shutil.copyfile(ROOT / 'provision' / target.name, target)

    def test_only_the_panes_weights_join_the_default_bundle(self):
        old = json.loads(self.old.read_bytes())
        new = json.loads(self.next.read_bytes())
        self.assertEqual(new['schema'], old['schema'])
        self.assertEqual(new['previous_archive'], {k: old[k] for k in ('bytes', 'sha256')})
        self.assertEqual(new['assets'], {
            **old['assets'],
            'needle2-kilix-panes': '3532744ebf45744ad23f5a0d940ba8ad0b4a8821cec629e23aa1a2018a5a864a',
        })
        self.assertEqual(new['bytes'], 268745704)
        self.assertEqual(new['sha256'], 'e2acf055dd51523905213c7f95e9ca431bbf960af7229b0e2e6494a006c86a3d')
        name = 'default-models-025-needle-v1'
        self.assertEqual(new['url'], 'https://github.com/itsmygithubacct/plebian-os/'
                         f'releases/download/{name}/{name}.tar.xz')

    def test_source_and_package_use_the_same_release_inventory(self):
        debian = self.root / 'debian'
        debian.mkdir()
        shutil.copyfile(ROOT / 'debian/rules', debian / 'rules')
        rows = (ROOT / 'debian/install-map').read_text().splitlines(keepends=True)
        (debian / 'install-map').write_text(''.join(
            row for row in rows if row.endswith(('/install-default-models.py\n', '/default-models.json\n'))))
        staged = debian / 'plebian-os-tools/usr/libexec/plebian-os/image-models'
        for version, expected in [('0.2.4', self.old), ('0.2.5', self.next)]:
            with self.subTest(version=version):
                (self.root / 'VERSION').write_text(version + '\n')
                path = subprocess.check_output([sys.executable, self.script, '--print-pin'], text=True)
                self.assertEqual(Path(path.strip()), expected)
                subprocess.run(['make', '-s', '-f', 'debian/rules', 'override_dh_auto_install'],
                               cwd=self.root, check=True)
                installed = staged / 'default-models.json'
                self.assertEqual(installed.read_bytes(), expected.read_bytes())
                path = subprocess.check_output(
                    [sys.executable, staged / self.script.name, '--print-pin'], text=True)
                self.assertEqual(Path(path.strip()), installed)
                self.assertEqual(sorted(staged.glob('*.json')), [installed])

    def test_missing_panes_inventory_never_falls_back_to_the_old_archive(self):
        (self.root / 'VERSION').write_text('0.2.5\n')
        self.next.unlink()
        with patch.object(installer, '__file__', str(self.script)):
            with self.assertRaisesRegex(FileNotFoundError, self.next.name):
                installer.main(['--print-pin'])

    def test_printing_a_path_cannot_skip_archive_verification(self):
        with self.assertRaises(SystemExit) as error:
            installer.main(['--print-pin', '--verify-only'])
        self.assertEqual(error.exception.code, 2)


class DefaultModelDeliveryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        inventory = {'schema': 'plebian-os.default-models/v1', 'assets': {'fixture': 'a' * 64}}
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode='w:xz') as archive:
            data = json.dumps(inventory).encode()
            member = tarfile.TarInfo('manifest.json')
            member.size = len(data)
            archive.addfile(member, io.BytesIO(data))
        self.payload = stream.getvalue()
        self.pin = {'bytes': len(self.payload), 'sha256': hashlib.sha256(self.payload).hexdigest(),
                    'url': 'https://example.invalid/bundle.tar.xz', 'assets': inventory['assets']}
        (self.root / 'default-models.json').write_text(json.dumps(self.pin))
        self.archive = self.root / 'bundle.tar.xz'
        self.file_patch = patch.object(installer, '__file__', str(self.root / 'install-default-models.py'))
        self.file_patch.start()
        self.addCleanup(self.file_patch.stop)
        query = patch.object(installer.subprocess, 'check_output', return_value=json.dumps(inventory))
        self.inventory = query.start()
        self.addCleanup(query.stop)

    def test_an_older_kilix_cannot_report_an_incomplete_install_as_current(self):
        self.inventory.return_value = json.dumps({'schema': 'plebian-os.default-models/v1', 'assets': {}})
        with patch.object(installer.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)) as run:
            with self.assertRaisesRegex(ValueError, 'Kilix.*inventory'):
                installer.main(['--kilix', str(self.root)])
            run.assert_not_called()

    def test_the_previous_media_archive_is_replaced_only_for_an_implicit_online_install(self):
        old = b'previous media'
        previous = {'bytes': len(old), 'sha256': hashlib.sha256(old).hexdigest()}
        pin = dict(self.pin, previous_archive=previous)
        (self.root / 'default-models.json').write_text(json.dumps(pin))
        retained = self.root / 'default-models.tar.xz'
        retained.write_bytes(old)
        with patch.object(installer, 'PLEBIAN_OS_PAYLOADDIR', str(self.root)), \
                patch.object(installer.urllib.request, 'urlopen', return_value=io.BytesIO(self.payload)) as fetch, \
                patch.object(installer.subprocess, 'run', return_value=subprocess.CompletedProcess([], 1)) as run:
            command = ['--kilix', str(self.root)]
            for options in (['--offline'], ['--archive', str(retained)], ['--verify-only']):
                with self.subTest(options=options), self.assertRaisesRegex(ValueError, 'checksum'):
                    installer.main(command + options)
            retained.write_bytes(b'?' * len(old))
            with self.assertRaisesRegex(ValueError, 'checksum'):
                installer.main(command)
            fetch.assert_not_called()
            retained.write_bytes(old)
            installer.main(command)
            fetch.assert_called_once_with(pin['url'], timeout=120)
            installed = run.call_args.args[0]
            self.assertIn('install', installed)
            self.assertNotIn(str(retained), installed)
            self.assertEqual(installed[-1], pin['sha256'])
            self.assertEqual(retained.read_bytes(), old)

    def test_bad_archive_is_refused_before_install(self):
        self.archive.write_bytes(b'bad')
        with self.assertRaises(ValueError):
            installer.verify(self.archive, self.pin)

    def test_valid_archive_with_wrong_inventory_is_refused(self):
        self.archive.write_bytes(self.payload)
        with self.assertRaisesRegex(ValueError, 'inventory'):
            installer.verify(self.archive, {**self.pin, 'assets': {'different': 'b' * 64}})

    def test_offline_media_is_verified_and_never_downloads(self):
        self.archive.write_bytes(self.payload)
        with patch.object(installer.urllib.request, 'urlopen') as fetch, \
                patch.object(installer.subprocess, 'run', return_value=subprocess.CompletedProcess([], 1)) as run:
            installer.main(['--kilix', str(self.root), '--archive', str(self.archive), '--offline'])
            self.assertIn('install', run.call_args.args[0])
            self.assertIn(self.pin['sha256'], run.call_args.args[0])
            fetch.assert_not_called()

    def test_missing_offline_media_never_fetches(self):
        with patch.object(installer.urllib.request, 'urlopen') as fetch, \
                patch.object(installer.subprocess, 'run', return_value=subprocess.CompletedProcess([], 1)) as run:
            with self.assertRaisesRegex(ValueError, 'media'):
                installer.main(['--kilix', str(self.root), '--archive', str(self.archive), '--offline'])
            self.assertEqual(run.call_count, 1)
            fetch.assert_not_called()

    def test_upgrade_download_is_bounded_and_checked(self):
        for payload in (b'wrong', self.payload + b'extra', b'x' * len(self.payload)):
            with self.subTest(payload=payload), \
                    patch.object(installer.urllib.request, 'urlopen', return_value=io.BytesIO(payload)), \
                    patch.object(installer.subprocess, 'run', return_value=subprocess.CompletedProcess([], 1)) as run:
                with self.assertRaises(ValueError):
                    installer.main(['--kilix', str(self.root), '--archive', str(self.archive)])
                self.assertEqual(run.call_count, 1)

    def test_current_assets_need_no_bundle_download(self):
        with patch.object(installer.urllib.request, 'urlopen') as fetch, \
                patch.object(installer.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)) as run:
            installer.main(['--kilix', str(self.root), '--archive', str(self.archive)])
            fetch.assert_not_called()
            self.assertEqual(run.call_count, 1)


if __name__ == '__main__':
    unittest.main()
