"""Integration tests for the native binary. All deletions use temporary trees."""
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import resource
import select
import signal
import stat
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import unittest

BIN = Path(os.getenv("NPMASSACRE", Path(__file__).resolve().parents[1] / "npmassacre")).resolve()


class Picker:
    def __init__(self, test, *args, **options):
        self.master, self.slave = pty.openpty()
        test.addCleanup(os.close, self.master)
        test.addCleanup(os.close, self.slave)
        self.resize(80, 24)
        self.mode = termios.tcgetattr(self.slave)
        env = {**os.environ, "TERM": "xterm-256color", "NO_COLOR": "1", **options.pop("env", {})}
        self.proc = subprocess.Popen(
            [BIN, *args], stdin=self.slave, stdout=self.slave, stderr=self.slave,
            env=env, **options,
        )
        test.addCleanup(self.close)
        self.buffer = b""

    def resize(self, cols, rows):
        window = struct.pack("HHHH", rows, cols, 0, 0)
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, window)

    def close(self):
        if self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait(timeout=3)

    def expect(self, text):
        token = text.encode()
        limit = time.monotonic() + 5
        while token not in self.buffer:
            left = limit - time.monotonic()
            if left <= 0 or not select.select([self.master], [], [], left)[0]:
                raise AssertionError(f"Expected {text!r} in {self.buffer[-800:]!r}")
            self.buffer += os.read(self.master, 65536)
        before, _, self.buffer = self.buffer.partition(token)
        return before

    def press(self, key, text):
        os.write(self.master, key)
        return self.expect(text)

    def finish(self, test, code=0):
        test.assertEqual(self.proc.wait(timeout=5), code)
        # The Darwin tty driver can set PENDIN until the next canonical read.
        after = termios.tcgetattr(self.slave)
        for mode in (self.mode, after):
            mode[3] &= ~getattr(termios, "PENDIN", 0)
        test.assertEqual(after, self.mode)


