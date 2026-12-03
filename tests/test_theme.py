"""Non-destructive terminal styling checks using a disposable state directory."""
import errno
import os
from pathlib import Path
import pty
import select
import subprocess
import tempfile
import time
import unittest

CLI = Path(__file__).resolve().parents[1] / "ghostwipe"
ESC = b"\x1b["


class ThemeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        self.env = os.environ.copy()
        self.env.pop("NO_COLOR", None)
        self.env.update(TERM="xterm-256color", XDG_STATE_HOME=str(root / "state"))
        self.bin = root / "bin"
        self.bin.mkdir()
        self.env["PATH"] = str(self.bin) + os.pathsep + self.env["PATH"]
        self.stub("figlet", "printf 'Ghostwipe ASCII\\n'")
        self.stub("fastfetch", "[ \"$*\" = '--pipe true' ] || exit 9\nprintf 'OS: Test system\\n'")
        self.stub("lolcat", "exit 99")

    def stub(self, name, body):
        path = self.bin / name
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)

    def run_pipe(self, *args, input_text="", env=None):
        return subprocess.run(["bash", str(CLI), *args], input=input_text.encode(),
                              capture_output=True, env=env or self.env, timeout=15)

    def run_tty(self, *args, input_text="", env=None):
        master, slave = pty.openpty()
        try:
            with subprocess.Popen(["bash", str(CLI), *args], stdin=slave, stdout=slave,
                                  stderr=slave, env=env or self.env) as proc:
                os.close(slave)
                slave = None
                try:
                    if input_text:
                        os.write(master, input_text.encode())
                    output = bytearray()
                    deadline = time.monotonic() + 15
                    while time.monotonic() < deadline:
                        if not select.select([master], [], [], 0.1)[0]:
                            continue
                        try:
                            chunk = os.read(master, 65536)
                        except OSError as exc:
                            if exc.errno == errno.EIO:
                                break
                            raise
                        if not chunk:
                            break
                        output.extend(chunk)
                    else:
                        self.fail("Terminal output timed out")
                    return proc.wait(timeout=2), bytes(output)
                finally:
                    if proc.poll() is None:
                        proc.kill()
        finally:
            os.close(master)
            if slave is not None:
                os.close(slave)

    def test_blue_banner_menu_and_exit(self):
        code, output = self.run_tty(input_text="0\n")
        self.assertEqual(code, 0)
        self.assertIn(b"\x1b[1;94mGhostwipe ASCII\x1b[0m", output)
        self.assertIn(b"\x1b[1;96m  |  O   O  |", output)
        self.assertIn(b"\x1b[1;94m[2]\x1b[0m Safe Cleanup", output)
        self.assertIn(b"\x1b[96mGoodbye.\x1b[0m", output)

    def test_skull_stacks_on_narrow_terminal_and_figlet_fallback(self):
        self.stub("tput", "printf '20\\n'")
        code, output = self.run_tty(input_text="0\n")
        self.assertEqual(code, 0)
        self.assertIn(b"\x1b[1;96m  |  O   O  |\x1b[0m", output)
        self.assertIn(b"\x1b[1;94mGhostwipe ASCII\x1b[0m", output)
        self.assertLess(output.index(b"'-----'"), output.index(b"Ghostwipe ASCII"))
        self.stub("figlet", "printf 'A very wide Ghostwipe title\\n'")
        code, output = self.run_tty(input_text="0\n")
        self.assertEqual(code, 0)
        self.assertNotIn(b"A very wide Ghostwipe title", output)
        self.assertIn(b"\x1b[1;94mGhostwipe\x1b[0m", output)
        self.stub("figlet", "exit 1")
        code, output = self.run_tty(input_text="0\n")
        self.assertEqual(code, 0)
        self.assertIn(b"\x1b[1;94mGhostwipe\x1b[0m", output)
        self.assertIn(b"|  O   O  |", output)

    def test_no_color_and_dumb_terminal(self):
        for settings in ({"NO_COLOR": "1"}, {"TERM": "dumb"}):
            with self.subTest(settings=settings):
                code, output = self.run_tty(input_text="0\n", env=dict(self.env, **settings))
                self.assertEqual(code, 0)
                self.assertNotIn(ESC, output)
                self.assertIn(b"Goodbye.", output)

    def test_redirected_output_and_version(self):
        result = self.run_pipe(input_text="0\n")
        self.assertEqual(result.returncode, 0)
        self.assertNotIn(ESC, result.stdout + result.stderr)
        self.assertIn(b"[2] Safe Cleanup", result.stdout)
        self.assertIn(b"|  O   O  |", result.stdout)
        version = self.run_pipe("--version")
        self.assertRegex(version.stdout, rb"^Ghostwipe v\d+\.\d+\.\d+\n$")

    def test_fetch_is_recolored_and_fallback_works(self):
        code, output = self.run_tty("info")
        self.assertEqual(code, 0)
        self.assertIn(b"\x1b[96mOS: Test system\x1b[0m", output)
        self.stub("fastfetch", "exit 1")
        self.stub("neofetch", "[ \"$*\" = '--stdout' ] || exit 9\nprintf 'OS: Fallback system\\n'")
        code, output = self.run_tty("info")
        self.assertEqual(code, 0)
        self.assertIn(b"\x1b[96mOS: Fallback system\x1b[0m", output)
        self.stub("neofetch", "exit 1")
        result = self.run_pipe("info")
        self.assertEqual(result.returncode, 0)
        self.assertIn(b"Root Disk", result.stdout)
        self.assertNotIn(ESC, result.stdout + result.stderr)

    def test_warning_and_error_remain_distinct(self):
        code, output = self.run_tty("deep-clean", input_text="NO\n")
        self.assertEqual(code, 0)
        self.assertIn(b"\x1b[1;33m[WARNING]\x1b[0m Deep cleanup cancelled", output)
        self.assertNotIn(b"Starting deep cleanup", output)
        code, output = self.run_tty("--invalid-option")
        self.assertEqual(code, 2)
        self.assertIn(b"\x1b[1;31m[ERROR]\x1b[0m Unknown argument", output)
        result = self.run_pipe("--invalid-option")
        self.assertNotIn(ESC, result.stderr)
        self.assertIn(b"[ERROR] Unknown argument", result.stderr)
        for logfile in Path(self.env["XDG_STATE_HOME"]).rglob("*.log"):
            self.assertNotIn(ESC, logfile.read_bytes())


if __name__ == "__main__":
    unittest.main()
