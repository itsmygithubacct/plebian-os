"""The camera switch operates only on temporary files and synthetic device metadata here."""

import importlib.machinery
import importlib.util
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch, call

ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / 'tools/camera/camera-access'
RULES = ROOT / 'tools/camera/72-plebian-camera.rules'


def load_helper():
    loader = importlib.machinery.SourceFileLoader('camera_access', str(HELPER))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


class CameraAccessTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        c = self.c = load_helper()
        for key in ('USB', 'UDEV', 'VIDEO', 'DEV'):
            entry = root / key
            entry.mkdir()
            setattr(c, key, entry)
        c.DISABLED, c.STATE, c.PROBE = root / 'disabled', root / 'runtime', root / 'probe'
        c.STATE.mkdir()
        self.udev = self.mock(c, 'udev')

    def mock(self, obj, name, **kwargs):
        override = patch.object(obj, name, **kwargs)
        self.addCleanup(override.stop)
        return override.start()

    def interface(self, key, kind='0e', allowed=True):
        f = self.c.USB / key
        f.mkdir()
        parent = f.parent / key.split(':')[0]
        parent.mkdir(exist_ok=True)
        (parent / 'busnum').write_text('1')
        (parent / 'devnum').write_text('8')
        (f / 'bInterfaceClass').write_text(kind)
        (f / 'authorized').write_text(str(int(allowed)))
        return f / 'authorized'

    def test_no_user_path_or_unprivileged_mode(self):
        c = self.c
        self.assertTrue(HELPER.read_bytes().startswith(b'#!/usr/bin/python3 -I\n'))
        self.mock(os, 'geteuid', return_value=1000)
        for args in (['enable'], ['disable'], ['usb-add', '1-2:1.0'], ['video-add', 'video0']):
            self.assertEqual(c.main(args), 1)
        self.assertFalse(c.DISABLED.exists())
        self.udev.assert_not_called()

    def test_invalid_operands_rejected_even_for_root(self):
        c = self.c
        self.mock(os, 'geteuid', return_value=0)
        for args in ([], ['disable', 'video0'], ['enable', '--all'], ['usb-add', '../authorized'],
                     ['video-add', 'video1/../video2'], ['video-add', 'video'], ['video-add', 'other0'],
                     ['usb-add', '1-2:1.0/../../../dev'], ['usb-add', '1-2'], ['status']):
            self.assertEqual(c.main(args), 2)
        self.udev.assert_not_called()

    def test_composite_restore_all_video_interfaces_before_probe(self):
        c = self.c
        control = self.interface('1-2.3:1.0')
        stream = self.interface('1-2.3:1.1')
        audio = self.interface('1-2.3:1.2', kind='01')
        hid = self.interface('1-2.3:1.3', kind='03')
        other = self.interface('1-2.3:1.4', allowed=False)
        c.change(True)
        self.assertTrue(c.DISABLED.is_file())
        self.assertEqual([p.read_text() for p in (control, stream, audio, hid, other)], list('00110'))
        self.assertFalse((c.STATE / '1-2.3:1.4').exists())
        c.change(True)
        calls = []
        write = Path.write_text

        def observed(path, data, **kwargs):
            if path == c.PROBE:
                self.assertEqual([p.read_text() for p in (control, stream)], ['1', '1'])
                calls.append(data)
            return write(path, data, **kwargs)
        with patch.object(Path, 'write_text', observed):
            c.change(False)
        self.assertEqual(calls, ['1-2.3:1.0', '1-2.3:1.1'])
        self.assertEqual([p.read_text() for p in (audio, hid, other)], list('110'))
        self.assertFalse(c.DISABLED.exists())
        self.assertFalse((c.STATE / 'incomplete').exists())
        self.assertEqual(self.udev.call_args_list, [
            call('control', '--reload'),
            call('trigger', '--action=add', '--settle', '--subsystem-match=video4linux',
                 '--sysname-match=video[0-9]*'),
        ] * 3)

    def test_hotplug_rechecks_policy_and_video_class(self):
        c = self.c
        f = self.interface('3-1:1.0')
        sound = self.interface('3-1:1.1', kind='01')
        c.block_usb(f.parent.name)
        self.assertEqual(f.read_text(), '1')
        c.DISABLED.touch()
        c.block_usb(sound.parent.name)
        c.block_usb(f.parent.name)
        self.assertEqual(f.read_text(), '0')
        self.assertEqual(sound.read_text(), '1')
        c.block_usb('3-1:1.2')  # Already unplugged.
        with self.assertRaises(ValueError):
            c.block_usb('../authorized')

    def test_replacement_does_not_inherit_authorization(self):
        c = self.c
        f = self.interface('4-3:1.2')
        c.change(True)
        (c.USB / '4-3' / 'devnum').write_text('20')
        c.change(False)
        self.assertEqual(f.read_text(), '0')
        self.assertFalse(c.PROBE.exists())

    def test_v4l_capture_requires_a_closed_device_and_no_seat_acl(self):
        c = self.c
        node = c.VIDEO / 'video4'
        node.mkdir()
        (node / 'dev').write_text('81:4')
        info = c.UDEV / 'c81:4'
        meta = ('E:ID_V4L_CAPABILITIES=:capture:\nE:PLEBIAN_CAMERA_BLOCKED=1\n'
                'E:ID_SEAT=seat-plebian-camera-disabled\n')
        info.write_text(meta)
        st = SimpleNamespace(st_mode=stat.S_IFCHR, st_uid=0, st_gid=0, st_rdev=os.makedev(81, 4))
        with patch.object(Path, 'lstat', return_value=st):
            c.check_block()
            with patch.object(st, 'st_mode', stat.S_IFCHR | 0o060), patch.object(c, 'clear_seat_mask') as fix:
                c.check_block()
                fix.assert_called_once_with(c.DEV / node.name, st)
            for field, value in [('st_mode', stat.S_IFCHR | 0o600), ('st_uid', 10), ('st_gid', 44),
                                 ('st_rdev', os.makedev(81, 5)), ('st_mode', stat.S_IFREG)]:
                with self.subTest(field=field, value=value), patch.object(st, field, value):
                    with self.assertRaises(OSError):
                        c.check_block()
            info.write_text(meta + 'Q:uaccess\n')
            with self.assertRaises(OSError):
                c.check_block()
            info.write_text(meta.replace('seat-plebian-camera-disabled', 'seat0'))
            with self.assertRaises(OSError):
                c.check_block()
            info.write_text('E:ID_V4L_CAPABILITIES=:capture:\n')
            with self.assertRaises(OSError):
                c.check_block()
            for flags in (':metadata:', ':video_m2m:capture:', ':output:'):
                info.write_text('E:ID_V4L_CAPABILITIES=' + flags)
                c.check_block()

    @unittest.skipUnless(hasattr(os, 'O_PATH') and Path('/proc/self/fd').is_dir(), 'Linux descriptors')
    def test_stale_seat_mask_is_reset_on_the_original_node_only(self):
        node = self.c.DEV / 'video4'
        node.touch()
        node.chmod(0o060)
        original = node.lstat()
        self.c.clear_seat_mask(node, original)
        self.assertEqual(stat.S_IMODE(node.lstat().st_mode), 0)
        node.rename(self.c.DEV / 'disconnected')
        node.touch()
        node.chmod(0o660)
        with self.assertRaises(OSError):
            self.c.clear_seat_mask(node, original)
        self.assertEqual(stat.S_IMODE(node.lstat().st_mode), 0o660)

    def test_video_hotplug_rechecks_policy_and_matches_only_its_own_node(self):
        c = self.c
        self.mock(os, 'geteuid', return_value=0)
        self.mock(os, 'umask')
        self.mock(Path, 'lstat', return_value=SimpleNamespace(st_mode=stat.S_IFDIR | 0o755, st_uid=0))
        guard = self.mock(c, 'check_video')
        self.assertEqual(c.main(['video-add', 'video27']), 0)
        guard.assert_not_called()
        c.DISABLED.touch()
        self.assertEqual(c.main(['video-add', 'video27']), 0)
        guard.assert_called_once_with(c.VIDEO / 'video27')
        self.udev.assert_not_called()

    def test_partial_failure_is_visible_and_retryable(self):
        c = self.c
        self.udev.side_effect = [None, subprocess.TimeoutExpired('udevadm', 30)]
        with self.assertRaises(subprocess.TimeoutExpired):
            c.change(True)
        self.assertTrue(c.DISABLED.exists())
        self.assertTrue((c.STATE / 'incomplete').exists())
        self.udev.side_effect = None
        c.change(True)
        self.assertFalse((c.STATE / 'incomplete').exists())
        self.assertTrue(c.DISABLED.exists())

    def test_helper_rejects_an_untrusted_or_linked_runtime_directory(self):
        c = self.c
        self.mock(os, 'geteuid', return_value=0)
        self.mock(os, 'umask')
        c.STATE.chmod(0o777)
        self.assertEqual(c.main(['disable']), 1)
        target = c.STATE
        c.STATE = c.STATE.parent / 'linked'
        c.STATE.symlink_to(target)
        self.assertEqual(c.main(['enable']), 1)
        self.udev.assert_not_called()

    def test_rules_scope_hotplug_and_seat_permissions(self):
        text = RULES.read_text()
        self.assertIn('TEST!="/etc/plebian-os-camera-disabled"', text)
        self.assertIn('ATTR{bInterfaceClass}=="0e", RUN+="/usr/libexec/plebian-os/camera-access usb-add %k"', text)
        self.assertIn('ENV{ID_V4L_CAPABILITIES}=="*:capture:*"', text)
        self.assertIn('ENV{ID_V4L_CAPABILITIES}=="*:video_m2m:*"', text)
        self.assertIn('TAG-="uaccess", OWNER:="root", GROUP:="root", MODE:="0000"', text)
        self.assertIn('ENV{ID_SEAT}="seat-plebian-camera-disabled"', text)
        self.assertIn('RUN+="/usr/libexec/plebian-os/camera-access video-add %k"', text)
        self.assertNotIn('authorized_default', text)
        self.assertNotIn('SUBSYSTEM=="sound"', text)
