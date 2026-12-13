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
    ripgrep and fzf from source exceeds the dependency step's time limit."""

    def setUp(self):
        self.text = (ROOT / '.github/workflows/ci.yml').read_text()

    def matrix_entry(self, name):
        match = re.search(r'^ {10}- name: ' + re.escape(name) + r'\n((?: {12}.*\n|\s*\n)+)',
                          self.text, re.MULTILINE)
        self.assertIsNotNone(match, name)
        return match.group(1)

    def test_every_platform_stays_in_the_matrix(self):
        for name in ('Ubuntu x86-64', 'macOS ARM64', 'macOS Intel'):
            self.matrix_entry(name)

    def test_macos_intel_uses_prebuilt_tools(self):
        self.assertRegex(self.matrix_entry('macOS Intel'), r'prebuilt: true')
        for name in ('Ubuntu x86-64', 'macOS ARM64'):
            self.assertNotIn('prebuilt', self.matrix_entry(name))

    def test_prebuilt_tools_are_pinned_and_verified(self):
        branch = self.text.split('elif [[ -n "$PREBUILT" ]]; then', 1)[1].split('          else\n', 1)[0]
        self.assertRegex(branch, r'brew install the_silver_searcher universal-ctags\n')
        self.assertNotRegex(branch, r'brew install[^\n]*\b(ripgrep|fzf)\b')
        for url in (r'BurntSushi/ripgrep/releases/download/\d+\.\d+\.\d+/ripgrep-\d+\.\d+\.\d+-x86_64-apple-darwin\.tar\.gz',
                    r'junegunn/fzf/releases/download/v\d+\.\d+\.\d+/fzf-\d+\.\d+\.\d+-darwin_amd64\.tar\.gz'):
            self.assertRegex(branch, r'fetch https://github\.com/' + url + r' \\\n\s+[0-9a-f]{64}\n')
        self.assertIn("shasum -a 256 -c -", branch)


if __name__ == '__main__':
    unittest.main(verbosity=2)
