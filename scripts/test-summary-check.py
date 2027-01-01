"""Check the failure classifier without invoking Xcode or reading a real result bundle."""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys
from unittest.mock import patch


# Each static failure category in the live progress stream must also be
# available in the sanitized xcresult summary.
diagnostics = set(re.findall(r"'(check-[a-z-]+)'", Path("scripts/test-progress.py").read_text(encoding="utf-8")))
assert "check-option-reachable" in diagnostics


def exercise(bundle, result, nodes=None, group=None, expected_tags=None, lifecycle=None):
    def reply(argv, *, stderr):
        assert stderr == subprocess.DEVNULL
        return json.dumps(result if argv[4] == "summary" else {"testNodes": nodes or []}).encode()

    output = StringIO()
    arguments = ["scripts/test-summary.py", "out/" + bundle + ".xcresult"]
    if group is not None:
        arguments.append(group)
    with patch.object(sys, "argv", arguments), patch("subprocess.check_output", side_effect=reply), redirect_stdout(output):
        try:
            runpy.run_path(arguments[0])
        except SystemExit as failure:
            status = failure.code if isinstance(failure.code, int) else 1
        else:
            status = 0
    assert "untrusted-line" not in output.getvalue()
    if lifecycle is not None:
        assert re.findall(r"^Failure type: (app-[a-z-]+)$", output.getvalue(), re.M) == lifecycle
    if expected_tags is not None:
        assert re.findall(r"^Failure type: (check-[a-z-]+)$", output.getvalue(), re.M) == expected_tags
    if nodes and result.get("failedTests") == 2 and len(result.get("testFailures", [])) == 2:
        assert "Test failure: testWorkspaceWorkflow" in output.getvalue()
        assert "Assertion location: WorkspaceUITests.swift:12" in output.getvalue()
        assert "UnknownTests" not in output.getvalue()
        assert "swift:99999" not in output.getvalue()
        reported = set(re.findall(r"^Failure type: (check-[a-z-]+)$", output.getvalue(), re.M))
        assert diagnostics <= reported
    return status


for fault in [OSError("untrusted-line"), subprocess.CalledProcessError(1, "untrusted-line"),
              b"untrusted-line", b'["untrusted-line"]']:
    captured = StringIO()
    with patch.object(sys, "argv", ["scripts/test-summary.py", "out/Tests.xcresult"]), \
            patch("subprocess.check_output", side_effect=[fault]) as read, redirect_stdout(captured):
        try:
            runpy.run_path(sys.argv[0])
        except SystemExit as error:
            assert error.code in ("Cannot read test report", "Malformed test report")
        else:
            raise AssertionError("Unreadable test report accepted")
        assert read.call_args.kwargs["stderr"] == subprocess.DEVNULL
        assert captured.getvalue() == ""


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
    for diagnostic in ["check-terminated", "check-foreground",
                       "check-report-dismiss", "check-report-dismissed", "check-resume", "check-resumed",
                       "check-report-missing", "check-report-ambiguous", "check-module-tab", "check-module-title",
                       "check-module-shell", "check-profile", "check-report-bar", "check-sample-empty",
                       "check-profile-ready", "check-keyboard-action", "check-ready-b", "check-work-active"]:
        failure = dict(testName="testWorkspaceWorkflow", failureText="untrusted-line (" + diagnostic + ").")
        failed = dict(result="Failed", passedTests=expected - 1, failedTests=1, skippedTests=0, testFailures=[failure])
        assert exercise(bundle, failed, valid, expected_tags=[diagnostic]) == 1
        failure["failureText"] = "untrusted-line prefix-" + diagnostic + " " + diagnostic + "-unknown"
        assert exercise(bundle, failed, valid, expected_tags=[]) == 1
    grouped = [dict(nodeType="UI test bundle", children=leaves)]
    if before:
        grouped.append(dict(nodeType="Unit test bundle", children=unit_nodes))
    assert exercise(bundle, ok, grouped) == 0
    assert exercise(bundle, ok, [dict(nodeType="Unit test bundle", children=cases)]) == 1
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
    monitor = runpy.run_path("scripts/test-progress.py")["monitor"]
    for phrase, label in [
        ("Failed to launch", "app-launch"), ("did NOT launch", "app-launch"),
        ("Failed to terminate", "app-termination"), ("Failed to get PID", "app-process"),
        ("Failed to establish a connection", "app-connection"), ("Application crashed", "app-crash"),
        ("prefix-Failed to launch", None), ("Failed to launch-unknown", None),
        ("Failed to terminateLater", None), ("check-foreground-unknown", None),
        ("check-terminated", "termination-wait"), ("check-foreground", "foreground-wait"),
    ]:
        message = "ModuleScenarios.swift:12: error: " + phrase + " untrusted-line"
        captured = StringIO()
        with redirect_stdout(captured):
            monitor([message.encode()])
        expected_lines = ["Issue ModuleScenarios.swift:12"]
        if label:
            expected_lines.append("UI diagnostic " + label)
        assert captured.getvalue().splitlines() == expected_lines
        failed_case = dict(testName="testWorkspaceWorkflow", failureText=message)
        tags = [label] if label and label.startswith("app-") else []
        assert exercise(bundle, {**init, "testFailures": [failed_case]}, lifecycle=tags) == 1
    untrusted = "untrusted-line/sample/test"
    fail = dict(testName=untrusted, failureText="UnknownTests.swift:34 WorkspaceUITests.swift:99999")
    safe = dict(testName="testWorkspaceWorkflow()", failureText="WorkspaceUITests.swift:12 untrusted-line " + " ".join(sorted(diagnostics)))
    node = dict(result="Failed", nodeType="Test Case", name=untrusted)
    assert exercise(bundle, {**init, "failedTests": 2, "testFailures": [fail, safe]}, [node]) == 1
    for diff in [dict(passedTests=before-1), dict(passedTests=before+1), dict(skippedTests=1),
                 dict(failedTests=2), dict(result="Passed"), dict(testFailures=[ax, ax]),
                 dict(testFailures=[{**ax, "testName": "testCases"}]),
                 dict(testFailures=[{**ax, "failureText": "Timed out"}])]:
        assert exercise(bundle, {**init, **diff}) == 1
