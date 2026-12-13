import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class BootstrapTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='nvim-ci-test-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / 'repo'
        (self.repo / 'scripts').mkdir(parents=True)
        shutil.copy2(ROOT / 'scripts/ci-unix.sh', self.repo / 'scripts/ci-unix.sh')
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.runner = self.root / 'runner'
        self.runner.mkdir()
        self.env = dict(os.environ, GITHUB_ACTIONS='true', RUNNER_TEMP=str(self.runner),
                        PATH=str(self.bin) + os.pathsep + '/usr/bin:/bin')
        for name in ('BASH_ENV', 'ENV', 'NVIM_APPNAME'):
            self.env.pop(name, None)
        for name in ('git', 'rg', 'ag', 'fzf', 'ctags'):
            self.stub(self.bin / name, 'exit 0')
        self.stub(self.bin / 'python3', 'if [[ ${1:-} == - ]]; then /bin/cat >/dev/null; fi; exit 0')
        self.stub(self.bin / 'nvim', '''
if [[ "$*" == *'Lazy! sync'* ]]; then
  if [[ ${FAULT:-} == setup ]]; then exit 19; fi
  if [[ ${FAULT:-} != marker ]]; then printf passed > "$NVIM_SMOKE_SUCCESS"; fi
fi
exit 0
''')
        self.stub(self.repo / 'install.sh', 'test "${1:-}" = --no-deps; exit 0')
        self.stub(self.repo / 'scripts/smoke.sh', 'if [[ ${FAULT:-} == smoke ]]; then exit 21; fi; printf "fixture smoke passed\\n"')

    def stub(self, path, body):
        path.write_text('#!/bin/bash\nset -euo pipefail\n' + body + '\n')
        path.chmod(0o755)

    def invoke(self, fault=''):
        return subprocess.run(['bash', str(self.repo / 'scripts/ci-unix.sh')],
                              env=dict(self.env, FAULT=fault), cwd=self.repo,
                              text=True, capture_output=True, timeout=15)

    def test_success_reaches_smoke(self):
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('fixture smoke passed', result.stdout)
        self.assertTrue((self.runner / 'nvim-unix-logs/smoke.log').is_file())

    def test_setup_failure_stops_before_smoke(self):
        result = self.invoke('setup')
        self.assertEqual(result.returncode, 19, result.stdout + result.stderr)
        self.assertNotIn('fixture smoke passed', result.stdout)

    def test_missing_marker_stops_before_smoke(self):
        result = self.invoke('marker')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('fixture smoke passed', result.stdout)

    def test_smoke_failure_is_not_masked_by_tee(self):
        result = self.invoke('smoke')
        self.assertEqual(result.returncode, 21, result.stdout + result.stderr)

    def test_refuses_non_ci_host(self):
        self.env.pop('GITHUB_ACTIONS')
        result = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('disposable GitHub runner', result.stderr)
        self.assertEqual(list(self.runner.iterdir()), [])