class CLI(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()

    def make(self, project, manifest=True):
        d = self.root / project / "node_modules"
        d.mkdir(parents=True)
        if manifest:
            (d.parent / "package.json").touch()
        return d

    def run_cli(self, *args, code=0, **options):
        p = subprocess.run([BIN, *args], input=b"a\ry\n", capture_output=True,
                           cwd=self.root, timeout=10, **options)
        self.assertEqual(p.returncode, code, (p.stderr, p.stdout))
        self.errors = p.stderr
        return p.stdout

    def found(self, *args, **options):
        """Projects in the JSON report, relative to the fixture."""
        report = json.loads(self.run_cli("--json", *args, **options))
        return {str(Path(row["path"]).parent.relative_to(self.root)): row["size"]
                for row in report["results"]}

    def pick(self, *args, root=None, **options):
        """Opens the picker and waits until it shows the complete list and takes keys."""
        started = time.monotonic()
        picker = Picker(self, *args, root or self.root, **options)
        picker.screen = picker.expect("enter review")
        # The picker ignores keys for 250 ms after a scan of more than 150 ms.
        if time.monotonic() - started > 0.15:
            time.sleep(0.25)
        return picker

    def remove_all(self, answer, code=0, *args, **options):
        """Marks everything, confirms, and returns the output up to the answer."""
        picker = self.pick(*args, **options)
        picker.press(b"a", "a all")
        picker.press(b"\r", "[y/N]")
        output = picker.press(b"y\n", answer)
        picker.finish(self, code)
        return output

    def test_empty_tree_and_usage(self):
        empty = json.loads(self.run_cli("--json"))
        self.assertEqual(empty["results"], [])
        self.assertEqual(empty["total"], 0)
        self.assertGreater(empty["scan_ns"], 0)
        self.assertIn(b"node_modules", self.run_cli("--help"))
        self.assertIn(b"0.1.0", self.run_cli("--version"))
        self.run_cli("--unknown", code=2)
        self.run_cli("-d", ".", ".", code=2)
        self.run_cli("-d", "missing", code=1)
        (self.root / "node_modules").touch()
        self.run_cli("node_modules", code=1)
        self.assertEqual(json.loads(self.run_cli("--json"))["results"], [])

    def test_pipes_json_and_unusual_names(self):
        a = self.make('my "dir"\n\x1b[H 日本')
        b = self.make("other")
        data = a / "dep" / "node_modules" / "index.js"
        data.parent.mkdir(parents=True)
        data.write_bytes(b"export default 12")
        (a / "link").symlink_to(self.root)
        (self.root / "linked").symlink_to(a.parent)
        (self.root / "node_modules").symlink_to(a)
        size = 8192 + data.stat().st_blocks * 512
        expected = [{"path": str(a), "size": size}, {"path": str(b), "size": 0}]
        out = json.loads(self.run_cli("--json"))
        self.assertEqual(out["results"], expected)
        self.assertEqual(out["total"], size)
        for opts in [[], ["--list"], ["--dry-run"]]:
            result = self.run_cli(*opts)
            self.assertNotIn(b"\x1b", result)
            self.assertIn(b"\\n\\x1b", result)
            self.assertTrue(a.exists() and b.exists())
        # A link given as the root is opened. Links below it are never followed.
        self.assertEqual(json.loads(self.run_cli("--json", "linked/"))["results"], expected[:1])

    def test_no_size_prunes_and_keeps_null_distinct_from_zero(self):
        self.make("b")
        self.make("a")
        self.make("b/node_modules/nested")
        self.make(".git")
        result = json.loads(self.run_cli("--json", "--no-size", "-d", "."))
        self.assertIsNone(result["total"])
        self.assertEqual(result["results"], [
            {"path": str(self.root / p / "node_modules"), "size": None} for p in ["a", "b"]
        ])

    def test_cancel_and_interrupt_restore_tty(self):
        folder = self.make("fixture")
        for key in [b"q", b"\x03", b"\x04", b"\x1b", None]:
            picker = self.pick()
            if key:
                picker.press(key, "\x1b[?1049l")
                picker.finish(self)
            else:
                picker.proc.send_signal(signal.SIGTERM)
                picker.expect("\x1b[?1049l")
                self.assertNotEqual(picker.proc.wait(timeout=5), 0)
                picker.finish(self, picker.proc.returncode)
            self.assertTrue(folder.exists())

    def test_list_and_json_are_read_only_even_on_a_terminal(self):
        folder = self.make("project")
        for flag in ("--json", "--list", "--dry-run"):
            picker = Picker(self, flag, self.root)
            before = picker.expect("node_modules")
            self.assertNotIn(b"\x1b[?1049h", before)
            picker.finish(self)
            self.assertTrue(folder.exists())

    def test_bracketed_paste_cannot_mark_or_confirm(self):
        dirs = [self.make(name) for name in ["a", "b"]]
        picker = self.pick()
        pasted = b"\x1b[200~a \ry\n" + b"q" * 500 + b"\x1b[201~"
        picker.press(pasted + b"j", "2/2    0 selected")
        picker.press(b"q", "\x1b[?1049l")
        picker.finish(self)
        self.assertTrue(all(d.exists() for d in dirs))

    def test_default_no(self):
        folder = self.make("fixture")
        picker = self.pick()
        picker.press(b" ", "1 selected")
        picker.press(b"\r", "[y/N]")
        picker.press(b"\n", "Cancelled")
        picker.finish(self)
        self.assertTrue(folder.exists())

    def test_remove_only_marked_folder_including_wide_and_nested_dirs(self):
        keep = self.make("a")
        (keep / "keep").touch()
        victim = self.make("b/deeper/project")
        self.make("b/deeper/project/node_modules/dep")
        (victim / "external").symlink_to(keep)
        for i in range(1150):
            (victim / f"module-{i:04d}").touch()
        picker = self.pick("--no-size")
        picker.press(b"\x1b[B", "2/2")
        picker.press(b" ", "1 selected")
        review = picker.press(b"\r", "[y/N]")
        self.assertIn(os.fsencode(victim), review)
        self.assertNotIn(os.fsencode(keep), review)
        picker.press(b"y\n", "Removed 1 of 1")
        picker.finish(self)
        self.assertFalse(victim.exists())
        self.assertTrue(victim.parent.exists())
        self.assertTrue((keep / "keep").exists())

    def test_multiple_and_unmark(self):
        dirs = [self.make(name) for name in ["", "b", "c"]]
        picker = self.pick()
        picker.press(b"a", "3 selected")
        picker.press(b" ", "2 selected")
        picker.press(b"\r", "[y/N]")
        picker.press(b"y\n", "Removed 2 of 2")
        picker.finish(self)
        self.assertEqual([d.exists() for d in dirs], [True, False, False])

    def test_replaced_target_and_parent_are_refused(self):
        for change in ["child", "parent", "modified"]:
            with self.subTest(change=change):
                base = self.root / change
                old = self.make(change + "/project")
                picker = self.pick(root=base)
                picker.press(b" ", "1 selected")
                picker.press(b"\r", "[y/N]")
                if change == "child":
                    old.rename(base / "saved")
                    old.mkdir()
                elif change == "parent":
                    old.parent.rename(base / "saved")
                    old.parent.symlink_to(base / "saved")
                guard = old / "guard"
                guard.touch()
                picker.press(b"y\n", "not removed")
                picker.finish(self, 1)
                self.assertTrue(guard.exists())

    def test_resize_fast_input_and_typeahead(self):
        first, second = self.make("first"), self.make("second")
        picker = self.pick()
        picker.resize(29, 8)
        picker.expect("Resize")
        picker.resize(50, 14)
        picker.expect("enter review")
        # Arrow, Space, Enter and an accidental answer in one terminal read.
        # The answer must not carry over into the confirmation prompt.
        review = picker.press(b"\x1b[B \ry\n", "[y/N]")
        self.assertIn(os.fsencode(second), review)
        picker.press(b"n\n", "Cancelled")
        picker.finish(self)
        self.assertTrue(first.exists() and second.exists())

    def test_deep_tree_and_file_descriptors(self):
        d = self.root
        fds = []
        try:
            fds.append(os.open(d, os.O_RDONLY))
            for i in range(65):
                name = f"project-segment-{i:03}"
                d /= name
                os.mkdir(name, dir_fd=fds[-1])
                fds.append(os.open(name, os.O_RDONLY, dir_fd=fds[-1]))
            os.mkdir("node_modules", dir_fd=fds[-1])
            result = json.loads(self.run_cli("--json"))
            self.assertEqual(result["results"], [{"path": str(d / "node_modules"), "size": 0}])
            picker = self.pick()
            picker.press(b" ", "1 selected")
            picker.press(b"\r", "[y/N]")
            picker.press(b"y\n", "Removed 1 of 1")
            picker.finish(self)
            self.assertNotIn("node_modules", os.listdir(fds[-1]))
        finally:
            for fd in fds:
                os.close(fd)

    @unittest.skipIf(os.geteuid() == 0, "root can bypass permission checks")
    def test_unreadable_size_and_working_fast_path(self):
        locked = self.make("locked")
        other = self.make("available")
        locked.chmod(0)
        try:
            report = json.loads(self.run_cli("--json", code=1))
            self.assertIsNone(report["total"])
            self.assertIn(b"partial scan", self.run_cli("--list", code=1))
            self.assertEqual({p["path"]: p["size"] for p in report["results"]},
                             {str(locked): None, str(other): 0})
            fast = json.loads(self.run_cli("--json", "--no-size"))
            self.assertEqual(len(fast["results"]), 2)
        finally:
            locked.chmod(0o700)

    def test_large_listing_and_batch_size(self):
        target = self.make("app")
        expected = 0
        for i in range(45):
            d = target / f"dep-{i}"
            d.mkdir()
            f = d / "index.js"
            f.write_bytes(b"x" * (313 * i))
            expected += 4096 + f.stat().st_blocks * 512
        for i in range(1200):
            f = target / "dep-0" / f"long-filename-{i:05d}.js"
            f.write_bytes(b"export {}")
            expected += f.stat().st_blocks * 512
        result = json.loads(self.run_cli("--json"))
        self.assertEqual(result["total"], expected)

    def test_pnpm_and_bun_stores_count_once(self):
        modules = self.make("app")
        expected = 0
        for store in [".pnpm", ".bun"]:
            expected += 4096
            for i in range(110):
                d = modules / store / f"dep-{i}" / "node_modules" / "dep"
                d.mkdir(parents=True)
                script = d / "index.js"
                script.write_bytes(b"export {}")
                (modules / f"link-{store}-{i}").symlink_to(d)
                expected += 3 * 4096 + script.stat().st_blocks * 512
        for threads in ["1", "2", "8"]:
            env = {**os.environ, "BLOOD_THREADS": threads}
            self.assertEqual(self.found(env=env), {"app": expected})

    def test_partial_failure_keeps_other_selections(self):
        replaced, valid = self.make("a"), self.make("b")
        picker = self.pick()
        picker.press(b"a", "2 selected")
        picker.press(b"\r", "[y/N]")
        replaced.rename(self.root / "saved")
        replaced.mkdir()
        picker.press(b"y\n", "Removed 1 of 2")
        picker.finish(self, 1)
        self.assertTrue(replaced.exists())
        self.assertTrue((self.root / "saved").exists())
        self.assertFalse(valid.exists())

    def test_scan_root_replaced_after_selection(self):
        self.make("site")
        picker = self.pick(root=self.root / "site")
        picker.press(b" ", "1 selected")
        picker.press(b"\r", "[y/N]")
        (self.root / "site").rename(self.root / "other")
        replacement = self.make("site")
        picker.press(b"y\n", "not removed")
        picker.finish(self, 1)
        self.assertTrue(replacement.exists())
        self.assertTrue((self.root / "other/node_modules").exists())

    def test_deeper_than_the_descriptor_limit(self):
        def limit():
            resource.setrlimit(resource.RLIMIT_NOFILE, (32, 32))

        project = self.root / Path(*["d"] * 100)
        modules = project / "node_modules"
        (modules / Path(*["d"] * 300)).mkdir(parents=True)
        (project / "package.json").touch()
        (modules / Path(*["d"] * 300) / "index.js").write_bytes(b"x")
        for i in range(40):
            (modules / f"dep-{i}/a/b").mkdir(parents=True)
        self.assertEqual(self.found(preexec_fn=limit),
                         {str(project.relative_to(self.root)): (300 + 40 * 3 + 1) * 4096})
        self.remove_all("Removed 1 of 1", preexec_fn=limit)
        self.assertFalse(modules.exists())

    def test_folders_that_vanish_during_the_scan(self):
        self.make("app")
        for i in range(200):
            (self.root / f"src-{i}").mkdir()
            (self.root / f"app/node_modules/dep-{i}").mkdir()
        done = threading.Event()

        def churn():
            while not done.is_set():
                for parent in ["", "app/node_modules"]:
                    for i in range(40):
                        (self.root / parent / f"temp-{i}").mkdir()
                    for i in range(40):
                        (self.root / parent / f"temp-{i}").rmdir()

        thread = threading.Thread(target=churn)
        thread.start()
        try:
            for _ in range(60):
                self.assertGreaterEqual(self.found()["app"], 200 * 4096)
        finally:
            done.set()
            thread.join()

    @unittest.skipIf(os.geteuid() == 0, "root can bypass permission checks")
    def test_locked_entry_does_not_strand_the_rest(self):
        modules = self.make("app")
        locked = modules / "m-locked" / "lib"
        locked.mkdir(parents=True)
        (locked / "keep").touch()
        for i in range(30):
            (modules / f"dep-{i:02}").mkdir()
            (modules / f"dep-{i:02}" / "index.js").touch()
        locked.chmod(0o500)
        try:
            output = self.remove_all("Removed 0 of 1", 1)
            self.assertIn(b"not fully removed (m-locked/lib/keep: Permission denied)", output)
            self.assertEqual([p.name for p in modules.iterdir()], ["m-locked"])
        finally:
            locked.chmod(0o700)

    @unittest.skipIf(os.geteuid() == 0, "root can bypass permission checks")
    def test_read_only_project_keeps_its_dependencies(self):
        modules = self.make("app")
        (modules / "dep").mkdir()
        modules.parent.chmod(0o500)
        try:
            self.assertIn(b"not removed (Permission denied)", self.remove_all("Removed 0 of 1", 1))
            self.assertTrue((modules / "dep").exists())
        finally:
            modules.parent.chmod(0o700)

    @unittest.skipUnless(sys.platform == "darwin", "needs file flags")
    def test_locked_installation_keeps_its_contents(self):
        modules = self.make("app")
        (modules / "dep").mkdir()
        (modules / "dep/index.js").touch()
        os.chflags(modules, stat.UF_IMMUTABLE)
        try:
            output = self.remove_all("Removed 0 of 1", 1)
            self.assertIn(b"not removed (Operation not permitted)", output)
            self.assertTrue((modules / "dep/index.js").exists())
        finally:
            os.chflags(modules, 0)

    @unittest.skipIf(os.geteuid() == 0, "root can bypass permission checks")
    def test_write_protected_installation_keeps_its_contents(self):
        modules = self.make("app")
        (modules / "dep").mkdir()
        (modules / "dep/index.js").touch()
        modules.chmod(0o555)
        try:
            self.assertIn(b"not removed (Permission denied)", self.remove_all("Removed 0 of 1", 1))
            self.assertTrue((modules / "dep/index.js").exists())
        finally:
            modules.chmod(0o755)

    @unittest.skipUnless(sys.platform == "linux" and os.geteuid() == 0, "needs bind mounts")
    def test_folder_mounted_inside_an_installation_is_not_emptied(self):
        modules, work = self.make("app"), self.root / "work"
        (modules / "linked").mkdir()
        (work / "sub").mkdir(parents=True)
        (work / "sub/file").write_bytes(b"x" * 8192)
        outer = self.root / "bind_outer"
        outer.mkdir()
        whole = self.root / "whole/node_modules"
        whole.mkdir(parents=True)
        subprocess.run(["mount", "--bind", work, modules / "linked"], check=True)
        subprocess.run(["mount", "--bind", work, outer], check=True)
        subprocess.run(["mount", "--bind", work, whole], check=True)
        try:
            self.assertEqual(self.found(code=1), {"app": None})
            for skipped in ["bind_outer (another volume)", "whole/node_modules (another volume)"]:
                self.assertIn(skipped.encode(), self.errors)
            self.assertIn(b"contains another volume", self.pick().screen)
            self.assertIn(b"not fully removed (linked: ", self.remove_all("Removed 0 of 1", 1, "--no-size"))
            self.assertTrue((work / "sub/file").exists())
        finally:
            subprocess.run(["umount", whole], check=True)
            subprocess.run(["umount", outer], check=True)
            subprocess.run(["umount", modules / "linked"], check=True)

    def test_quitting_early_claims_nothing(self):
        for i in range(6000):
            (self.root / f"{i // 100}/{i}").mkdir(parents=True)
        self.make("0/0")
        picker = Picker(self, self.root)
        picker.expect("scanning")
        picker.press(b"q", "\x1b[?1049l")
        picker.finish(self)
        while select.select([picker.master], [], [], 0)[0]:
            picker.buffer += os.read(picker.master, 65536)
        self.assertNotIn(b"No node_modules", picker.buffer)

    @unittest.skipIf(os.geteuid() == 0, "root can bypass permission checks")
    def test_unreadable_dependency_gives_a_lower_bound(self):
        modules = self.make("app")
        for name in ["a", "b", "locked"]:
            (modules / name).mkdir()
        (modules / "locked").chmod(0)
        try:
            self.assertEqual(self.found(code=1), {"app": None})
            self.assertIn(b" 12.0 KiB+  ", self.run_cli("--list", code=1))
            picker = self.pick()
            self.assertIn(b"1 unreadable", picker.screen)
            picker.press(b"a", "1 selected")
            self.assertIn(b"delete 1 selected (12.0 KiB+)?", picker.press(b"\r", "[y/N]"))
            picker.press(b"n\n", "Cancelled")
        finally:
            (modules / "locked").chmod(0o700)

    def test_application_folders_are_left_out(self):
        self.make("site.app")
        (self.root / "site.app/contents").mkdir()
        self.make("Editor.APP/Contents/Resources/app")
        (self.root / "Editor.APP/Contents/Info.plist").touch()
        self.make("work")
        for tool in ["Library/Tool", ".config/yarn/global", ".local/share/pnpm/global/5"]:
            self.make(tool)
        (self.make("prefix/lib", manifest=False) / "npm").mkdir()
        (self.make("mono/lib") / "npm").mkdir()
        env = {**os.environ, "HOME": str(self.root)}
        self.assertEqual(set(self.found(env=env)), {"site.app", "work", "mono/lib"})
        # On most Macs, HOME can differ from the root in case alone.
        other = str(self.root).upper()
        if os.path.exists(other):
            self.assertEqual(len(self.found(env={**env, "HOME": other})), 3)
        # Naming a folder explicitly scans it.
        self.assertEqual(set(self.found(".config", env=env)), {".config/yarn/global"})

    def test_mark_all_skips_folders_without_package_json(self):
        source, install = self.make("src", manifest=False), self.make("web")
        picker = self.pick()
        picker.press(b"a", "1 selected")
        review = picker.press(b"\r", "[y/N]")
        self.assertIn(os.fsencode(install), review)
        self.assertNotIn(os.fsencode(source), review)
        picker.press(b"n\n", "Cancelled")
        picker.finish(self)

    def test_answer_typed_before_the_question_is_dropped(self):
        folders = [self.make(f"project-with-a-long-name-{i:04}") for i in range(1200)]
        picker = self.pick("--no-size")
        picker.press(b"a", "1200 selected")
        # The review is longer than a terminal buffers, and nobody reads it yet.
        os.write(picker.master, b"\r")
        time.sleep(0.3)
        os.write(picker.master, b"y\n")
        picker.expect("[y/N]")
        picker.press(b"n\n", "Cancelled")
        picker.finish(self)
        self.assertTrue(all(folder.exists() for folder in folders))

    def volume(self, filesystem, mount):
        """Mounts a small disposable volume on a new folder."""
        image = self.root / f"{mount.name}.dmg"
        subprocess.run(["hdiutil", "create", "-quiet", "-size", "8m", "-fs", filesystem, image], check=True)
        mount.mkdir()
        subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", mount, image], check=True)
        def detach():
            for attempt in range(5):
                if not os.path.ismount(mount):
                    return
                res = subprocess.run(["hdiutil", "detach", "-quiet", "-force", mount])
                if res.returncode == 0 or not os.path.ismount(mount):
                    return
                if attempt == 4:
                    res.check_returncode()
                time.sleep(0.5)

        self.addCleanup(detach)
        return mount

    @unittest.skipUnless(sys.platform == "darwin", "needs hdiutil")
    def test_other_volumes_are_left_alone(self):
        modules = self.make("app")
        for name in ["dep", "zzz"]:
            (modules / name).mkdir()
        keep = self.volume("HFS+", self.root / "disk") / "project/node_modules"
        keep.mkdir(parents=True)
        (self.root / "whole").mkdir()
        self.volume("HFS+", self.root / "whole/node_modules")
        self.assertEqual(self.found(), {"app": 8192})
        for skipped in ["disk (another volume)", "whole/node_modules (another volume)"]:
            self.assertIn(skipped.encode(), self.errors)
        inner = self.volume("HFS+", modules / "mounted") / "keep"
        inner.touch()
        self.assertEqual(self.found(code=1), {"app": None})
        self.assertIn(b"contains another volume", self.pick().screen)
        self.assertIn(b"mounted: Resource busy", self.remove_all("Removed 0 of 1", 1, "--no-size"))
        self.assertTrue(keep.exists() and inner.exists())
        self.assertEqual([p.name for p in modules.iterdir()], ["mounted"])

    @unittest.skipUnless(sys.platform == "darwin", "needs hdiutil")
    def test_files_that_vanish_with_another(self):
        # exFAT keeps attributes in a second file that goes away with the first.
        self.root = self.volume("ExFAT", self.root / "disk")
        modules = self.make("app")
        for i in range(120):
            (modules / f"{i}.js").touch()
        subprocess.run(["xattr", "-w", "test", "1", *modules.glob("[0-9]*")], check=True)
        self.assertGreater(len(os.listdir(modules)), 200)
        self.remove_all("Removed 1 of 1")
        self.assertFalse(modules.exists())

    def test_renamed_away_during_removal(self):
        for replace in [False, True]:
            with self.subTest(replace=replace):
                base = self.root / ("replace" if replace else "move")
                modules = self.make(base.name + "/app")
                for i in range(120):
                    d = modules / f"dep-{i:03d}"
                    d.mkdir()
                    for j in range(40):
                        (d / f"f{j}.js").write_bytes(b"x")
                saved = modules.parent / "saved"
                picker = self.pick("--no-size", root=base)
                picker.press(b"a", "1 selected")
                picker.press(b"\r", "[y/N]")
                done = threading.Event()
                moved = threading.Event()

                def mover():
                    while not done.is_set():
                        try:
                            if len(os.listdir(modules)) < 120:
                                modules.rename(saved)
                                if replace:
                                    modules.mkdir()
                                    (modules / "keep").touch()
                                moved.set()
                                return
                        except FileNotFoundError:
                            return
                        time.sleep(0.001)

                thread = threading.Thread(target=mover)
                thread.start()
                try:
                    output = picker.press(b"y\n", "Removed ")
                    picker.finish(self, 1 if moved.is_set() else 0)
                finally:
                    done.set()
                    thread.join()
                self.assertTrue(moved.is_set(), "test did not win the rename race during removal")
                self.assertIn(b"it moved during removal", output)
                self.assertTrue(saved.exists())
                if replace:
                    self.assertTrue((modules / "keep").exists())

    @unittest.skipIf(os.geteuid() == 0, "root can bypass permission checks")
    def test_removed_estimate_marks_only_unmeasured_removals(self):
        good = self.make("a")
        (good / "f.js").write_bytes(b"x" * 4096)
        bad = self.make("b")
        (bad / "locked").mkdir()
        (bad / "locked").chmod(0)
        try:
            picker = self.pick()
            picker.press(b"a", "2 selected")
            picker.press(b"\r", "[y/N]")
            bad.parent.chmod(0o500)
            try:
                output = picker.press(b"y\n", "estimated")
                picker.finish(self, 1)
            finally:
                bad.parent.chmod(0o700)
            self.assertIn(b"Removed 1 of 2", output)
            self.assertIn(b"4.0 KiB estimated", output + b"estimated")
            self.assertNotIn(b"4.0 KiB+", output)
        finally:
            (bad / "locked").chmod(0o700)

    @unittest.skipIf(os.geteuid() == 0, "root can bypass permission checks")
    def test_header_fits_at_40_columns(self):
        for i in range(12):
            nm = self.make(f"app-{i}")
            (nm / "big.bin").write_bytes(b"x" * 65536)
        locked = self.root / "locked"
        locked.mkdir()
        locked.chmod(0)
        try:
            picker = Picker(self, self.root)
            picker.resize(40, 12)
            screen = picker.expect("enter review")
            plain = re.sub(rb"\x1b\[[0-9;?]*[A-Za-z]", b"", screen).decode(errors="replace")
            for line in plain.split("\r\n"):
                self.assertLessEqual(len(line), 40, f"line overflowed 40 cols: {line!r}")
            picker.press(b"q", "\x1b[?1049l")
            picker.finish(self)
        finally:
            locked.chmod(0o700)

    def test_key_pause_after_slow_scan(self):
        for a in range(30):
            for b in range(100):
                (self.root / f"src-{a:02d}/m-{b:03d}").mkdir(parents=True)
        for i, n in enumerate([1, 40]):
            nm = self.make(f"app-{i}")
            for j in range(n):
                (nm / f"f{j}.js").write_bytes(b"x" * 4096)
        picker = Picker(self, self.root, env={"BLOOD_THREADS": "1"})
        picker.expect("scanning")
        # Pause the process mid-scan so elapsed scan time exceeds the 150 ms threshold.
        os.kill(picker.proc.pid, signal.SIGSTOP)
        time.sleep(0.18)
        os.kill(picker.proc.pid, signal.SIGCONT)
        picker.expect("enter review")
        os.write(picker.master, b" ")
        time.sleep(0.08)
        early = b""
        while select.select([picker.master], [], [], 0.02)[0]:
            early += os.read(picker.master, 65536)
        self.assertNotIn(b"1 selected", early)
        time.sleep(0.22)
        picker.press(b" ", "1 selected")
        picker.press(b"q", "\x1b[?1049l")
        picker.finish(self)


if __name__ == "__main__":
    unittest.main()
