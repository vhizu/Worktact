"""Check the failure classifier without invoking Xcode or reading a real result bundle."""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import re
import runpy
import sys
from unittest.mock import patch


def exercise(bundle, result, nodes=None):
    def reply(argv):
        return json.dumps(result if argv[4] == "summary" else {"testNodes": nodes or []}).encode()

    output = StringIO()
    arguments = ["scripts/test-summary.py", "out/" + bundle + ".xcresult"]
    with patch.object(sys, "argv", arguments), patch("subprocess.check_output", side_effect=reply), redirect_stdout(output):
        try:
            runpy.run_path(arguments[0])
        except SystemExit as failure:
            status = failure.code if isinstance(failure.code, int) else 1
        else:
            status = 0
    assert "untrusted-line" not in output.getvalue()
    if nodes and result.get("failedTests") == 2 and len(result.get("testFailures", [])) == 2:
        assert "Test failure: testWorkspaceWorkflow" in output.getvalue()
        assert "Assertion location: WorkspaceUITests.swift:12" in output.getvalue()
        assert "UnknownTests" not in output.getvalue()
        assert "swift:99999" not in output.getvalue()
    return status


def count(folder, pattern):
    return sum(len(re.findall(pattern, f.read_text(encoding="utf-8"), re.M)) for f in Path(folder).rglob("*.swift"))


units = count("Tests", r"^\s*@Test\b")
ui = count("UITests", r"^\s*func test\w+\s*\(")
assert units > 0 and ui > 0
names = sorted(name for f in Path("UITests").rglob("*.swift")
               for name in re.findall(r"^\s*func (test\w+)\s*\(", f.read_text(encoding="utf-8"), re.M))
assert len(set(names)) == ui and ui > 1
leaves = [dict(nodeType="Test Case", nodeIdentifier="Suite/" + name + "()", result="Passed")
          for name in names]
leaves[0] = dict(nodeType="Test Case", name=names[0], result="Passed")
ordinary = sorted(name for f in Path("Tests").rglob("*.swift")
                  for name in re.findall(r"^\s*@Test\b.*?\bfunc\s+(\w+)\s*\(",
                                         f.read_text(encoding="utf-8"), re.M | re.S))
assert len(set(ordinary)) == units
unit_nodes = [dict(nodeType="Test Case", name=name + "()", nodeIdentifier="Suite/" + name + "()", result="Passed")
              for name in ordinary]
unit_nodes[0]["name"] = ordinary[0] + "(_:)"
unit_nodes[0]["children"] = [dict(nodeType="Test Case Run", result="Passed", name="untrusted-line")]
ax = dict(testName="WorktactUITests-Runner (555) encountered an error",
          failureText="untrusted-line Timed out waiting for AX loaded notification")
for bundle, before in [("Compact", 0), ("Tests", units)]:
    expected = before + ui
    ok = dict(result="Passed", passedTests=expected, failedTests=0, skippedTests=0)
    cases = (unit_nodes if before else []) + leaves
    valid = [dict(nodeType="Test Suite", children=list(reversed(cases)))]
    assert exercise(bundle, ok, valid) == 0
    if before:
        for invalid in [leaves, [unit_nodes[0]] * units + leaves, cases[1:] + [cases[1]],
                        [dict(cases[0], children=[dict(nodeType="Test Case Run", result="Failed")])] + cases[1:]]:
            assert exercise(bundle, ok, invalid) == 1
    for invalid in [[], cases[:-1], cases[:-1] + [cases[-2]], cases * 2,
                    cases + [dict(nodeType="Test Case", name="untrusted-line", result="Failed")],
                    cases[:-1] + [dict(cases[-1], result="Failed")],
                    cases[:-1] + [dict(cases[-1], name=names[0])]]:
        assert exercise(bundle, ok, invalid) == 1
    assert exercise(bundle, {**ok, "testFailures": [ax]}, valid) == 1
    for key in ok:
        assert exercise(bundle, {k: v for k, v in ok.items() if k != key}, valid) == 1
    for diff in [dict(passedTests=expected-1), dict(skippedTests=1), dict(result="Failed"),
                 dict(passedTests=0), dict(failedTests=1)]:
        assert exercise(bundle, {**ok, **diff}, valid) == 1
    init = dict(result="Failed", passedTests=before, failedTests=1, skippedTests=0, testFailures=[ax])
    assert exercise(bundle, init) == 75
    untrusted = "untrusted-line/sample/test"
    fail = dict(testName=untrusted, failureText="UnknownTests.swift:34 WorkspaceUITests.swift:99999")
    safe = dict(testName="testWorkspaceWorkflow()", failureText="WorkspaceUITests.swift:12")
    node = dict(result="Failed", nodeType="Test Case", name=untrusted)
    assert exercise(bundle, {**init, "failedTests": 2, "testFailures": [fail, safe]}, [node]) == 1
    for diff in [dict(passedTests=before-1), dict(passedTests=before+1), dict(skippedTests=1),
                 dict(failedTests=2), dict(result="Passed"), dict(testFailures=[ax, ax]),
                 dict(testFailures=[{**ax, "testName": "testCases"}]),
                 dict(testFailures=[{**ax, "failureText": "Timed out"}])]:
        assert exercise(bundle, {**init, **diff}) == 1
