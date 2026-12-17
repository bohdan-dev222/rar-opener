#!/usr/bin/env python3
"""Runs the built app in its command line mode against generated archives."""
import os, shutil, subprocess, sys, tempfile, unicodedata, unittest, zlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from rar5 import build

APP = os.path.abspath(sys.argv.pop(1))


class Tests(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir, True)

    def path(self, *p):
        return os.path.join(self.dir, *p)

    def write(self, name, data):
        with open(self.path(name), "wb") as f:
            f.write(data)
        return self.path(name)

    def read(self, *p):
        with open(self.path(*p), "rb") as f:
            return f.read()

    def extract(self, archive, password=None):
        args = [APP, "extract"] + (["--password-stdin"] if password is not None else []) + [archive]
        r = subprocess.run(args, input=(password or "") + "\n", capture_output=True, text=True)
        self.assertEqual([f for f in os.listdir(self.dir) if f.startswith(".RarOpener")], [], "leftovers")
        return r

    def ok(self, archive, folder, password=None):
        r = self.extract(archive, password)
        shown = unicodedata.normalize("NFC", r.stdout.strip())  # macOS prints paths decomposed
        self.assertEqual((r.returncode, shown), (0, self.path(folder)), r.stderr)

    def fails(self, archive, code, password=None):
        before = sorted(os.listdir(self.dir))
        r = self.extract(archive, password)
        self.assertEqual(r.returncode, code, r.stderr)
        self.assertEqual(sorted(os.listdir(self.dir)), before)
        return r.stderr

    def test_files_go_to_a_folder_named_after_the_archive(self):
        a = self.write("photos.rar", build([("a.txt", b"one"), ("sub", None), ("sub/b.txt", b"two")]))
        self.ok(a, "photos")
        self.assertEqual(self.read("photos", "a.txt"), b"one")
        self.assertEqual(self.read("photos", "sub", "b.txt"), b"two")

    def test_single_folder_is_not_nested(self):
        a = self.write("x.rar", build([("Project", None), ("Project/a.txt", b"1")]))
        self.ok(a, "Project")
        self.assertEqual(self.read("Project", "a.txt"), b"1")

    def test_existing_folder_is_kept(self):
        a = self.write("x.rar", build([("a.txt", b"new")]))
        os.mkdir(self.path("x"))
        self.write("x/a.txt", b"old")
        self.ok(a, "x 2")
        self.ok(a, "x 3")
        self.assertEqual(self.read("x", "a.txt"), b"old")

    def test_unicode_names(self):
        a = self.write("Архів Їжак 🦔.rar", build([("Документи/звіт.txt", b"ok"), ("ё.txt", b"2")]))
        self.ok(a, "Архів Їжак 🦔")
        self.assertEqual(self.read("Архів Їжак 🦔", "Документи", "звіт.txt"), b"ok")

    def test_password(self):
        for hide in (False, True):
            with self.subTest(hide_names=hide):
                a = self.write(f"s{hide}.rar", build([("a.txt", b"secret")], "пароль 1", hide))
                self.fails(a, 2)
                self.fails(a, 3, "wrong")
                self.fails(a, 2, "")  # an empty password counts as none
                self.ok(a, f"s{hide}", "пароль 1")
                self.assertEqual(self.read(f"s{hide}", "a.txt"), b"secret")

    def volumes(self):
        data = os.urandom(3000)
        parts = [data[:1000], data[1000:2000], data[2000:]]
        flags = [0x10, 0x18, 0x08]
        return data, [build([("big.bin", p, {"flags": flags[i], "size": 3000,
                                            "crc": zlib.crc32(p if i < 2 else data)})], volume=i, last=i == 2)
                      for i, p in enumerate(parts)]

    def test_volumes_from_any_part(self):
        data, parts = self.volumes()
        for i, p in enumerate(parts):
            self.write(f"v.part{i + 1}.rar", p)
        self.ok(self.path("v.part1.rar"), "v")
        self.ok(self.path("v.part3.rar"), "v 2")
        self.assertEqual(self.read("v 2", "big.bin"), data)

    def test_missing_volume_is_named(self):
        _, parts = self.volumes()
        self.write("v.part1.rar", parts[0])
        self.write("v.part2.rar", parts[1])
        self.assertIn("v.part3.rar", self.fails(self.path("v.part1.rar"), 1))

    def test_damaged(self):
        data = build([("good.txt", b"fine"), ("bad.txt", b"A" * 100)])
        a = self.write("d.rar", data.replace(b"A" * 100, b"A" * 99 + b"B"))
        self.assertIn("bad.txt", self.fails(a, 1))
        self.fails(self.write("n.rar", b"not an archive"), 1)
        self.fails(self.write("e.rar", b""), 1)

    def test_nothing_escapes_the_folder(self):
        os.mkdir(self.path("in"))
        a = self.write("in/evil.rar", build([
            ("../../up.txt", b"x"), ("/tmp/raropener-abs.txt", b"x"),
            ("link", b"", {"link": "../..", "mode": 0o120777}), ("link/through.txt", b"x")]))
        self.extract(a)
        self.assertEqual(os.listdir(self.dir), ["in"])
        self.assertFalse(os.path.exists("/tmp/raropener-abs.txt"))
        self.assertTrue(set(os.listdir(self.path("in"))) <= {"evil.rar", "evil"})

    def test_quarantine_is_inherited(self):
        mark = "0083;00000000;Safari;"
        a = self.write("q.rar", build([("ro.sh", b"x", {"mode": 0o100555}), ("d", None), ("d/b", b"y")]))
        subprocess.run(["/usr/bin/xattr", "-w", "com.apple.quarantine", mark, a], check=True)
        self.ok(a, "q")
        for p in ("q", "q/ro.sh", "q/d", "q/d/b"):
            got = subprocess.run(["/usr/bin/xattr", "-p", "com.apple.quarantine", self.path(p)],
                                 capture_output=True, text=True).stdout
            self.assertTrue(got.startswith("0083;"), (p, got))
        self.assertEqual(os.stat(self.path("q/ro.sh")).st_mode & 0o777, 0o555)

    def test_read_only_destination(self):
        a = self.write("r.rar", build([("a", b"1")]))
        os.chmod(self.dir, 0o555)
        self.addCleanup(os.chmod, self.dir, 0o755)
        self.fails(a, 1)


unittest.main(verbosity=2)
