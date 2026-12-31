#!/usr/bin/env bash
# OmniPass 统一验证入口（质量门禁）：
#   敏感信息扫描 → 静态分析 → 串行测试
#
# 注意：flutter analyze 在含中文的路径下会因 LSP 消息解析崩溃（已复现），
# 因此分析一律使用 dart analyze；flutter test 不受影响。
set -euo pipefail
# Linux test processes can inherit 0022 and create a 0755 transfer stage.
# Restrict new files at creation time, before Flutter or any test starts.
umask 077
cd "$(dirname "$0")/.."

fail=0
record_failure() {
  # Preserve the first failing tool's real status; validation failures use 1.
  if [ "$fail" -eq 0 ]; then fail="$1"; fi
}

# Never create gate logs in the repository, even if TMPDIR was misconfigured.
work=$(python3 - "$PWD" "${TMPDIR:-/tmp}" <<'PY'
import pathlib, sys, tempfile
root, base = (pathlib.Path(value).resolve() for value in sys.argv[1:])
if base == root or root in base.parents:
    raise SystemExit("TMPDIR must be outside the repository")
print(tempfile.mkdtemp(prefix="omnipass-verify-", dir=base))
PY
)
trap 'rm -rf "$work"' EXIT

# Check before other tools can copy source lines to CI output.
echo "========== 敏感信息扫描 =========="
if [ ! -f tool/source_guard.py ]; then
  echo "❌ 缺少源码扫描器" >&2
  exit 127
fi
if python3 -B tool/source_guard.py >"$work/guard" 2>"$work/guard-errors"; then
  echo "✅ 源码扫描通过"
else
  status=$?
  # Only diagnostics in the scanner's path:line [rule] format may be shown.
  if [ "$status" -eq 1 ]; then
    python3 - "$work/guard" <<'END'
import re, sys
with open(sys.argv[1]) as lines:
    for line in lines:
        if re.fullmatch(r'"[^"]+":[0-9]+ \[[a-z-]+\]\n?', line):
            print(line, end="")
END
  fi
  echo "❌ 源码扫描失败，请检查文件、暂存区及扫描工具" >&2
  exit "$status"
fi

show_logs() {
  cat "$work/$1.stdout"
  cat "$work/$1.stderr" >&2
}

echo "========== 1. 静态分析 (dart analyze lib test) =========="
analysis_rc=0
if dart analyze lib test >"$work/analysis.stdout" 2>"$work/analysis.stderr"; then
  :
else
  analysis_rc=$?
fi
show_logs analysis
echo "dart analyze exit code: $analysis_rc"
if python3 - "$work/analysis.stdout" "$work/analysis.stderr" "$analysis_rc" <<'PY'
import pathlib, re, sys
out, err = (pathlib.Path(p).read_text() for p in sys.argv[1:3])
rc = int(sys.argv[3])
lines = [line.strip() for line in out.splitlines() if line.strip()]
valid = False
infos = []
if not err.strip() and lines and re.fullmatch(r"Analyzing .+\.\.\.", lines[0]):
    body = lines[1:]
    if body == ["No issues found!"]:
        valid = rc == 0
    elif len(body) >= 2:
        summary = re.fullmatch(r"(\d+) issues? found\.", body[-1])
        info_line = r"info - (?:.+:\d+:\d+ - .+|.+ - .+:\d+:\d+) - [\w-]+"
        infos = [line for line in body[:-1] if re.fullmatch(info_line, line)]
        valid = (summary is not None and int(summary[1]) == len(infos)
                 and len(infos) == len(body) - 1 and rc in (0, 1, 2))
if not valid:
    raise SystemExit("❌ 静态分析失败或输出无法识别（fail closed）")
print(f"✅ 0 error / 0 warning / {len(infos)} info")
PY
then
  :
else
  if [ "$analysis_rc" -ne 0 ]; then record_failure "$analysis_rc"; else record_failure 1; fi