plan = runpy.run_path("scripts/ui-plan.py")
assigned = []
for group in plan["CLASSES"]:
    selected = plan["methods"](group)
    assigned.extend(selected)
    subset = [leaf for name, leaf in zip(names, leaves) if name in selected]
    extra = next(leaf for name, leaf in zip(names, leaves) if name not in selected)
    for bundle, base in [("Compact", []), ("Tests", unit_nodes)]:
        cases = base + subset
        ok = dict(result="Passed", passedTests=len(cases), failedTests=0, skippedTests=0)
        assert exercise(bundle, ok, cases, group) == 0
        assert exercise(bundle, ok, cases[:-1] + [extra], group) == 1
        assert exercise(bundle, ok, cases[:-1], group) == 1
        # A singleton cannot replace its last leaf with a different duplicate.
        # Also prove rejection with the count matching an extra duplicate.
        if len(cases) > 1:
            assert exercise(bundle, ok, cases[:-1] + [cases[0]], group) == 1
        duplicate = cases + [cases[-1]]
        assert exercise(bundle, {**ok, "passedTests": len(duplicate)}, duplicate, group) == 1
        assert exercise(bundle, {**ok, "skippedTests": 1}, cases, group) == 1
assert sorted(assigned) == names


def check_matrix():
    validate = runpy.run_path("scripts/verify-matrix.py")["validate"]
    groups = list(plan["CLASSES"])
    runs = [str(100 + i) for i in range(len(groups))]
    data = {}
    for i, group in enumerate(groups):
        route = "runs/" + runs[i]
        data[route] = dict(id=int(runs[i]), run_number=i + len(groups), head_sha="sample", head_branch="main",
                           event="workflow_dispatch", path=".github/workflows/ios.yml", conclusion="success")
        items = ["Worktact-unsigned", "Synthetic-UI-Tests", "Synthetic-UI-Compact"]
        data[route + "/artifacts"] = dict(artifacts=[dict(name=item, expired=False, size_in_bytes=1) for item in items])
        jobs = ["device", "simulator (Tests)", "simulator (Compact)"]
        data[route + "/jobs"] = dict(jobs=[dict(id=i * 10 + j, name=job, head_sha="sample", run_id=int(runs[i]),
                                              conclusion="success") for j, job in enumerate(jobs)])
        selected = plan["methods"](group)
        total = len(selected)
        n = len(plan["SCREENS"][group])
        for j, size in enumerate(["Tests", "Compact"], 1):
            count = total + (units if size == "Tests" else 0)
            log = [f"UI group {group}", f"Verified unique test methods: {count}",
                   f"Verified unique UI methods: {total}", f"{size} synthetic screens: {n} of {n}"]
            log.extend("UI " + method + " passed" for method in selected)
            data[f"jobs/{i * 10 + j}/logs"] = "\n".join("00Z " + s for s in log)

    def fetch(path, raw=False):
        return data[path]

    assert validate("sample", runs, fetch) == (units, ui, 224)
    guide = Path("docs/SIMULATOR_MATRIX.md").read_text(encoding="utf-8")
    rows = [line for line in guide.splitlines() if re.match(r"^\| [0-9]+ \|", line)]
    expected = [
        f"| {i} | {group} | {len(plan['methods'](group))} | {len(plan['SCREENS'][group])} |"
        for i, group in enumerate(groups)
    ]
    assert rows == expected, "Update the group table in the simulator guide"
    assert f"Require {units} distinct ordinary methods, all {ui} UI methods on each size" in guide
    assert f"all {sum(len(items) for items in plan['SCREENS'].values())} named images per size" in guide
    for bad in [runs[1:], runs + runs[:1], runs[:-1] + runs[:1]]:
        try:
            validate("sample", bad, fetch)
        except ValueError:
            continue
        raise AssertionError("Accepted invalid batch")
    for key, wrong in [("runs/100", dict(data["runs/100"], head_sha="different")),
                       ("runs/100", dict(data["runs/100"], run_number=data["runs/101"]["run_number"])),
                       ("runs/100", dict(data["runs/100"], conclusion="failure")),
                       ("runs/100/jobs", dict(jobs=[])), ("runs/100/artifacts", dict(artifacts=[])),
                       ("jobs/1/logs", ""), ("jobs/2/logs", data["jobs/2/logs"] + "\nUI testUnknown passed")]:
        with patch.dict(data, {key: wrong}):
            try:
                validate("sample", runs, fetch)
            except ValueError:
                continue
            raise AssertionError("Accepted invalid evidence")
    for i, run in enumerate(runs):
        route = "runs/" + run
        for j, other in enumerate(runs):
            if i == j:
                continue
            duplicate = data["runs/" + other]["run_number"] + len(groups)
            with patch.dict(data, {route: dict(data[route], run_number=duplicate)}):
                try:
                    validate("sample", runs, fetch)
                except ValueError:
                    continue
                raise AssertionError("Accepted two distinct runs from the same UI group")


