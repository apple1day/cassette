#!/usr/bin/env python3
"""Portable signing-refresh regressions; no Apple account, CMS, or real cache access.

Run with: python3 scripts/test-refresh-cassette-signing.py
The embedded helper is tested unchanged. Shell integration tests redirect its
literal $HOME references to a task-specific fixture variable, and replace only
Apple/system discovery commands with mocks. Receipt tests use both a CLI
contract stub and the unchanged shared recorder, with fixture signing assets.
The actual HOME is never changed; receipt output uses a temporary directory.
"""

import datetime as dt
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "refresh-cassette-signing.sh"
TEAM = "TESTTEAM01"
BUNDLE = "com.example.cassette"
DEVICE = "00008030-001131E41108802E"
CACHE_DIRS = (
    "Library/Developer/Xcode/UserData/Provisioning Profiles",
    "Library/MobileDevice/Provisioning Profiles",
)

# A single mock executable is symlinked under each command name. Profiles are
# deliberately plain fixture plists: this tests cache handling, not Apple's CMS.
MOCK_TOOLS = r'''
import json
import os
from pathlib import Path
import plistlib
import signal
import sys

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
config = json.loads(Path(os.environ['CASSETTE_TEST_CONFIG']).read_text())
state = Path(config['state'])
if tool == 'security':
    sys.stdout.buffer.write(Path(args[args.index('-i') + 1]).read_bytes())
elif tool == 'uname':
    print('Darwin')
elif tool == 'pgrep':
    sys.exit(1)
elif tool == 'codesign':
    if config.get('failure') == 'verify':
        sys.exit(1)
    if '--extract-certificates' in args:
        Path('codesign0').write_bytes(b'Fixture signer certificate')
elif tool == 'openssl':
    print('notAfter=' + config['signer_not_after'])
elif tool == 'xcrun':
    if args[:1] == ['--find']:
        print('/fixture/devicectl')
    elif args[:2] == ['xcdevice', 'list']:
        print(json.dumps([{'name': 'Fixture phone', 'identifier': config['device'],
                           'platform': 'com.apple.platform.iphoneos',
                           'available': True, 'simulator': False}]))
    elif args[:4] == ['devicectl', 'device', 'install', 'app']:
        (state / 'install-attempted').write_text('yes')
        if config.get('failure') == 'install':
            sys.exit(1)
        (state / 'installed').write_text('yes')
        print('Fixture app installed')
    else:
        raise RuntimeError('Unexpected xcrun arguments: ' + repr(args))
elif tool == 'xcodebuild':
    if args == ['-version']:
        print('Xcode 26.1\nBuild version 17B55')
        sys.exit(0)
    scheme = args[args.index('-scheme') + 1]
    derived = Path(args[args.index('-derivedDataPath') + 1])
    output = derived / 'Build' / 'Products' / 'Debug-iphoneos'
    product = scheme + '.app'
    if '-showBuildSettings' in args:
        print(json.dumps([{'target': scheme, 'buildSettings': {
            'PRODUCT_BUNDLE_IDENTIFIER': config['bundle'],
            'DEVELOPMENT_TEAM': config['team'], 'CODE_SIGN_STYLE': 'Automatic',
            'FULL_PRODUCT_NAME': product, 'TARGET_BUILD_DIR': str(output)}}]))
        sys.exit(0)
    if not {'clean', 'build', '-allowProvisioningUpdates'}.issubset(args):
        raise RuntimeError('Unexpected build arguments: ' + repr(args))
    (state / 'build-observed.json').write_text(json.dumps({
        'scheme': scheme, 'args': args,
        'cached': {p: Path(p).exists() for p in config['originals']}}))
    if config.get('failure') == 'build':
        print('Injected build failure', file=sys.stderr)
        sys.exit(65)
    if config.get('failure') in ('term', 'int'):
        signum = signal.SIGTERM if config['failure'] == 'term' else signal.SIGINT
        os.kill(os.getppid(), signum)
        sys.exit(128 + signum)
    app = output / product
    components = [(app, config['bundle'], config['new_main'])]
    if scheme != 'CassettePersonal':
        components.append((app / 'PlugIns' / 'Widget.appex',
                           config['bundle'] + '.widgets', config['new_widget']))
    for index, (component, bundle, source) in enumerate(components):
        component.mkdir(parents=True, exist_ok=True)
        (component / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': bundle}))
        profile = Path(source).read_bytes()
        (component / 'embedded.mobileprovision').write_bytes(profile)
        cache = Path(config['profile_root']) / config['cache_dirs'][index]
        cache.mkdir(parents=True, exist_ok=True)
        (cache / ('renewed-%s.mobileprovision' % index)).write_bytes(profile)
    print('Fixture build succeeded')
else:
    raise RuntimeError('Unexpected mock tool: ' + tool)
'''


