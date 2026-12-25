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
    """Runs the real dependency step with stubbed package managers."""

    def setUp(self):
        self.text = (ROOT / '.github/workflows/ci.yml').read_text()
        self.temp = tempfile.TemporaryDirectory(prefix='nvim-ci-workflow-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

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

    def run_step(self, runner_os):
        stub = self.root / 'stub'
        stub.mkdir(exist_ok=True)
        log = self.root / 'calls.log'
        for name in ('brew', 'sudo', 'apt-get'):
            (stub / name).write_text('#!/bin/bash\necho "%s $*" >> %s\n' % (name, log))
            (stub / name).chmod(0o755)
        script = self.tool_script()
        result = subprocess.run(['bash', '--noprofile', '--norc', '-e', '-o', 'pipefail', '-c', script],
                                env=dict(os.environ, PATH=str(stub) + os.pathsep + '/usr/bin:/bin',
                                         RUNNER_OS=runner_os),
                                text=True, capture_output=True, timeout=30)
        return result, log.read_text() if log.exists() else ''

    def test_smoke_matrix_is_ubuntu_and_macos_arm64(self):
        names = re.findall(r'^ {10}- name: (.+)$', self.text, re.MULTILINE)
        self.assertEqual(names, ['Ubuntu x86-64', 'macOS ARM64'])
        self.assertIn('        run: bash scripts/ci-unix.sh\n', self.text)

    def test_every_system_runs_the_same_supported_node(self):
        windows = (ROOT / 'scripts/windows-dependencies.ps1').read_text()
        unix = re.findall(r"node-version: '([^']+)'", self.text)
        self.assertEqual(unix, re.findall(r"'nodejs-lts' = '([^']+)'", windows))
        self.assertRegex(unix[0], r'^26\.\d+\.\d+$')

    def test_macos_uses_homebrew(self):
        result, calls = self.run_step('macOS')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, 'brew install ripgrep the_silver_searcher fzf universal-ctags\n')

    def test_linux_uses_apt(self):
        result, calls = self.run_step('Linux')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('apt-get install -y ripgrep silversearcher-ag fzf universal-ctags', calls)
        self.assertNotIn('brew', calls)


if __name__ == '__main__':
    unittest.main(verbosity=2)