monitor = runpy.run_path("scripts/test-progress.py")["monitor"]
progress = StringIO()
with redirect_stdout(progress):
    monitor([
        b"Test Case '-[WorktactUITests.FinanceUITests testFinanceNightTrialAndUnpaidBreakDoNotPost]' started.\n",
        b"Test Case '-[WorktactUITests.FinanceUITests testUnlisted]' started.\n",
        b"Worktact step FinanceUITests.swift:19\n",
        b"Worktact step FinanceUITests.swift:19\n",
        b"Worktact step WorkspaceUITests.swift:9999\n",
        b"Worktact step WorkspaceUITests.swift:22 untrusted-line\n",
        b"untrusted-line/WorkspaceUITests.swift:38: error: untrusted-line\n",
        b"untrusted-line/ForeignFile.swift:38: error: \xff\n",
        b"Test Case '-[WorktactUITests.FinanceUITests testFinanceNightTrialAndUnpaidBreakDoNotPost]' failed (45.5 seconds).\n",
        b"Test case 'WorkspaceUITests.testWorkspaceWorkflow()' passed on 'untrusted-line' (89.7 seconds)\n",
        b"Test case 'WorkspaceUITests.testUnlisted()' passed on 'untrusted-line' (0.1 seconds)\n"
    ])
assert progress.getvalue().splitlines() == [
    "UI testFinanceNightTrialAndUnpaidBreakDoNotPost started",
    "Step FinanceUITests.swift:19",
    "Issue WorkspaceUITests.swift:38",
    "UI testFinanceNightTrialAndUnpaidBreakDoNotPost failed",
    "UI testWorkspaceWorkflow passed"
]


def check_shutdown():
    from subprocess import CompletedProcess
    from uuid import UUID
    stop = runpy.run_path("scripts/stop-simulator.py")["stop"]
    identifier = str(UUID(int=1))
    target = {"udid": identifier, "state": "Shutdown"}
    other = {"udid": "untrusted-line", "state": "Shutdown"}
    success = CompletedProcess([], 0)
    failed = CompletedProcess([], 149, stderr=b"untrusted-line")
    with patch("subprocess.run", return_value=success) as run:
        for invalid in ("", "all", "booted", "--help"):
            assert stop(invalid) != 0
        run.assert_not_called()
        assert stop(identifier) == 0
        run.assert_called_once_with(["xcrun", "simctl", "shutdown", identifier], capture_output=True)
    for items, passed in [([other, target], True), ([other], False), ([target, target], False),
                          ([{**target, "state": "Booted"}, other], False), ([{}], False)]:
        listing = CompletedProcess([], 0, stdout=json.dumps(dict(devices=dict(runtime=items))).encode())
        output = StringIO()
        with patch("subprocess.run", side_effect=[failed, listing]), redirect_stdout(output):
            assert (stop(identifier) == 0) == passed
        assert "untrusted-line" not in output.getvalue() and identifier not in output.getvalue()
    for reply in [failed, CompletedProcess([], 0, stdout=b"invalid")]:
        with patch("subprocess.run", side_effect=[failed, reply]):
            assert stop(identifier) != 0


check_shutdown()
print("Synthetic test count, redaction and runner retry checks passed")