check_matrix()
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
        b"untrusted-line/FoundationUITests.swift:32: error: Failed to type untrusted-line\n",
        b"untrusted-line/WorkspaceUITests.swift:31: error: XCTAssertTrue failed - check-keyboard-action untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:32: error: XCTAssertTrue failed - check-rule-enabled untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:33: error: XCTAssertTrue failed - check-rule-state untrusted-line\n",
        b"untrusted-line/WorkspaceUITests.swift:34: error: XCTAssertTrue failed - check-preview-control untrusted-line\n",
        b"untrusted-line/WorkspaceUITests.swift:35: error: XCTAssertTrue failed - check-preview-present untrusted-line\n",
        b"untrusted-line/WorkspaceUITests.swift:36: error: XCTAssertTrue failed - check-preview-reachable untrusted-line\n",
        b"untrusted-line/WorkspaceFieldUITests.swift:37: error: XCTAssertEqual failed - check-picker-owner untrusted-line\n",
        b"untrusted-line/WorkspaceFieldUITests.swift:38: error: XCTAssertEqual failed - check-picker-selected untrusted-line\n",
        b"untrusted-line/WorkspaceFieldUITests.swift:39: error: XCTAssertTrue failed - check-option-enabled untrusted-line\n",
        b"untrusted-line/WorkspaceFieldUITests.swift:40: error: XCTAssertTrue failed - check-offset-owner untrusted-line\n",
        b"untrusted-line/WorkspaceFieldUITests.swift:41: error: XCTAssertTrue failed - check-offset-value untrusted-line\n",
        b"untrusted-line/WorkspaceFieldUITests.swift:42: error: XCTAssertTrue failed - check-offset-visible untrusted-line\n",
        b"untrusted-line/WorkspaceFieldUITests.swift:43: error: XCTAssertTrue failed - check-option-present untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:44: error: check-target-height check-reveal untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:45: error: check-target-width check-reveal untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:46: error: check-row-covered check-reveal untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:47: error: check-row-missing check-reveal untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:48: error: check-row-snapshot check-reveal untrusted-line\n",
        b"untrusted-line/WorkspaceUITests.swift:49: error: check-switch-state check-reveal untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:50: error: check-option-reachable untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:51: error: check-report-dismissed\n",
        b"untrusted-line/FinanceUITests.swift:52: error: check-report-dismiss\n",
        b"untrusted-line/FinanceUITests.swift:53: error: check-report-dismiss-unknown\n",
        b"untrusted-line/FinanceUITests.swift:54: error: check-report-missing\n",
        b"untrusted-line/FinanceUITests.swift:55: error: check-report-ambiguous\n",
        b"Worktact step ModuleScenarios.swift:61\n",
        b"Worktact step ModuleScenarios.swift:62 untrusted-line\n",
        b"Worktact step ModuleScenarios.swift:9999\n",
        b"untrusted-line/ModuleScenarios.swift:62: error: check-module-tab\n",
        b"untrusted-line/ModuleScenarios.swift:63: error: check-module-title\n",
        b"untrusted-line/ModuleScenarios.swift:64: error: check-module-shell untrusted-line\n",
        b"untrusted-line/ModuleScenarios.swift:65: error: check-profile untrusted-line\n",
        b"untrusted-line/ModuleScenarios.swift:66: error: check-profile-ready untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:67: error: check-report-bar untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:68: error: check-sample-empty untrusted-line\n",
        b"untrusted-line/FinanceUITests.swift:69: error: check-sample-empty-extra untrusted-line\n",
        b"untrusted-line/WorkspaceUITests.swift:9999: error: Failed to tap untrusted-line\n",
        b"untrusted-line/ForeignFile.swift:38: error: \xff\n",
        b"Test Case '-[WorktactUITests.FinanceUITests testFinanceNightTrialAndUnpaidBreakDoNotPost]' failed (45.5 seconds).\n",
        b"Test case 'WorkspaceUITests.testWorkspaceWorkflow()' passed on 'untrusted-line' (89.7 seconds)\n",
        b"Test case 'WorkspaceUITests.testUnlisted()' passed on 'untrusted-line' (0.1 seconds)\n"
    ])
