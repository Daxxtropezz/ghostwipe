"""Non-destructive regression checks; package tools and system-temp scans are mocked."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

CLI = Path(__file__).resolve().parents[1] / 'ghostwipe'
REAL_FIND = shutil.which('find')


@unittest.skipIf(os.geteuid() == 0, 'Run these user-level checks without root')
class SecurityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / 'home'
        self.home.mkdir()
        self.state = self.root / 'state'
        self.cache = self.home / '.cache'
        self.cache.mkdir()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.calls = self.root / 'calls'
        self.env = dict(os.environ, HOME=str(self.home), XDG_STATE_HOME=str(self.state),
                        XDG_CACHE_HOME=str(self.cache), PATH=str(self.bin) + os.pathsep + os.environ['PATH'],
                        CALLS=str(self.calls), REAL_FIND=REAL_FIND, TERM='dumb')
        self.stub('uname', 'case "$1" in -s) echo Linux;; -m) echo x86_64;; *) echo test;; esac')
        self.stub('apt-get', 'echo apt-get >> "$CALLS"; exit 99')
        self.stub('journalctl', 'echo journalctl >> "$CALLS"; exit 99')
        self.stub('sudo', 'echo sudo >> "$CALLS"; exit 0')
        self.stub('find', 'case "$2" in /tmp|/var/tmp) exit 0;; esac\nexec "$REAL_FIND" "$@"')

    def stub(self, name, body):
        target = self.bin / name
        target.write_text('#!/bin/sh\n' + body + '\n')
        target.chmod(0o755)

    def run_cli(self, *args, env=None, input_text=''):
        return subprocess.run(['bash', str(CLI), *args], env=env or self.env,
                              input=input_text, text=True, capture_output=True, timeout=15)

    def old_file(self, directory, name='old'):
        path = directory / name
        path.write_text('protected content')
        os.utime(path, (1, 1))
        return path

    def state_dir(self):
        path = self.state / 'ghostwipe'
        path.mkdir(parents=True, mode=0o700)
        return path

    def test_exact_version_no_side_effects(self):
        result = self.run_cli('--version')
        self.assertEqual(result.stdout, 'Ghostwipe v2.1.4\n')
        self.assertEqual(result.returncode, 0)
        self.assertFalse(self.state.exists())

    def test_dry_run_never_calls_sudo_or_writes_logs(self):
        old = self.old_file(self.cache)
        result = self.run_cli('--dry-run', 'clean')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(str(old), result.stdout)
        self.assertTrue(old.exists())
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.state.exists())

    def test_log_symlink_and_hardlink_rejected(self):
        sentinel = self.old_file(self.home)
        sentinel.chmod(0o600)
        logfile = self.state_dir() / 'ghostwipe.log'
        for kind in ('symlink', 'hardlink'):
            with self.subTest(kind=kind):
                if kind == 'symlink':
                    logfile.symlink_to(sentinel)
                else:
                    os.link(sentinel, logfile)
                result = self.run_cli('--invalid')
                self.assertEqual(result.returncode, 2)
                self.assertEqual(sentinel.read_text(), 'protected content')
                self.assertEqual(sentinel.stat().st_mode & 0o777, 0o600)
                logfile.unlink()

    def test_private_log_created(self):
        self.run_cli('--invalid')
        path = self.state / 'ghostwipe' / 'ghostwipe.log'
        self.assertEqual(path.parent.stat().st_mode & 0o777, 0o700)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertIn('Unknown argument', path.read_text())

    def test_cache_redirect_to_documents_rejected(self):
        documents = self.home / 'Documents'
        documents.mkdir()
        sentinel = self.old_file(documents)
        result = self.run_cli('clean', env=dict(self.env, XDG_CACHE_HOME=str(documents)))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(sentinel.exists())
        self.assertIn('Skipping cache', result.stderr)

    def test_cache_symlink_rejected_and_legitimate_cache_cleaned(self):
        documents = self.home / 'Documents'
        documents.mkdir()
        sentinel = self.old_file(documents)
        old = self.old_file(self.cache)
        fresh = self.cache / 'fresh'
        fresh.write_text('fresh')
        (self.cache / 'link').symlink_to(documents, target_is_directory=True)
        result = self.run_cli('clean')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(old.exists())
        self.assertTrue(fresh.exists())
        self.assertTrue(sentinel.exists())
        self.assertTrue(self.cache.is_dir())
        self.cache.rename(self.home / 'cache')
        self.cache.symlink_to(documents, target_is_directory=True)
        result = self.run_cli('clean')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Skipping unsafe cache', result.stderr)
        self.assertTrue(sentinel.exists())

    def test_deep_clean_eof_is_cancelled(self):
        result = self.run_cli('deep-clean')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Deep cleanup cancelled', result.stderr)
        self.assertFalse(self.calls.exists())


if __name__ == '__main__':
    unittest.main()
