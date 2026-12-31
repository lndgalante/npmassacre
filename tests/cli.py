"""Integration tests for the native binary. All deletions use temporary trees."""
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import signal
import struct
import subprocess
import tempfile
import termios
import time
import unittest

BIN = Path(os.getenv("NPMASSACRE", Path(__file__).resolve().parents[1] / "npmassacre")).resolve()


class Picker:
    def __init__(self, test, *args):
        self.master, self.slave = pty.openpty()
        test.addCleanup(os.close, self.master)
        test.addCleanup(os.close, self.slave)
        self.resize(80, 24)
        self.mode = termios.tcgetattr(self.slave)
        self.proc = subprocess.Popen(
            [BIN, *args], stdin=self.slave, stdout=self.slave, stderr=self.slave,
            env={**os.environ, "TERM": "xterm-256color", "NO_COLOR": "1"},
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

    def make(self, project):
        d = self.root / project / "node_modules"
        d.mkdir(parents=True)
        return d

    def run_cli(self, *args, code=0):
        p = subprocess.run([BIN, *args], input=b"a\ry\n", capture_output=True,
                           cwd=self.root, timeout=10)
        self.assertEqual(p.returncode, code, (p.stderr, p.stdout))
        return p.stdout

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
        self.run_cli("linked/", code=1)

    def test_no_size_prunes_and_keeps_null_distinct_from_zero(self):
        self.make("b")
        self.make("a")
        self.make("b/node_modules/nested")
        self.make("test.app")
        self.make(".git")
        result = json.loads(self.run_cli("--json", "--no-size", "-d", "."))
        self.assertIsNone(result["total"])
        self.assertEqual(result["results"], [
            {"path": str(self.root / p / "node_modules"), "size": None} for p in ["a", "b"]
        ])

    def test_cancel_and_interrupt_restore_tty(self):
        folder = self.make("fixture")
        for key in [b"q", b"\x03", b"\x04", b"\x1b", None]:
            picker = Picker(self, self.root)
            picker.expect("enter review")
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
        picker = Picker(self, self.root)
        picker.expect("enter review")
        pasted = b"\x1b[200~a \ry\n" + b"q" * 500 + b"\x1b[201~"
        picker.press(pasted + b"j", "2/2    0 selected")
        picker.press(b"q", "\x1b[?1049l")
        picker.finish(self)
        self.assertTrue(all(d.exists() for d in dirs))

    def test_default_no(self):
        folder = self.make("fixture")
        picker = Picker(self, self.root)
        picker.expect("enter review")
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
        picker = Picker(self, "--no-size", self.root)
        picker.expect("enter review")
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
        picker = Picker(self, self.root)
        picker.expect("enter review")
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
                picker = Picker(self, base)
                picker.expect("enter review")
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
                picker.press(b"y\n", "Could not remove")
                picker.finish(self, 1)
                self.assertTrue(guard.exists())

    def test_resize_fast_input_and_typeahead(self):
        first, second = self.make("first"), self.make("second")
        picker = Picker(self, self.root)
        picker.expect("enter review")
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
            picker = Picker(self, self.root)
            picker.expect("enter review")
            picker.press(b" ", "1 selected")
            picker.press(b"\r", "[y/N]")
            picker.press(b"y\n", "Removed 1 of 1")
            picker.finish(self)
            self.assertNotIn("node_modules", os.listdir(fds[-1]))
        finally:
            for fd in fds:
                os.close(fd)

    def test_incomplete_scan_reports_missing_subtree(self):
        project = self.root
        for _ in range(257):
            project /= "d"
        (project / "node_modules").mkdir(parents=True)
        # Remove the deepest entries before TemporaryDirectory recurses on
        # hosts with a low per-process file descriptor limit.
        for parent in reversed(project.relative_to(self.root).parents):
            if parent != Path("."):
                self.addCleanup((self.root / parent).rmdir)
        self.addCleanup(project.rmdir)
        self.addCleanup((project / "node_modules").rmdir)
        output = subprocess.run([BIN, "--json", self.root], capture_output=True, timeout=10)
        self.assertEqual(output.returncode, 1)
        report = json.loads(output.stdout)
        self.assertEqual(report["results"], [])
        self.assertIsNone(report["total"])
        # Some platforms run out of file descriptors before the depth limit.
        self.assertTrue(b"scan depth" in output.stderr or b"open files" in output.stderr)
        self.assertIn(b"incomplete", self.run_cli("--list", code=1))

    @unittest.skipIf(os.geteuid() == 0, "root can bypass permission checks")
    def test_unreadable_size_and_working_fast_path(self):
        locked = self.make("locked")
        other = self.make("available")
        locked.chmod(0)
        try:
            report = json.loads(self.run_cli("--json", code=1))
            self.assertIsNone(report["total"])
            self.assertIn(b"1 unknown", self.run_cli("--list", code=1))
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
        rows = json.loads(self.run_cli("--json"))["results"]
        self.assertEqual(rows, [{"path": str(modules), "size": expected}])

    def test_partial_failure_keeps_other_selections(self):
        replaced, valid = self.make("a"), self.make("b")
        picker = Picker(self, self.root)
        picker.expect("enter review")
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
        picker = Picker(self, self.root / "site")
        picker.expect("enter review")
        picker.press(b" ", "1 selected")
        picker.press(b"\r", "[y/N]")
        (self.root / "site").rename(self.root / "other")
        replacement = self.make("site")
        picker.press(b"y\n", "Could not remove")
        picker.finish(self, 1)
        self.assertTrue(replacement.exists())
        self.assertTrue((self.root / "other/node_modules").exists())


if __name__ == "__main__":
    unittest.main()
