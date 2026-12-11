import json, os, tempfile, unittest, zipfile
from product_patch import make_patch, MANIFEST


def build(path, files, links=()):
    with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as z:
        for name, data in files.items():
            z.writestr(name, data)
        for name, target in links:
            i = zipfile.ZipInfo(name)
            i.create_system = 3
            i.external_attr = (0o120755 << 16)
            z.writestr(i, target)


class PatchTest(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.p = lambda n: os.path.join(self.d, n)

    def test_only_changed_files_and_full_manifest(self):
        big = os.urandom(400_000)
        build(self.p('old.zip'), {'A.app/Contents/Resources/app.asar': b'v1' * 1000, 'A.app/Contents/Info.plist': b'1.0', 'A.app/Contents/Frameworks/big': big, 'A.app/old.txt': b'x'},
              links=[('A.app/Contents/Frameworks/Current', 'A')])
        build(self.p('new.zip'), {'A.app/Contents/Resources/app.asar': b'v2' * 1000, 'A.app/Contents/Info.plist': b'1.1', 'A.app/Contents/Frameworks/big': big, 'A.app/new.txt': b'y'},
              links=[('A.app/Contents/Frameworks/Current', 'A')])
        st = make_patch(self.p('old.zip'), self.p('new.zip'), self.p('patch.zip'), old_version='1.0.0', new_version='1.1.0')
        self.assertEqual(st['changed'], 3)
        with zipfile.ZipFile(self.p('patch.zip')) as z:
            names = sorted(z.namelist())
            m = json.loads(z.read(MANIFEST))
        self.assertEqual(names, sorted([MANIFEST, 'A.app/Contents/Resources/app.asar', 'A.app/Contents/Info.plist', 'A.app/new.txt']))
        self.assertEqual(m['delete'], ['A.app/old.txt'])
        self.assertEqual((m['from'], m['to']), ('1.0.0', '1.1.0'))
        self.assertIn('A.app/Contents/Frameworks/big', m['files'])
        self.assertTrue(m['files']['A.app/Contents/Frameworks/Current'][2])

    def test_windows_exe_with_only_version_change_is_kept(self):
        dll = os.urandom(300_000)
        build(self.p('o.zip'), {'app.exe': b'exe-1' * 50000, 'ffmpeg.dll': dll, 'resources/app.asar': b'a1'})
        build(self.p('n.zip'), {'app.exe': b'exe-2' * 50000, 'ffmpeg.dll': dll, 'resources/app.asar': b'a2'})
        st = make_patch(self.p('o.zip'), self.p('n.zip'), self.p('p.zip'), old_version='1.0.0', new_version='1.0.1', win_exe='app.exe')
        self.assertEqual(st['kept'], ['app.exe'])
        with zipfile.ZipFile(self.p('p.zip')) as z:
            m = json.loads(z.read(MANIFEST))
            self.assertEqual(sorted(z.namelist()), [MANIFEST, 'resources/app.asar'])
        with zipfile.ZipFile(self.p('o.zip')) as z:
            self.assertEqual(m['files']['app.exe'][1], z.getinfo('app.exe').CRC)

    def test_runtime_change_keeps_exe_in_patch_or_gives_up(self):
        build(self.p('o.zip'), {'app.exe': os.urandom(200_000), 'ffmpeg.dll': os.urandom(200_000), 'resources/app.asar': b'a1'})
        build(self.p('n.zip'), {'app.exe': os.urandom(200_000), 'ffmpeg.dll': os.urandom(200_000), 'resources/app.asar': b'a2'})
        self.assertIsNone(make_patch(self.p('o.zip'), self.p('n.zip'), self.p('p.zip'), old_version='1.0.0', new_version='1.0.1', win_exe='app.exe'))
        self.assertFalse(os.path.exists(self.p('p.zip')))

    def test_identical_packages_give_no_patch(self):
        build(self.p('o.zip'), {'a': b'1'})
        build(self.p('n.zip'), {'a': b'1'})
        self.assertIsNone(make_patch(self.p('o.zip'), self.p('n.zip'), self.p('p.zip'), old_version='1.0.0', new_version='1.0.1'))


if __name__ == '__main__':
    unittest.main()