# Exercise the hook's timing, argument quoting, and nonfatal error handling.
# Deliberately do not duplicate profile parsing or the shared receipt schema.
MOCK_RECEIPT = r'''
import argparse
import json
import os
from pathlib import Path
import sys

parser = argparse.ArgumentParser()
parser.add_argument('command', choices=['record'])
for option in ('app-key', 'app', 'device', 'bundle-id'):
    parser.add_argument('--' + option, required=True)
args = parser.parse_args()
config = json.loads(Path(os.environ['CASSETTE_TEST_CONFIG']).read_text())
state = Path(config['state'])
(state / 'receipt-attempted').write_text('yes')
if not (state / 'installed').exists():
    sys.exit('Receipt hook ran before installation succeeded')
if config.get('failure') == 'receipt':
    sys.exit('Injected receipt write failure')
directory = Path(os.environ['SIGNING_MONITOR_DIR'])
directory.mkdir(parents=True, exist_ok=True)
(directory / 'cassette.json').write_text(json.dumps(vars(args)))
'''


class SigningRefreshTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="cassette-signing-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.profile_root = self.root / "profile root"
        self.backup = self.root / "backup"
        self.app = self.root / "old app" / "Cassette.app"
        self.state = self.root / "state"
        self.mock_bin = self.root / "mock-bin"
        self.monitor = self.root / "monitor with spaces"
        self.receipt = self.monitor / "cassette.json"
        for directory in (self.profile_root, self.backup, self.state, self.mock_bin):
            directory.mkdir(parents=True)
        self.expires = dt.datetime.now(dt.timezone.utc).replace(tzinfo=None, microsecond=0) + dt.timedelta(days=3)
        self.originals = []
        self.config = {
            "state": str(self.state), "profile_root": str(self.profile_root),
            "device": DEVICE, "team": TEAM, "bundle": BUNDLE,
            "cache_dirs": CACHE_DIRS, "originals": self.originals,
            "signer_not_after": (self.expires + dt.timedelta(days=365)).strftime("%b %d %H:%M:%S %Y GMT"),
        }
        self.config_path = self.root / "mock-config.json"
        self.write_config()
        mock = self.mock_bin / "mock.py"
        mock.write_text("#!" + sys.executable + "\n" + MOCK_TOOLS)
        mock.chmod(0o700)
        for name in ("security", "uname", "pgrep", "codesign", "xcrun", "xcodebuild", "openssl"):
            (self.mock_bin / name).symlink_to(mock)
        self.env = dict(os.environ)
        self.env.update({
            "PATH": str(self.mock_bin) + os.pathsep + os.environ.get("PATH", ""),
            "CASSETTE_TEST_CONFIG": str(self.config_path),
            "CASSETTE_TEST_PROFILE_ROOT": str(self.profile_root),
            "SIGNING_MONITOR_DIR": str(self.monitor),
        })
        text = SCRIPT.read_text()
        helper = re.search(r'cat > "\$cassette_tmp/helper\.py" <<\x27PY\x27\n(.*?)\nPY\n', text, re.S)
        self.assertIsNotNone(helper, "Could not locate the actual embedded Python helper")
        self.helper = self.root / "helper.py"
        self.helper.write_text(helper.group(1))
        self.shell = self.root / "refresh.sh"
        self.shell.write_text(text.replace("$HOME", "$CASSETTE_TEST_PROFILE_ROOT"))

    def write_config(self):
        self.config_path.write_text(json.dumps(self.config))

    def profile(self, bundle=BUNDLE, team=TEAM, expires=None, uuid="old-profile"):
        return {
            "UUID": uuid, "TeamIdentifier": [team], "ProvisionedDevices": [DEVICE],
            "CreationDate": self.expires - dt.timedelta(days=4),
            "ExpirationDate": expires or self.expires,
            "Entitlements": {"application-identifier": team + "." + bundle},
            "DeveloperCertificates": [b"Fixture signer certificate"],
        }

    def cached(self, name, folder=0, **kwargs):
        path = self.profile_root / CACHE_DIRS[folder] / (name + ".mobileprovision")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(plistlib.dumps(self.profile(**kwargs)))
        self.originals.append(str(path))
        self.write_config()
        return path

    def invoke_helper(self, mode, *args, scheme="Cassette", wrapper=None):
        command = [sys.executable]
        if wrapper:
            command += ["-c", wrapper]
        command += [str(self.helper), scheme, mode, *map(str, args)]
        return subprocess.run(command, env=self.env, text=True, capture_output=True, timeout=15)

    def invoke_backup(self, force=False, scheme="Cassette", wrapper=None):
        return self.invoke_helper("backup", self.profile_root, self.backup,
                                  BUNDLE, TEAM, DEVICE, self.app, int(force),
                                  scheme=scheme, wrapper=wrapper)

    def assert_success(self, process):
        self.assertEqual(process.returncode, 0, process.stdout + process.stderr)

    def write_component(self, directory, bundle=BUNDLE, **kwargs):
        directory.mkdir(parents=True, exist_ok=True)
        (directory / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle}))
        (directory / "embedded.mobileprovision").write_bytes(plistlib.dumps(self.profile(bundle=bundle, **kwargs)))

    def prepare_shell(self, failure=None, extended=False):
        recorder = self.root / "scripts" / "signing_receipt.py"
        recorder.parent.mkdir(parents=True, exist_ok=True)
        recorder.write_text(MOCK_RECEIPT)
        self.monitor.mkdir(parents=True, exist_ok=True)
        self.receipt.write_text(json.dumps({"previous": True}))
        project_root = self.root / "project with spaces"
        project = project_root / "Cassette.xcodeproj"
        schemes = project / "xcshareddata" / "xcschemes"
        schemes.mkdir(parents=True, exist_ok=True)
        (project / "project.pbxproj").write_text("// Fixture; xcodebuild is mocked.\n")
        for scheme in ("Cassette", "CassettePersonal"):
            (schemes / (scheme + ".xcscheme")).write_text("<Scheme/>\n")
        main = self.cached("old-main")
        widget = self.cached("old-widget", folder=1, bundle=BUNDLE + ".widgets")
        expires = self.expires + dt.timedelta(days=4) if extended else self.expires
        for key, bundle in (("new_main", BUNDLE), ("new_widget", BUNDLE + ".widgets")):
            path = self.root / (key + ".plist")
            path.write_bytes(plistlib.dumps(self.profile(bundle=bundle, expires=expires, uuid=key)))
            self.config[key] = str(path)
        self.config["failure"] = failure
        self.write_config()
        return project_root, main, widget

    def invoke_shell(self, *args):
        return subprocess.run(["bash", str(self.shell), *map(str, args)],
                              env=self.env, text=True, capture_output=True, timeout=20)

    def assert_receipt_unchanged(self):
        self.assertEqual(json.loads(self.receipt.read_text()), {"previous": True})

    def assert_receipt_recorded(self, scheme="Cassette"):
        expected_app = self.profile_root / "Library/Developer/Xcode/DerivedData" / (
            scheme + "-SignRefresh") / "Build/Products/Debug-iphoneos" / (scheme + ".app")
        self.assertEqual(json.loads(self.receipt.read_text()), {
            "command": "record", "app_key": "cassette", "app": str(expected_app),
            "device": DEVICE, "bundle_id": BUNDLE,
        })

    def use_shared_recorder(self):
        (self.root / "scripts" / "signing_receipt.py").write_bytes(
            (SCRIPT.parent / "scripts" / "signing_receipt.py").read_bytes())

    def test_normal_mode_preserves_originals_in_both_caches(self):
        paths = [self.cached("main"), self.cached("widget", folder=1, bundle=BUNDLE + ".widgets")]
        contents = {path: path.read_bytes() for path in paths}
        self.assert_success(self.invoke_backup())
        manifest = json.loads((self.backup / "profile-manifest.json").read_text())
        self.assertEqual(len(manifest), 2)
        for record in manifest:
            self.assertFalse(record.get("remove_requested", False))
            path = Path(record["original"])
            self.assertEqual(path.read_bytes(), contents[path])
            self.assertEqual(Path(record["backup"]).read_bytes(), contents[path])

    def test_force_only_removes_matching_explicit_profiles(self):
        removed = [self.cached("main"), self.cached("widget", folder=1, bundle=BUNDLE + ".widgets")]
        kept = [self.cached("other-app", bundle="com.example.other"),
                self.cached("other-team", team="OTHERTEAM1"),
                self.cached("prefix-lookalike", bundle=BUNDLE + "2"),
                self.cached("wildcard", bundle="com.example.*"),
                self.cached("child-wildcard", bundle=BUNDLE + ".*")]
        link = self.profile_root / CACHE_DIRS[0] / "symlink.mobileprovision"
        target = self.root / "linked-profile"
        target.write_bytes(plistlib.dumps(self.profile()))
        link.symlink_to(target)
        kept.append(link)
        self.assert_success(self.invoke_backup(force=True))
        self.assertTrue(all(not p.exists() for p in removed))
        self.assertTrue(all(p.exists() for p in kept))
        self.assertTrue(link.is_symlink())
        manifest = json.loads((self.backup / "profile-manifest.json").read_text())
        self.assertEqual({r["original"] for r in manifest}, {str(p) for p in removed})
        self.assertTrue(all(r["remove_requested"] for r in manifest))
        self.assertTrue(all(Path(r["backup"]).is_file() for r in manifest))

    def test_personal_force_keeps_widget_profiles(self):
        main = self.cached("main")
        widget = self.cached("widget", bundle=BUNDLE + ".widgets")
        self.assert_success(self.invoke_backup(force=True, scheme="CassettePersonal"))
        self.assertFalse(main.exists())
        self.assertTrue(widget.exists())

    def test_restore_recovers_missing_originals_and_keeps_backups(self):
        main = self.cached("main")
        original = main.read_bytes()
        self.assert_success(self.invoke_backup(force=True))
        self.assert_success(self.invoke_helper("restore", self.backup))
        self.assertEqual(main.read_bytes(), original)
        manifest = json.loads((self.backup / "profile-manifest.json").read_text())
        self.assertEqual(Path(manifest[0]["backup"]).read_bytes(), original)

    def test_restore_never_overwrites_recreated_profile_or_dangling_symlink(self):
        main = self.cached("main")
        widget = self.cached("widget", folder=1, bundle=BUNDLE + ".widgets")
        self.assert_success(self.invoke_backup(force=True))
        recreated = plistlib.dumps(self.profile(uuid="newer-profile"))
        main.write_bytes(recreated)
        missing_target = self.root / "must-not-be-created"
        widget.symlink_to(missing_target)
        self.assert_success(self.invoke_helper("restore", self.backup))
        self.assertEqual(main.read_bytes(), recreated)
        self.assertTrue(widget.is_symlink())
        self.assertFalse(missing_target.exists())

    def test_restore_ignores_normal_backups(self):
        main = self.cached("main")
        self.assert_success(self.invoke_backup())
        main.unlink()
        self.assert_success(self.invoke_helper("restore", self.backup))
        self.assertFalse(main.exists())

    def test_restore_continues_after_one_missing_backup(self):
        main = self.cached("main")
        widget = self.cached("widget", folder=1, bundle=BUNDLE + ".widgets")
        widget_bytes = widget.read_bytes()
        self.assert_success(self.invoke_backup(force=True))
        manifest = json.loads((self.backup / "profile-manifest.json").read_text())
        Path(next(r["backup"] for r in manifest if r["original"] == str(main))).unlink()
        restored = self.invoke_helper("restore", self.backup)
        self.assertNotEqual(restored.returncode, 0)
        self.assertFalse(main.exists())
        self.assertEqual(widget.read_bytes(), widget_bytes)
        self.assertIn("恢复失败", restored.stderr)

    def test_failed_second_copy_can_restore_first_without_losing_second(self):
        paths = [self.cached("a-main"), self.cached("b-widget", bundle=BUNDLE + ".widgets")]
        originals = {path: path.read_bytes() for path in paths}
        wrapper = """
import runpy, shutil, sys
real_copy = shutil.copy2
count = 0
def fail_second(*args, **kwargs):
    global count
    count += 1
    if count == 2:
        raise OSError('Injected second-copy failure')
    return real_copy(*args, **kwargs)
shutil.copy2 = fail_second
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name='__main__')
"""
        result = self.invoke_backup(force=True, wrapper=wrapper)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Injected second-copy failure", result.stderr)
        self.assertFalse(paths[0].exists())
        self.assertEqual(paths[1].read_bytes(), originals[paths[1]])
        self.assert_success(self.invoke_helper("restore", self.backup))
        for path in paths:
            self.assertEqual(path.read_bytes(), originals[path])

    def test_new_uuid_with_same_expiry_is_not_reported_as_renewed(self):
        self.cached("main")
        self.assert_success(self.invoke_backup(force=True, scheme="CassettePersonal"))
        self.write_component(self.app, uuid="different-uuid")
        self.assert_success(self.invoke_helper("verify", self.app, BUNDLE, TEAM, DEVICE,
                                               self.backup, scheme="CassettePersonal"))
        result = json.loads((self.backup / "signing-result.json").read_text())
        self.assertIs(result["extended"], False)
        reported = self.invoke_helper("result", self.backup, scheme="CassettePersonal")
        self.assertEqual(reported.returncode, 2, reported.stdout + reported.stderr)

    def test_widget_earliest_expiry_controls_renewal_result(self):
        self.cached("main", expires=self.expires + dt.timedelta(days=1))
        self.cached("widget", bundle=BUNDLE + ".widgets")
        self.assert_success(self.invoke_backup(force=True))
        self.write_component(self.app, expires=self.expires + dt.timedelta(days=4))
        self.write_component(self.app / "PlugIns" / "Widget.appex", bundle=BUNDLE + ".widgets")
        self.assert_success(self.invoke_helper("verify", self.app, BUNDLE, TEAM, DEVICE, self.backup))
        result = json.loads((self.backup / "signing-result.json").read_text())
        self.assertIs(result["extended"], False)

    def test_cli_help_supports_both_option_orders(self):
        for options in (("--force-renew", "--personal"), ("--personal", "--force-renew")):
            with self.subTest(options=options):
                result = self.invoke_shell(*options, "--help")
                self.assert_success(result)
                self.assertIn("--force-renew", result.stdout)

    def test_cli_rejects_unknown_option_without_touching_profiles(self):
        main = self.cached("main")
        original = main.read_bytes()
        result = self.invoke_shell("--force-renwe")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--force-renwe", result.stderr)
        self.assertEqual(main.read_bytes(), original)
        self.assertFalse((self.state / "build-observed.json").exists())

    def test_shell_build_failure_restores_profiles(self):
        project, main, widget = self.prepare_shell(failure="build")
        originals = {p: p.read_bytes() for p in (main, widget)}
        result = self.invoke_shell("--force-renew", project, DEVICE)
        self.assertNotEqual(result.returncode, 0)
        observed = json.loads((self.state / "build-observed.json").read_text())
        self.assertTrue(all(not found for found in observed["cached"].values()))
        for path, data in originals.items():
            self.assertEqual(path.read_bytes(), data, result.stdout + result.stderr)
        self.assertFalse((self.state / "install-attempted").exists())
        self.assertFalse((self.state / "receipt-attempted").exists())
        self.assert_receipt_unchanged()

    def test_shell_partial_backup_failure_restores_already_removed_profile(self):
        project, main, widget = self.prepare_shell()
        originals = {p: p.read_bytes() for p in (main, widget)}
        shim = self.mock_bin / "python3"
        shim.write_text("#!" + sys.executable + "\n" + """
import os, runpy, shutil, sys
if len(sys.argv) > 3 and sys.argv[3] == 'backup':
    real_copy = shutil.copy2
    count = 0
    def fail_second(*args, **kwargs):
        global count
        count += 1
        if count == 2:
            raise OSError('Injected second-copy failure')
        return real_copy(*args, **kwargs)
    shutil.copy2 = fail_second
    sys.argv = sys.argv[1:]
    runpy.run_path(sys.argv[0], run_name='__main__')
else:
    os.execv(sys.executable, [sys.executable, *sys.argv[1:]])
""")
        shim.chmod(0o700)
        result = self.invoke_shell("--force-renew", project, DEVICE)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Injected second-copy failure", result.stderr)
        for path, data in originals.items():
            self.assertEqual(path.read_bytes(), data, result.stdout + result.stderr)
        self.assertFalse((self.state / "build-observed.json").exists())

    def test_shell_verify_and_install_failures_restore_profiles(self):
        for failure in ("verify", "install"):
            with self.subTest(failure=failure):
                project, main, widget = self.prepare_shell(failure=failure)
                originals = {p: p.read_bytes() for p in (main, widget)}
                result = self.invoke_shell("--force-renew", project, DEVICE)
                self.assertNotEqual(result.returncode, 0)
                for path, data in originals.items():
                    self.assertEqual(path.read_bytes(), data, result.stdout + result.stderr)
                self.assertFalse((self.state / "installed").exists())
                self.assertFalse((self.state / "receipt-attempted").exists())
                self.assert_receipt_unchanged()

    def test_shell_termination_restores_profiles(self):
        project, main, widget = self.prepare_shell(failure="term")
        originals = {p: p.read_bytes() for p in (main, widget)}
        result = self.invoke_shell("--force-renew", project, DEVICE)
        self.assertEqual(result.returncode, 143, result.stdout + result.stderr)
        for path, data in originals.items():
            self.assertEqual(path.read_bytes(), data)

    def test_shell_interrupt_restores_profiles(self):
        project, main, widget = self.prepare_shell(failure="int")
        originals = {p: p.read_bytes() for p in (main, widget)}
        result = self.invoke_shell("--force-renew", project, DEVICE)
        self.assertEqual(result.returncode, 130, result.stdout + result.stderr)
        for path, data in originals.items():
            self.assertEqual(path.read_bytes(), data)

    def test_shell_success_with_unchanged_expiry_does_not_restore_old_profiles(self):
        project, main, widget = self.prepare_shell()
        result = self.invoke_shell(project, "--force-renew", DEVICE)
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertTrue((self.state / "installed").exists())
        self.assertFalse(main.exists())
        self.assertFalse(widget.exists())
        self.assert_receipt_recorded()

    def test_shell_normal_mode_leaves_old_cache_in_place(self):
        project, main, widget = self.prepare_shell(extended=True)
        result = self.invoke_shell(project, DEVICE)
        self.assert_success(result)
        observed = json.loads((self.state / "build-observed.json").read_text())
        self.assertTrue(all(observed["cached"].values()))
        self.assertTrue(main.exists())
        self.assertTrue(widget.exists())
        self.assert_receipt_recorded()

    def test_shell_personal_force_only_removes_main(self):
        project, main, widget = self.prepare_shell(extended=True)
        result = self.invoke_shell("--force-renew", "--personal", project, DEVICE)
        self.assert_success(result)
        observed = json.loads((self.state / "build-observed.json").read_text())
        self.assertEqual(observed["scheme"], "CassettePersonal")
        self.assertFalse(observed["cached"][str(main)])
        self.assertTrue(observed["cached"][str(widget)])
        self.assertFalse(main.exists())
        self.assertTrue(widget.exists())
        self.assert_receipt_recorded(scheme="CassettePersonal")

    def test_receipt_failure_keeps_install_result_and_new_caches(self):
        for extended, expected_status in ((True, 0), (False, 2)):
            with self.subTest(extended=extended):
                project, main, widget = self.prepare_shell(failure="receipt", extended=extended)
                result = self.invoke_shell("--force-renew", project, DEVICE)
                self.assertEqual(result.returncode, expected_status, result.stdout + result.stderr)
                self.assertTrue((self.state / "installed").exists())
                self.assertTrue((self.state / "receipt-attempted").exists())
                self.assertIn("统一签名检查记录未更新", result.stderr)
                self.assertFalse(main.exists())
                self.assertFalse(widget.exists())
                self.assert_receipt_unchanged()

    def test_missing_receipt_module_warns_after_successful_install(self):
        project, main, widget = self.prepare_shell(extended=True)
        (self.root / "scripts" / "signing_receipt.py").unlink()
        result = self.invoke_shell("--force-renew", project, DEVICE)
        self.assert_success(result)
        self.assertTrue((self.state / "installed").exists())
        self.assertIn("统一签名检查记录未更新", result.stderr)
        self.assertFalse(main.exists())
        self.assertFalse(widget.exists())
        self.assert_receipt_unchanged()

    def test_shared_recorder_captures_full_and_personal_installations(self):
        for personal, extended, status in ((False, False, 2), (True, True, 0)):
            with self.subTest(personal=personal):
                project, _, _ = self.prepare_shell(extended=extended)
                self.use_shared_recorder()
                options = ["--personal"] if personal else []
                result = self.invoke_shell(*options, project, DEVICE)
                self.assertEqual(result.returncode, status, result.stdout + result.stderr)
                receipts = list(self.monitor.glob("installed-cassette-*.json"))
                self.assertEqual(len(receipts), 1, result.stdout + result.stderr)
                record = json.loads(receipts[0].read_text())
                self.assertTrue(record["install_succeeded"])
                self.assertTrue(record["complete"], record["issues"])
                self.assertFalse(record["current_device_verified"])
                self.assertEqual(record["device_id"], DEVICE)
                self.assertEqual(record["bundle_id"], BUNDLE)
                self.assertEqual(record["app_key"], "cassette")
                self.assertEqual(record["source_kind"], "install_receipt")
                expected_name = "CassettePersonal.app" if personal else "Cassette.app"
                self.assertEqual(Path(record["artifact_path"]).name, expected_name)
                self.assertEqual(len(record["components"]), 1 if personal else 2)

    def test_shared_recorder_install_failure_preserves_successful_receipt(self):
        project, _, _ = self.prepare_shell(extended=True)
        self.use_shared_recorder()
        self.assert_success(self.invoke_shell(project, DEVICE))
        receipts = {path: path.read_bytes() for path in self.monitor.glob("installed-cassette-*.json")}
        self.assertEqual(len(receipts), 1)
        project, _, _ = self.prepare_shell(failure="install")
        self.use_shared_recorder()
        result = self.invoke_shell(project, DEVICE)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual({path: path.read_bytes() for path in self.monitor.glob("installed-cassette-*.json")}, receipts)

    def test_shared_recorder_io_failure_does_not_change_install_result(self):
        project, main, widget = self.prepare_shell(extended=True)
        self.use_shared_recorder()
        blocked = self.root / "unavailable-monitor"
        blocked.write_bytes(b"Keep this existing file")
        self.env["SIGNING_MONITOR_DIR"] = str(blocked)
        result = self.invoke_shell("--force-renew", project, DEVICE)
        self.assert_success(result)
        self.assertTrue((self.state / "installed").exists())
        self.assertIn("统一签名检查记录未更新", result.stderr)
        self.assertEqual(blocked.read_bytes(), b"Keep this existing file")
        self.assertFalse(main.exists())
        self.assertFalse(widget.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
