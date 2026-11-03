"""Run with python3 -m unittest discover -s tests -v (requires Bash)."""
import os
from pathlib import Path
import subprocess
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'install-v0.2.9.sh'
SOURCE = SCRIPT.read_text(encoding='utf-8')
HELPERS = SOURCE[SOURCE.index('is_supported_ubuntu() {'):SOURCE.index('install_mode() {')]
BASH = os.environ.get('REMNANODE_TEST_BASH', 'bash')


class UbuntuSupportTests(unittest.TestCase):
    def check_os(self, distro, version):
        env = os.environ.copy()
        env.update(ID=distro, VERSION_ID=version)
        return subprocess.run([BASH, '-c', HELPERS + '\nis_supported_ubuntu\n'],
                              env=env, capture_output=True, text=True)

    def test_supported_lts_versions(self):
        for version in ('24.04', '26.04'):
            with self.subTest(version=version):
                self.assertEqual(self.check_os('ubuntu', version).returncode, 0)

    def test_other_releases_rejected(self):
        for version in ('', '22.04', '25.10', '26.10', '28.04'):
            with self.subTest(version=version):
                self.assertNotEqual(self.check_os('ubuntu', version).returncode, 0)

    def test_other_distributions_rejected(self):
        for distro in ('debian', 'linuxmint', '', 'Ubuntu'):
            with self.subTest(distro=distro):
                self.assertNotEqual(self.check_os(distro, '26.04').returncode, 0)

    def test_real_ubuntu_preflight(self):
        if os.name == 'nt' or not Path('/etc/os-release').exists():
            self.skipTest('requires Linux /etc/os-release')
        probe = subprocess.run([BASH, '-c', '. /etc/os-release\n' + HELPERS + '\nis_supported_ubuntu'],
                               capture_output=True, text=True)
        if probe.returncode:
            self.skipTest('host is not a supported Ubuntu release')
        result = subprocess.run([BASH, '-c', 'set -e\nfail() { exit 7; }\n' + HELPERS +
                                 '\nrequire_supported_ubuntu\necho preflight-ok'],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('preflight-ok', result.stdout)

    def test_install_preflight_precedes_secret_prompt(self):
        install = SOURCE[SOURCE.index('install_mode() {'):SOURCE.index('check_panel_connection() {')]
        self.assertLess(install.index('require_supported_ubuntu'), install.index('read -r -s'))
        resume = SOURCE[SOURCE.index('resume_mode() {'):SOURCE.index('mark() {')]
        self.assertIn('require_supported_ubuntu', resume)
        self.assertNotIn("== '24.04'", resume)


if __name__ == '__main__':
    unittest.main()