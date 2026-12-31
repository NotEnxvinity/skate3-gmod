"""Uninstall removes exactly what setup put in the garrysmod folder and nothing
else, and the Windows window removes the same list."""
from pathlib import Path
import os, re, tempfile, unittest
from unittest import mock

import skate3_setup

HERE = Path(__file__).resolve().parent


def fake_gmod(root):
    gmod = Path(root) / 'GarrysMod/garrysmod'
    gmod.mkdir(parents=True)
    (gmod / 'gameinfo.txt').write_text('"GameInfo" {}')
    return gmod


def put(path, text='x'):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


class UninstallTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.gmod = fake_gmod(self.tmp.name)
        g = self.gmod
        # What setup installs.
        put(g / 'addons/skate3/lua/skate3/cl_skate3.lua')
        put(g / 'data/skate3/audio-cache/a.wav')
        put(g / 'sound/skate3/pop.wav')
        put(g / 'materials/skate3/park/tex.png')
        put(g / 'resource/fonts/s3gm_futura_b.ttf')
        put(g / 'resource/fonts/s3gm_futura.ttf')
        for m in skate3_setup.MODULES:
            put(g / 'lua/bin' / m)
        # The player's own things, which must stay.
        self.keep = [g / 'addons/other/addon.json', g / 'addons/skate3_maps.gma', g / 'data/other.txt',
                     g / 'sound/other/a.wav', g / 'resource/fonts/other.ttf', g / 'lua/bin/gmcl_other_win64.dll',
                     g / 'gameinfo.txt']
        for path in self.keep:
            if not path.exists():
                put(path)

    def test_lists_what_is_there(self):
        found = [str(p.relative_to(self.gmod)).replace('\\', '/') for p in skate3_setup.installed_files(self.gmod)]
        self.assertEqual(found, list(skate3_setup.INSTALLED))
        (self.gmod / 'resource/fonts/s3gm_futura.ttf').unlink()
        self.assertNotIn(self.gmod / 'resource/fonts/s3gm_futura.ttf', skate3_setup.installed_files(self.gmod))

    def test_removes_only_s3gm(self):
        lines = []
        self.assertEqual(skate3_setup.uninstall(self.gmod, lines.append), [])
        self.assertEqual(skate3_setup.installed_files(self.gmod), [])
        for path in self.keep:
            self.assertTrue(path.is_file(), path)
        self.assertFalse((self.gmod / 'materials/skate3').exists())
        self.assertTrue((self.gmod / 'addons').is_dir())
        self.assertTrue((self.gmod / 'lua/bin').is_dir())
        self.assertEqual(len(lines), len(skate3_setup.INSTALLED))

    def test_keeps_materials_folder_with_other_things(self):
        put(self.gmod / 'materials/skate3/mine.vmt')
        skate3_setup.uninstall(self.gmod, lambda _: None)
        self.assertTrue((self.gmod / 'materials/skate3/mine.vmt').is_file())
        self.assertFalse((self.gmod / 'materials/skate3/park').exists())

    def test_picked_gmod_folder_is_found_like_install(self):
        skate3_setup.uninstall(self.gmod.parent, lambda _: None)
        self.assertEqual(skate3_setup.installed_files(self.gmod), [])

    def test_refuses_a_folder_without_gmod(self):
        other = Path(self.tmp.name) / 'notgmod'
        put(other / 'addons/skate3/x.lua')
        with self.assertRaises(RuntimeError):
            skate3_setup.uninstall(other, lambda _: None)
        self.assertTrue((other / 'addons/skate3/x.lua').is_file())

    @unittest.skipIf(os.name == 'nt', 'symlinks need rights on Windows')
    def test_a_linked_addon_folder_is_unlinked_not_emptied(self):
        source = Path(self.tmp.name) / 'checkout/addon'
        put(source / 'lua/autorun/s.lua')
        import shutil
        shutil.rmtree(self.gmod / 'addons/skate3')
        (self.gmod / 'addons/skate3').symlink_to(source, target_is_directory=True)
        skate3_setup.uninstall(self.gmod, lambda _: None)
        self.assertFalse((self.gmod / 'addons/skate3').exists() or (self.gmod / 'addons/skate3').is_symlink())
        self.assertTrue((source / 'lua/autorun/s.lua').is_file())

    @unittest.skipIf(os.name == 'nt', 'POSIX permissions')
    def test_read_only_files_go_too(self):
        locked = self.gmod / 'data/skate3/audio-cache/a.wav'
        locked.chmod(0o444)
        locked.parent.chmod(0o555)
        self.assertEqual(skate3_setup.uninstall(self.gmod, lambda _: None), [])
        self.assertFalse((self.gmod / 'data/skate3').exists())

    def test_what_could_not_go_is_reported(self):
        real = skate3_setup.remove_path

        def locked(path):
            if path.name == 'gmcl_skate3_win64.dll':
                raise PermissionError(13, 'in use', str(path))
            real(path)
        with mock.patch.object(skate3_setup, 'remove_path', locked):
            problems = skate3_setup.uninstall(self.gmod, lambda _: None)
        self.assertIn('Close Garry', problems[0])
        self.assertIn('gmcl_skate3_win64.dll', problems[1])
        self.assertIn('S3GM is partly uninstalled', skate3_setup.uninstall_note(self.gmod, problems))

    def test_note_reminds_about_the_workshop(self):
        note = skate3_setup.uninstall_note(self.gmod)
        self.assertIn('S3GM is uninstalled', note)
        self.assertIn(skate3_setup.WORKSHOP_ID, note)
        self.assertNotIn('still subscribed', note)
        # steamapps/common/GarrysMod/garrysmod -> steamapps/workshop/content/4000/<id>
        steamapps = Path(self.tmp.name) / 'steamapps'
        gmod = steamapps / 'common' / 'GarrysMod' / 'garrysmod'
        (steamapps / 'workshop/content/4000' / skate3_setup.WORKSHOP_ID).mkdir(parents=True)
        self.assertIn('still subscribed', skate3_setup.uninstall_note(gmod))


class CacheTest(unittest.TestCase):
    def test_removes_only_the_skate3_gmod_folder(self):
        with tempfile.TemporaryDirectory() as tmp:
            put(Path(tmp) / 'skate3-gmod/venv/bin/python')
            put(Path(tmp) / 'other/keep.txt')
            env = {'XDG_CACHE_HOME': tmp, 'LOCALAPPDATA': tmp}
            with mock.patch.dict(os.environ, env):
                self.assertEqual(skate3_setup.helper_cache(), Path(tmp) / 'skate3-gmod')
                self.assertTrue(skate3_setup.remove_cache(lambda _: None))
            self.assertFalse((Path(tmp) / 'skate3-gmod').exists())
            self.assertTrue((Path(tmp) / 'other/keep.txt').is_file())


class WindowsListTest(unittest.TestCase):
    def test_windows_window_removes_the_same_list(self):
        script = (HERE / 'windows-setup.ps1').read_text(encoding='utf-8')
        block = re.search(r'\$Installed = @\((.*?)\)', script, re.S).group(1)
        listed = [p.replace('\\', '/') for p in re.findall(r"'([^']+)'", block)]
        self.assertEqual(listed, list(skate3_setup.INSTALLED))
        self.assertIn(skate3_setup.WORKSHOP_URL, script)


if __name__ == '__main__':
    unittest.main()
