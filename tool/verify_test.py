#!/usr/bin/env python3
"""Fault-injection tests of a copied gate, never Flutter/product acceptance.

Run: python3 tool/verify_test.py [-v] [GateTests.test_name ...]
Only fixture tools are reachable; each shell process has a 15s deadline.
Temporary fixtures/logs stay under TMPDIR, outside the source repository.
"""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest


SOURCE = Path(__file__).resolve().with_name("verify.sh")
REPO = SOURCE.parent.parent


def successful_events():
    return [
        {"type": "start", "protocolVersion": "0.1.1"},
        {"type": "suite", "suite": {"id": 0, "platform": "vm", "path": "test/fixture_test.dart"}},
        {"type": "testStart", "test": {"id": 1, "name": "fixture", "suiteID": 0, "metadata": {"skip": False}}},
        {"type": "testDone", "testID": 1, "result": "success", "skipped": False, "hidden": False},
        {"type": "print", "testID": 1, "message": "All tests passed"},
        {"type": "done", "success": True, "passed": 1, "failed": 0, "skipped": 0},
    ]


class GateTests(unittest.TestCase):
    def setUp(self):
        base = Path(os.environ.get("TMPDIR", tempfile.gettempdir())).resolve()
        if base == REPO or REPO in base.parents:
            self.fail("TMPDIR must be outside the repository")
        self.scratch = Path(tempfile.mkdtemp(prefix="verify-gate-test-", dir=base))
        self.addCleanup(shutil.rmtree, self.scratch)
        self.root = self.scratch / "fixture"
        (self.root / "tool").mkdir(parents=True)
        shutil.copy2(SOURCE, self.root / "tool/verify.sh")
        shutil.copy2(SOURCE.with_name("source_guard.py"), self.root / "tool/source_guard.py")
        (self.root / "lib/database").mkdir(parents=True)
        (self.root / "test").mkdir()
        (self.root / "lib/database/app_database.g.dart").write_text("// fixture ORM\n")
        (self.root / "lib/example.dart").write_text("// fixture\n")
        self.bin = self.scratch / "bin"
        self.bin.mkdir()
        # Whitelist utilities, not the host PATH: no real Flutter/Dart/native tool.
        for name in ("dirname", "tail", "head", "grep", "cat", "mktemp", "rm", "mkdir", "tee"):
            found = shutil.which(name)
            if found:
                (self.bin / name).symlink_to(found)
        (self.bin / "python3").symlink_to(sys.executable)
        self.config = {
            "dart": {"stdout": "Analyzing lib, test...\nNo issues found!\n", "rc": 0},
            "flutter": {"stdout": "\n".join(map(json.dumps, successful_events())) + "\n", "rc": 0},
        }
        stub = "#!" + sys.executable + "\n" + '''import json, os, pathlib, sys
name = pathlib.Path(sys.argv[0]).name
cfg = json.loads(pathlib.Path(os.environ['GATE_FIXTURE_CONFIG']).read_text())[name]
if 'probe_dir' in cfg:
    probe = pathlib.Path(cfg['probe_dir'])
    probe.mkdir(mode=0o777)
    (probe / 'file').touch(mode=0o666)
with open(os.environ['GATE_FIXTURE_CALLS'], 'a') as f:
    f.write(json.dumps([name] + sys.argv[1:]) + '\\n')
sys.stdout.write(cfg.get('stdout', ''))
sys.stderr.write(cfg.get('stderr', ''))
sys.exit(cfg.get('rc', 0))
'''
        for name in ("dart", "flutter"):
            path = self.bin / name
            path.write_text(stub)
            path.chmod(0o755)
        self.calls = self.scratch / "calls.jsonl"

    def run_gate(self, tmpdir=None, *, umask=-1):
        config_path = self.scratch / "config.json"
        config_path.write_text(json.dumps(self.config))
        env = {"PATH": str(self.bin), "HOME": str(self.scratch), "TMPDIR": str(tmpdir or self.scratch),
               "GATE_FIXTURE_CONFIG": str(config_path), "GATE_FIXTURE_CALLS": str(self.calls),
               "VERIFY_TEST_CHILD": "1", "LC_ALL": "C", "LANG": "C"}
        process = subprocess.Popen(["/bin/bash", str(self.root / "tool/verify.sh")],
                                   cwd=self.root, env=env, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True, start_new_session=True,
                                   umask=umask)
        try:
            stdout, stderr = process.communicate(timeout=15)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            stdout, stderr = process.communicate()
            self.fail("gate exceeded 15s deadline\n" + stdout + stderr)
        # Optional explicit evidence destination, never write logs into the repo.
        evidence = os.environ.get("VERIFY_TEST_EVIDENCE_DIR")
        if evidence:
            dest = Path(evidence).resolve()
            if dest == REPO or REPO in dest.parents:
                self.fail("evidence directory must be outside repository")
            dest.mkdir(parents=True, exist_ok=True)
            prefix = dest / self.id().split(".")[-1]
            prefix.with_suffix(".stdout.log").write_text(stdout)
            prefix.with_suffix(".stderr.log").write_text(stderr)
            prefix.with_suffix(".json").write_text(json.dumps({"rc": process.returncode, "fixture": self.config}, indent=2))
        return subprocess.CompletedProcess(process.args, process.returncode, stdout, stderr)

    def assert_rejected(self, result, rc=None):
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("🎉 验证全部通过", result.stdout)
        if rc is not None:
            self.assertEqual(result.returncode, rc, result.stdout + result.stderr)

    def test_valid_baseline(self):
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_flutter_creates_private_scratch_even_with_permissive_parent(self):
        for mask in (0o022, 0o000, 0o077):
            with self.subTest(parent_mask=oct(mask)):
                probe = self.scratch / f"stage-{mask:o}"
                self.config["flutter"]["probe_dir"] = str(probe)
                result = self.run_gate(umask=mask)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(probe.stat().st_mode & 0o777, 0o700)
                self.assertEqual((probe / "file").stat().st_mode & 0o777, 0o600)

    def test_analyzer_crash_preserves_rc(self):
        self.config["dart"] = {"stdout": "Analyzing lib, test...\n", "stderr": "analysis server crashed\n", "rc": 255}
        result = self.run_gate()
        self.assert_rejected(result, 255)
        self.assertIn("analysis server crashed", result.stdout + result.stderr)

    def test_analyzer_missing_command(self):
        (self.bin / "dart").unlink()
        self.assert_rejected(self.run_gate(), 127)

    def test_analyzer_empty_output(self):
        self.config["dart"] = {"stdout": "", "rc": 0}
        self.assert_rejected(self.run_gate())

    def test_analyzer_unrecognized_output(self):
        self.config["dart"] = {"stdout": "analysis protocol broke\n", "rc": 0}
        self.assert_rejected(self.run_gate())

    def test_analyzer_info_only(self):
        self.config["dart"] = {"stdout": "Analyzing lib, test...\n\n   info - fixture lint - lib/example.dart:1:1 - fixture_lint\n\n1 issue found.\n", "rc": 1}
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_analyzer_warning(self):
        self.config["dart"] = {"stdout": "Analyzing lib, test...\nwarning - fixture - lib/example.dart:1:1 - fixture\n1 issue found.\n", "rc": 2}
        self.assert_rejected(self.run_gate(), 2)

    def test_analyzer_explicit_scope(self):
        self.run_gate()
        calls = [json.loads(line) for line in self.calls.read_text().splitlines()]
        self.assertIn(["dart", "analyze", "lib", "test"], calls)

    def flutter_events(self, events):
        self.config["flutter"]["stdout"] = "\n".join(map(json.dumps, events)) + "\n"

    def test_machine_report_disables_flutter_update_banner(self):
        self.run_gate()
        calls = [json.loads(line) for line in self.calls.read_text().splitlines()]
        flutter = [call for call in calls if call[0] == "flutter"]
        self.assertEqual(len(flutter), 1)
        self.assertEqual(flutter[0][1:3], ["--no-version-check", "test"])

    def test_flutter_real_reporter_done_without_counters(self):
        events = successful_events()
        events[-1] = {"type": "done", "success": True}
        self.flutter_events(events)
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_flutter_failure_preserves_rc_and_full_output(self):
        self.config["flutter"] = {"stdout": "first diagnostic\n" + "middle\n" * 40 + "All tests passed\n",
                                  "stderr": "flutter stderr sentinel\n", "rc": 42}
        result = self.run_gate()
        self.assert_rejected(result, 42)
        self.assertIn("first diagnostic", result.stdout)
        self.assertIn("flutter stderr sentinel", result.stderr)

    def test_flutter_success_text_is_not_completion(self):
        self.config["flutter"] = {"stdout": "All tests passed\n", "rc": 0}
        self.assert_rejected(self.run_gate())

    def test_flutter_missing_command(self):
        (self.bin / "flutter").unlink()
        self.assert_rejected(self.run_gate(), 127)

    def test_flutter_missing_done(self):
        self.flutter_events(successful_events()[:-1])
        self.assert_rejected(self.run_gate())

    def test_flutter_false_done(self):
        events = successful_events()
        events[-1]["success"] = False
        self.flutter_events(events)
        self.assert_rejected(self.run_gate())

    def test_flutter_duplicate_done(self):
        events = successful_events()
        self.flutter_events(events + [events[-1]])
        self.assert_rejected(self.run_gate())

    def test_flutter_count_mismatch(self):
        events = successful_events()
        events[-1]["passed"] = 9
        self.flutter_events(events)
        self.assert_rejected(self.run_gate())

    def test_flutter_skipped_test_is_not_completed(self):
        events = successful_events()
        events[3]["skipped"] = True
        events[-1].update(passed=0, skipped=1)
        self.flutter_events(events)
        self.assert_rejected(self.run_gate())

    def test_flutter_zero_tests_is_not_completion(self):
        self.flutter_events([{"type": "start", "protocolVersion": "0.1.1"},
                             {"type": "print", "message": "All tests passed"},
                             {"type": "done", "success": True}])
        self.assert_rejected(self.run_gate())

    def test_flutter_failed_test_overrides_done(self):
        events = successful_events()
        events[3]["result"] = "failure"
        self.flutter_events(events)
        self.assert_rejected(self.run_gate())

    def test_flutter_duplicate_completion(self):
        events = successful_events()
        self.flutter_events(events[:4] + [events[3]] + events[4:])
        self.assert_rejected(self.run_gate())

    def test_flutter_incomplete_started_test(self):
        events = successful_events()
        events.insert(4, {"type": "testStart", "test": {"id": 2, "name": "unfinished", "metadata": {"skip": False}}})
        self.flutter_events(events)
        self.assert_rejected(self.run_gate())

    def test_flutter_hidden_loader_not_a_product_test(self):
        events = successful_events()
        events[3]["hidden"] = True
        self.flutter_events(events)
        self.assert_rejected(self.run_gate())

    def test_flutter_error_event(self):
        events = successful_events()
        events.insert(4, {"type": "error", "testID": 1, "error": "load failed"})
        self.flutter_events(events)
        self.assert_rejected(self.run_gate())

    def test_flutter_non_json_prefix(self):
        self.config["flutter"]["stdout"] = "unexpected protocol output\n" + self.config["flutter"]["stdout"]
        self.assert_rejected(self.run_gate())

    def test_flutter_no_pub_and_json_reporter(self):
        self.run_gate()
        calls = [json.loads(line) for line in self.calls.read_text().splitlines()]
        self.assertIn(
            ["flutter", "--no-version-check", "test", "--no-pub", "--reporter", "json",
             "--concurrency=1", "--exclude-tags", "golden"],
            calls,
        )
        self.assertFalse(any("pub" in args and "get" in args for args in calls))

    def test_orm_missing_blocks_gate(self):
        (self.root / "lib/database/app_database.g.dart").unlink()
        self.assert_rejected(self.run_gate())

    def test_orm_directory_is_not_generated_file(self):
        path = self.root / "lib/database/app_database.g.dart"
        path.unlink()
        path.mkdir()
        self.assert_rejected(self.run_gate())

    def test_secret_scan_read_error_blocks_gate(self):
        # Unsafe links must not be followed, even outside lib/.
        (self.root / "test/link").symlink_to(self.scratch)
        self.assert_rejected(self.run_gate(), 2)

    def test_secret_scan_partial_output_read_error_blocks_gate(self):
        guard = self.root / "tool/source_guard.py"
        guard.write_text("import sys\nprint('unsafe marker')\nprint('unsafe marker', file=sys.stderr)\nsys.exit(2)\n")
        result = self.run_gate()
        self.assert_rejected(result, 2)
        self.assertNotIn("unsafe marker", result.stdout + result.stderr)

    def test_secret_filter_error_blocks_gate(self):
        (self.root / "tool/source_guard.py").write_text("raise RuntimeError('hidden')\n")
        result = self.run_gate()
        self.assert_rejected(result)
        self.assertNotIn("hidden", result.stdout + result.stderr)

    def test_secret_scan_missing_lib_blocks_gate(self):
        shutil.rmtree(self.root / "lib")
        result = self.run_gate()
        self.assert_rejected(result)
        self.assertNotIn("✅ 未发现硬编码敏感信息", result.stdout)

    def test_secret_scan_detects_assignment(self):
        (self.root / "lib/example.dart").write_text("final api_key = 'fixture-not-a-credential';\n")
        self.assert_rejected(self.run_gate())

    def test_secret_scan_ui_literal_exclusion(self):
        (self.root / "lib/example.dart").write_text('final hintText = "password = \'example\'";\n')
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_private_contact_and_home_are_redacted(self):
        example = self.root / 'lib/example.dart'
        for text in ('user-fixture' + '@example.invalid', '/' + 'Users/private-fixture/files'):
            example.write_text(text)
            result = self.run_gate()
            self.assert_rejected(result, 1)
            self.assertNotIn(text, result.stdout + result.stderr)
            self.assertIn('contact-or-home-path', result.stdout)

    def test_public_docs_include_contact_checks(self):
        docs = self.root / 'docs'
        docs.mkdir()
        text = 'user-fixture' + '@example.invalid'
        (docs / 'policy.md').write_text(text)
        result = subprocess.run([sys.executable, '-B', str(self.root / 'tool/source_guard.py'), '--public'],
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 1)
        self.assertNotIn(text, result.stdout + result.stderr)
        self.assertIn('docs/policy.md', result.stdout)

    def test_secret_scan_includes_tests_and_configuration(self):
        marker = 'OMNI_AUDIT_ONLY_SYNTHETIC'
        for path, data in [
            ('test/example_test.dart', "final password" + f" = '{marker}';"),
            ('tool/config.json', json.dumps({'token': marker})),
            ('settings.yml', 'api_key: ' + marker),
            ('omnipass_20261230.json', '{}'),
            ('omnipass_20261230.csv', 'example'),
            ('omnipass.db.restore-old', 'example'),
        ]:
            with self.subTest(path=path):
                sample = self.root / path
                sample.write_text(data)
                result = self.run_gate()
                self.assert_rejected(result, 1)
                self.assertIn(json.dumps(path) + ':', result.stdout)
                self.assertNotIn(marker, result.stdout + result.stderr)
                sample.unlink()

    def test_secret_blocks_gate_before_test_or_analyzer_output(self):
        self.config["dart"] = {"stdout": "sensitive diagnostics", "rc": 255}
        (self.root / "lib/example.dart").write_text("final password = 'fixture-not-a-credential';\n")
        result = self.run_gate()
        self.assert_rejected(result, 1)
        self.assertNotIn("fixture-not-a-credential", result.stdout + result.stderr)
        self.assertFalse(self.calls.exists())

    def test_analyzer_location_first_info_format(self):
        self.config["dart"] = {"stdout": "Analyzing lib, test...\n\n   info - lib/example.dart:1:1 - Fixture lint. - fixture_lint\n\n1 issue found.\n", "rc": 0}
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_flutter_valid_report_cannot_mask_nonzero_rc(self):
        self.config["flutter"]["rc"] = 23
        self.assert_rejected(self.run_gate(), 23)

    def test_flutter_loader_plus_visible_test_counts(self):
        events = successful_events()
        events[2:2] = [
            {"type": "testStart", "test": {"id": 9, "name": "loading suite", "metadata": {"skip": False}}},
            {"type": "testDone", "testID": 9, "result": "success", "skipped": False, "hidden": True},
        ]
        self.flutter_events(events)
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("test counts: passed=1 failed=0 skipped=0", result.stdout)

    def test_flutter_metadata_skip_is_not_completion(self):
        events = successful_events()
        events[2]["test"]["metadata"]["skip"] = True
        self.flutter_events(events)
        self.assert_rejected(self.run_gate())

    def test_secret_scan_missing_command_blocks_gate(self):
        (self.root / "tool/source_guard.py").unlink()
        self.assert_rejected(self.run_gate(), 127)

    def test_gate_rejects_repository_tmpdir(self):
        result = self.run_gate(tmpdir=self.root)
        self.assert_rejected(result)
        self.assertIn("TMPDIR must be outside the repository", result.stderr)
        self.assertFalse(list(self.root.glob("omnipass-verify-*")))

    def test_gate_does_not_pollute_fixture_repository(self):
        before = {str(path.relative_to(self.root)) for path in self.root.rglob("*")}
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        after = {str(path.relative_to(self.root)) for path in self.root.rglob("*")}
        self.assertEqual(before, after)
        self.assertFalse(list(self.scratch.glob("omnipass-verify-*")))

    def test_harness_recursion_guard(self):
        env = dict(os.environ, VERIFY_TEST_CHILD="1", TMPDIR=str(self.scratch), HOME=str(self.scratch))
        result = subprocess.run([sys.executable, str(Path(__file__).resolve())],
                                cwd=self.scratch, env=env, capture_output=True, text=True, timeout=5)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("refusing recursive gate test invocation", result.stderr)


if __name__ == "__main__":
    if os.environ.get("VERIFY_TEST_CHILD"):
        raise SystemExit("refusing recursive gate test invocation")
    unittest.main(verbosity=2)
