import os
import pathlib
import subprocess
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).with_name('run.sh').resolve()


class SplitAndroidCaptureTest(unittest.TestCase):
    def test_build_phase_compiles_without_booting_tools_or_framing_images(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            (root / 'package.json').write_text('{"scripts":{"screenshots":"native-capture"}}')
            (root / 'package-lock.json').write_text('{}')
            tools = root / 'tools'
            tools.mkdir()
            npm = tools / 'npm'
            npm.write_text('#!/bin/sh\nprintf "%s phase=%s\\n" "$*" "$SCREENSHOT_PHASE" >> "$CALL_LOG"\n')
            npm.chmod(0o755)
            for name in ['npx', 'curl', 'gem', 'bundle', 'magick', 'brew', 'sudo', 'git']:
                command = tools / name
                command.write_text('#!/bin/sh\necho "Unexpected tool during APK build: $0" >&2\nexit 99\n')
                command.chmod(0o755)
            log = root / 'calls'
            result = subprocess.run(['bash', str(SCRIPT)], cwd=root, env={
                **os.environ, 'PATH': str(tools) + os.pathsep + os.environ['PATH'],
                'CALL_LOG': str(log), 'SCREENSHOT_PHASE': 'build',
                'SCREENSHOT_PLATFORM': 'android', 'STORE_SCREENSHOTS_FORCE': 'true',
            }, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(log.read_text().splitlines(), ['ci phase=build', 'run screenshots phase=build'])
            self.assertFalse((root / '.bundle-frameit').exists())

    def test_split_phases_do_not_silently_change_ios_capture(self):
        result = subprocess.run(['bash', str(SCRIPT)], env={
            **os.environ, 'SCREENSHOT_PHASE': 'build', 'SCREENSHOT_PLATFORM': 'ios',
        }, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('SCREENSHOT_PLATFORM=android', result.stderr)


if __name__ == '__main__':
    unittest.main()
