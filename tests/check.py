#!/usr/bin/env python3
"""macOS checks; PF and launchd are never modified by these tests."""
import os
import pathlib
import plistlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def bash(code, **kwargs):
    return subprocess.run(['/bin/bash', '-c', code], cwd=ROOT, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, **kwargs)


class PackageTests(unittest.TestCase):
    def test_syntax(self):
        for file in [ROOT / 'service.command', ROOT / 'build.sh', *ROOT.glob('lib/*.sh')]:
            result = subprocess.run(['/bin/bash', '-n', str(file)], capture_output=True)
            self.assertEqual(result.returncode, 0, (file, result.stderr))

    def test_all_profiles_and_filters(self):
        result = subprocess.run([str(ROOT / 'service.command'), '--check'], capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

    def test_no_shell_config_injection(self):
        for args in ['6 none 0', '1 invalid 0', '1 none 2', "'$(touch /bad)' none 0"]:
            result = bash('. lib/core.sh; validate_settings ' + args)
            self.assertNotEqual(result.returncode, 0)

    def test_launchd_plist(self):
        data = bash('. lib/core.sh; render_plist 3 loaded 1', check=True).stdout
        doc = plistlib.loads(data.encode())
        self.assertTrue(doc['RunAtLoad'])
        self.assertEqual(doc['ProgramArguments'][-3:], ['3', 'loaded', '1'])
        self.assertFalse(doc.get('KeepAlive', False))
        self.assertEqual(doc['ProgramArguments'][0], '/bin/bash')

    def test_pf_both_port_modes(self):
        for high in (0, 1):
            rules = bash(f'. lib/core.sh; render_pf {high}', check=True).stdout
            self.assertIn('user { >root }', rules)
            self.assertIn('to !<local4>', rules)
            self.assertIn('to !<local6>', rules)
            self.assertNotIn('proto udp', rules)
            self.assertEqual('1024:65535' in rules, bool(high))
            with tempfile.NamedTemporaryFile(mode='w') as f:
                f.write(rules)
                f.flush()
                result = subprocess.run(['/sbin/pfctl', '-n', '-a', 'com.apple/zapretmac', '-f', f.name], capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_paths_with_spaces_and_unicode(self):
        with tempfile.TemporaryDirectory(prefix='zapret пробел ') as tmp:
            target = pathlib.Path(tmp)
            shutil.copytree(ROOT / 'lists', target / 'lists')
            env = dict(os.environ, TEST_ROOT=tmp)
            result = bash('. lib/core.sh; build_args "$TEST_ROOT" 3 loaded 1; bin/tpws --dry-run "${TPWS_ARGS[@]}"', env=env)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_daemon_cleanup_after_engine_exit(self):
        # Transform a private fixture only; production scripts keep absolute system paths.
        with tempfile.TemporaryDirectory() as tmp:
            base = pathlib.Path(tmp)
            (base / 'lib').mkdir()
            (base / 'bin').mkdir()
            shutil.copy(ROOT / 'lib/core.sh', base / 'lib/core.sh')
            trace = base / 'trace'
            pf = base / 'pfctl'
            pf.write_text('''#!/bin/bash
echo "$*" >> "$TRACE"
case "$1" in
  -sn) echo 'rdr-anchor "com.apple/*" all';;
  -sr) echo 'anchor "com.apple/*" all';;
  -E) echo 'Token : 12345';;
esac
''')
            lsof = base / 'lsof'
            lsof.write_text('#!/bin/bash\n[ "$1" = -a ]\n')
            engine = base / 'bin/tpws'
            engine.write_text('#!/bin/bash\n[ "$1" != --dry-run ] || exit 0\nsleep 1\nexit 7\n')
            for f in (pf, lsof, engine):
                f.chmod(0o755)
            code = (ROOT / 'lib/daemon.sh').read_text()
            code = code.replace('[ "$EUID" = 0 ]', 'true')
            code = code.replace('/sbin/pfctl', str(pf)).replace('/usr/sbin/lsof', str(lsof))
            code = code.replace('/var/run/zapretmac.XXXXXX', str(base / 'rules.XXXXXX'))
            (base / 'lib/daemon.sh').write_text(code)
            env = dict(os.environ, TRACE=str(trace))
            result = subprocess.run(['/bin/bash', str(base / 'lib/daemon.sh'), '1', 'none', '0'],
                                    capture_output=True, timeout=10, env=env)
            self.assertEqual(result.returncode, 7, result.stderr)
            calls = trace.read_text().splitlines()
            self.assertTrue(any('-f ' in c and c.startswith('-a ') for c in calls))
            self.assertIn('-a com.apple/zapretmac -F all', calls)
            self.assertEqual(calls[-1], '-X 12345')
            self.assertEqual(list(base.glob('rules.*')), [])
            self.assertFalse(any(c in ('-d', '-F all') for c in calls))

    def test_list_updates_and_rejected_download(self):
        for invalid in (False, True):
            with self.subTest(invalid=invalid), tempfile.TemporaryDirectory() as tmp:
                base = pathlib.Path(tmp)
                shutil.copytree(ROOT / 'lists', base / 'lists')
                shutil.copytree(ROOT / 'bin', base / 'bin')
                (base / 'lists/list-general-user.txt').write_text('example.org\n')
                original = {p.name: p.read_bytes() for p in (base / 'lists').glob('*.txt')}
                curl = base / 'curl'
                curl.write_text('''#!/bin/bash
while [ "$#" -gt 0 ]; do
  case "$1" in
    https:*) url=$1;;
    -o) shift; output=$1;;
  esac
  shift
done
if [ "$INVALID" = 1 ] && [[ "$url" = *list-google.txt ]]; then
  echo '<html>upstream failure</html>' > "$output"
elif [[ "$url" = *ipset* ]]; then
  echo '203.0.113.1/32' > "$output"
else
  echo 'example.org' > "$output"
fi
''')
                curl.chmod(0o755)
                tools = base / 'tools.sh'
                tools.write_text((ROOT / 'lib/tools.sh').read_text().replace('/usr/bin/curl', str(curl)))
                env = dict(os.environ, TEST_ROOT=tmp, INVALID=str(int(invalid)))
                result = bash('. lib/core.sh; . "$TEST_ROOT/tools.sh"; ROOT="$TEST_ROOT"; update_lists', env=env)
                self.assertEqual(result.returncode == 0, not invalid, result.stderr + result.stdout)
                if invalid:
                    self.assertEqual({p.name: p.read_bytes() for p in (base / 'lists').glob('*.txt')}, original)
                else:
                    self.assertEqual((base / 'lists/list-general-user.txt').read_text(), 'example.org\n')
                    self.assertEqual((base / 'lists/list-google.txt.previous').read_bytes(), original['list-google.txt'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