class WorkflowContractTests(unittest.TestCase):
    """macOS Intel has no Homebrew bottles (since September 2026); building
    ripgrep and fzf from source exceeds the dependency step's time limit.
    These tests run the real dependency step with stubbed package managers."""

    def setUp(self):
        self.text = (ROOT / '.github/workflows/ci.yml').read_text()
        self.temp = tempfile.TemporaryDirectory(prefix='nvim-ci-workflow-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def matrix_entry(self, name):
        match = re.search(r'^ {10}- name: ' + re.escape(name) + r'\n((?: {12}.*\n|\s*\n)+)',
                          self.text, re.MULTILINE)
        self.assertIsNotNone(match, name)
        return match.group(1)

    def step(self, name):
        match = re.search(r'^ {6}- name: ' + re.escape(name) + r'\n((?: {8}.*\n|\s*\n)+)',
                          self.text, re.MULTILINE)
        self.assertIsNotNone(match, name)
        return match.group(1)

    def tool_script(self):
        """The platform-specific part of the dependency step, before pip/npm."""
        block = self.step('Install native test dependencies')
        body = block.split('        run: |\n', 1)[1]
        lines = [line[10:] for line in body.splitlines()]
        script = '\n'.join(lines)
        self.assertIn('python3 -m pip install pynvim', script)
        return script.split('python3 -m pip install pynvim', 1)[0]

    def fixture(self, archive, member):
        """A tarball laid out like the upstream release, holding a stub binary."""
        src = self.root / 'fixture'
        target = src / member
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text('#!/bin/bash\necho "%s fixture"\n' % target.name)
        target.chmod(0o755)
        path = self.root / 'assets' / archive
        path.parent.mkdir(exist_ok=True)
        subprocess.run(['tar', '-czf', str(path), '-C', str(src), member.split('/')[0]], check=True)
        shutil.rmtree(src)
        return path, hashlib.sha256(path.read_bytes()).hexdigest()

    def run_step(self, env, pin=True):
        stub = self.root / 'stub'
        stub.mkdir(exist_ok=True)
        log = self.root / 'calls.log'
        for name in ('brew', 'sudo', 'apt-get'):
            (stub / name).write_text('#!/bin/bash\necho "%s $*" >> %s\n' % (name, log))
            (stub / name).chmod(0o755)
        # curl serves the fixture with the same file name as the pinned URL.
        (stub / 'curl').write_text('#!/bin/bash\nout=; url=\nwhile [[ $# -gt 0 ]]; do\n'
                                   '  case $1 in -o) out=$2; shift 2;; --retry|--max-time) shift 2;;'
                                   ' -*) shift;; *) url=$1; shift;; esac\ndone\n'
                                   'cp "%s/${url##*/}" "$out"\n' % (self.root / 'assets'))
        (stub / 'curl').chmod(0o755)
        script = self.tool_script()
        if pin:
            for archive, member in (('ripgrep-16.0.0-x86_64-apple-darwin.tar.gz', 'ripgrep-16.0.0-x86_64-apple-darwin/rg'),
                                    ('fzf-0.75.0-darwin_amd64.tar.gz', 'fzf')):
                _, digest = self.fixture(archive, member)
                script = re.sub(r'(' + re.escape(archive) + r' \\\n\s+)[0-9a-f]{64}', r'\g<1>' + digest, script)
        else:
            self.fixture('ripgrep-16.0.0-x86_64-apple-darwin.tar.gz', 'ripgrep-16.0.0-x86_64-apple-darwin/rg')
            self.fixture('fzf-0.75.0-darwin_amd64.tar.gz', 'fzf')
        runner = self.root / 'runner'
        runner.mkdir(exist_ok=True)
        github_path = self.root / 'github_path'
        result = subprocess.run(['bash', '--noprofile', '--norc', '-e', '-o', 'pipefail', '-c', script],
                                env=dict(os.environ, PATH=str(stub) + os.pathsep + '/usr/bin:/bin',
                                         RUNNER_TEMP=str(runner), GITHUB_PATH=str(github_path), **env),
                                text=True, capture_output=True, timeout=30)
        calls = log.read_text() if log.exists() else ''
        paths = github_path.read_text().split() if github_path.exists() else []
        return result, calls, paths

    def test_every_platform_runs_the_smoke_suite(self):
        for name in ('Ubuntu x86-64', 'macOS ARM64', 'macOS Intel'):
            self.matrix_entry(name)
        self.assertIn('        run: bash scripts/ci-unix.sh\n', self.text)

    def test_only_macos_intel_is_prebuilt(self):
        self.assertRegex(self.matrix_entry('macOS Intel'), r'\n {12}prebuilt: true\n')
        for name in ('Ubuntu x86-64', 'macOS ARM64'):
            self.assertNotIn('prebuilt', self.matrix_entry(name))
        self.assertIn("          PREBUILT: ${{ matrix.prebuilt && '1' || '' }}\n",
                      self.step('Install native test dependencies'))

    def test_macos_intel_installs_verified_binaries_on_path(self):
        result, calls, paths = self.run_step({'RUNNER_OS': 'macOS', 'PREBUILT': '1'})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, 'brew install the_silver_searcher universal-ctags\n')
        self.assertEqual(len(paths), 1)
        for tool in ('rg', 'fzf'):
            binary = Path(paths[0]) / tool
            self.assertTrue(os.access(binary, os.X_OK), binary)

    def test_macos_intel_rejects_a_checksum_mismatch(self):
        result, _, paths = self.run_step({'RUNNER_OS': 'macOS', 'PREBUILT': '1'}, pin=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('FAILED', result.stdout + result.stderr)
        self.assertEqual(paths, [])

    def test_pins_are_exact_release_urls(self):
        script = self.tool_script()
        for url in (r'BurntSushi/ripgrep/releases/download/(\d+\.\d+\.\d+)/ripgrep-\1-x86_64-apple-darwin\.tar\.gz',
                    r'junegunn/fzf/releases/download/v(\d+\.\d+\.\d+)/fzf-\1-darwin_amd64\.tar\.gz'):
            self.assertRegex(script, r'fetch https://github\.com/' + url + r' \\\n\s+[0-9a-f]{64}\n')

    def test_macos_arm64_still_uses_homebrew(self):
        result, calls, paths = self.run_step({'RUNNER_OS': 'macOS', 'PREBUILT': ''})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, 'brew install ripgrep the_silver_searcher fzf universal-ctags\n')
        self.assertEqual(paths, [])

    def test_linux_still_uses_apt(self):
        result, calls, _ = self.run_step({'RUNNER_OS': 'Linux', 'PREBUILT': ''})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('apt-get install -y ripgrep silversearcher-ag fzf universal-ctags', calls)
        self.assertNotIn('brew', calls)


if __name__ == '__main__':
    unittest.main(verbosity=2)