assert progress.getvalue().splitlines() == [
    "UI testFinanceNightTrialAndUnpaidBreakDoNotPost started",
    "Step FinanceUITests.swift:19",
    "Issue WorkspaceUITests.swift:38",
    "Issue FoundationUITests.swift:32",
    "UI diagnostic typing",
    "Issue WorkspaceUITests.swift:31",
    "UI diagnostic keyboard-action",
    "Issue FinanceUITests.swift:32",
    "UI diagnostic rule-disabled",
    "Issue FinanceUITests.swift:33",
    "UI diagnostic rule-transition",
    "Issue WorkspaceUITests.swift:34",
    "UI diagnostic preview-control",
    "Issue WorkspaceUITests.swift:35",
    "UI diagnostic preview-missing",
    "Issue WorkspaceUITests.swift:36",
    "UI diagnostic preview-covered",
    "Issue WorkspaceFieldUITests.swift:37",
    "UI diagnostic picker-owner",
    "Issue WorkspaceFieldUITests.swift:38",
    "UI diagnostic picker-selection",
    "Issue WorkspaceFieldUITests.swift:39",
    "UI diagnostic option-disabled",
    "Issue WorkspaceFieldUITests.swift:40",
    "UI diagnostic clock-owner",
    "Issue WorkspaceFieldUITests.swift:41",
    "UI diagnostic clock-offset",
    "Issue WorkspaceFieldUITests.swift:42",
    "UI diagnostic clock-visibility",
    "Issue WorkspaceFieldUITests.swift:43",
    "UI diagnostic option-missing",
    "Issue FinanceUITests.swift:44",
    "UI diagnostic target-height",
    "Issue FinanceUITests.swift:45",
    "UI diagnostic target-width",
    "Issue FinanceUITests.swift:46",
    "UI diagnostic row-covered",
    "Issue FinanceUITests.swift:47",
    "UI diagnostic row-missing",
    "Issue FinanceUITests.swift:48",
    "UI diagnostic row-snapshot",
    "Issue WorkspaceUITests.swift:49",
    "UI diagnostic switch-state",
    "Issue FinanceUITests.swift:50",
    "UI diagnostic option-covered",
    "Issue FinanceUITests.swift:51",
    "UI diagnostic report-still-open",
    "Issue FinanceUITests.swift:52",
    "UI diagnostic report-dismiss",
    "Issue FinanceUITests.swift:53",
    "Issue FinanceUITests.swift:54",
    "UI diagnostic report-cancel-missing",
    "Issue FinanceUITests.swift:55",
    "UI diagnostic report-cancel-ambiguous",
    "Step ModuleScenarios.swift:61",
    "Issue ModuleScenarios.swift:62",
    "UI diagnostic module-tab",
    "Issue ModuleScenarios.swift:63",
    "UI diagnostic module-title",
    "Issue ModuleScenarios.swift:64",
    "UI diagnostic module-shell",
    "Issue ModuleScenarios.swift:65",
    "UI diagnostic localized-profile",
    "Issue ModuleScenarios.swift:66",
    "UI diagnostic profile-ready",
    "Issue FinanceUITests.swift:67",
    "UI diagnostic report-bar",
    "Issue FinanceUITests.swift:68",
    "UI diagnostic sample-not-empty",
    "Issue FinanceUITests.swift:69",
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