fi

echo ""
# widget 测试共享全局 MethodChannel mock，并发跑会互相污染（同一断言单跑通过、
# 并发失败）。门禁固定串行，宁可慢也不接受假绿。
echo "========== 2. 全部测试 (flutter test --no-pub --concurrency=1 --exclude-tags golden) =========="
test_rc=0
if flutter --no-version-check test --no-pub --reporter json --concurrency=1 --exclude-tags golden >"$work/tests.stdout" 2>"$work/tests.stderr"; then
  :
else
  test_rc=$?
fi
show_logs tests
echo "flutter test exit code: $test_rc"
if python3 - "$work/tests.stdout" <<'PY'
import json, pathlib, sys

# test_core's JSON protocol has no counters on `done`: derive them from
# unique testDone events, excluding hidden suite-loading/setup pseudo-tests.
started, completed = {}, set()
counts = dict(passed=0, failed=0, skipped=0)
protocol_started = False
done = None
try:
    for raw in pathlib.Path(sys.argv[1]).read_text().splitlines():
        if not raw.strip():
            continue
        event = json.loads(raw)
        if not isinstance(event, dict) or done is not None:
            raise ValueError("invalid event or output after done")
        kind = event.get("type")
        if kind == "start":
            if protocol_started or started or event.get("protocolVersion") != "0.1.1":
                raise ValueError("invalid/duplicate protocol start")
            protocol_started = True
            continue
        if not protocol_started:
            raise ValueError("missing protocol start")
        if kind == "testStart":
            test = event["test"]
            ident = test["id"]
            if type(ident) is not int or ident in started:
                raise ValueError("invalid/duplicate test id")
            started[ident] = test
        elif kind == "testDone":
            ident = event["testID"]
            if type(ident) is not int or ident not in started or ident in completed:
                raise ValueError("unknown/duplicate completion")
            if type(event.get("hidden")) is not bool or type(event.get("skipped")) is not bool:
                raise ValueError("missing completion flags")
            completed.add(ident)
            skipped = event["skipped"] or started[ident].get("metadata", {}).get("skip", False)
            if skipped:
                counts["skipped"] += 1
            elif event.get("result") != "success":
                counts["failed"] += 1
            elif not event["hidden"]:
                counts["passed"] += 1
        elif kind == "done":
            done = event
        elif kind == "error":
            raise ValueError("test runner error event")
        elif kind not in ("suite", "group", "allSuites", "print", "debug"):
            raise ValueError("unrecognized reporter event")
    print("test counts: " + " ".join(f"{key}={value}" for key, value in counts.items()))
    if done is None or done.get("success") is not True:
        raise ValueError("missing/unsuccessful done event")
    if set(started) != completed or counts["passed"] < 1 or counts["failed"] or counts["skipped"]:
        raise ValueError("incomplete, zero, failed or skipped tests")
    # Check counters too if a runner supplies them (not required by 0.1.1).
    for key, value in counts.items():
        if key in done and (type(done[key]) is not int or done[key] != value):
            raise ValueError("completion count mismatch")
except (ValueError, KeyError, TypeError, AttributeError, OSError) as error:
    raise SystemExit(f"❌ 测试报告无法确认全部完成: {error}")
PY
then
  if [ "$test_rc" -eq 0 ]; then echo "✅ 全部测试通过（无跳过）"; else record_failure "$test_rc"; fi
else
  if [ "$test_rc" -ne 0 ]; then record_failure "$test_rc"; else record_failure 1; fi
fi

echo ""
if [ ! -f "lib/database/app_database.g.dart" ]; then
  echo "❌ drift 生成物缺失：请先运行 dart run build_runner build"
  record_failure 1
fi
if [ "$fail" -eq 0 ]; then
  echo "🎉 验证全部通过"
else
  echo "⚠️ 验证未通过"
  exit "$fail"
fi
