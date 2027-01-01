"""Allowlist test identifiers and locations. Do not print raw XCTest messages."""
import json
from collections import Counter
import re
import runpy
import subprocess
import sys
from pathlib import Path

# Never reproduce argument values, absolute paths, suite descriptions
# or arbitrary strings accepted by a broad character filter.
known = set()
locations = {}
ui_methods = []
unit_methods = []
for root in ('Tests', 'UITests'):
    for file in Path(root).rglob('*.swift'):
        body = file.read_text(encoding='utf-8')
        locations[file.name] = len(body.splitlines())
        known.update(re.findall(r'\b(?:struct|class|func)\s+([A-Za-z_][A-Za-z0-9_]*)\b', body))
        if root == 'UITests':
            ui_methods.extend(re.findall(r'^\s*func (test\w+)\s*\(', body, re.M))
        else:
            unit_methods.extend(re.findall(r'^\s*@Test\b(?:(?!@Test\b).)*?\bfunc\s+(\w+)\s*\(',
                                           body, re.M | re.S))

def identifier(value):
    # XCTest and Swift Testing both put any argument list after the method.
    name = (value or '').split('(', 1)[0].rsplit('.', 1)[-1]
    return name if name in known else None

def report(kind):
    command = ['xcrun', 'xcresulttool', 'get', 'test-results', kind, '--path', sys.argv[1]]
    try:
        data = json.loads(subprocess.check_output(command, stderr=subprocess.DEVNULL))
    except (OSError, subprocess.CalledProcessError, ValueError):
        sys.exit('Cannot read test report')
    if not isinstance(data, dict):
        sys.exit('Malformed test report')
    return data

def walk(node):
    if node.get('result') == 'Failed' and node.get('nodeType') in ('Test Case', 'Test Suite', 'Unit test bundle', 'UI test bundle'):
        name = identifier(node.get('name'))
        if name:
            print('Failure:', name)
    for child in node.get('children', []):
        walk(child)

def count(folder, pattern):
    return sum(len(re.findall(pattern, file.read_text(encoding='utf-8'), re.M))
               for file in Path(folder).rglob('*.swift'))

def passed_methods(nodes, expected_names, owner=None):
    for node in nodes:
        kind = node.get('nodeType')
        current = kind if kind in ('Unit test bundle', 'UI test bundle') else owner
        if node.get('result') in ('Failed', 'Skipped', 'Expected Failure'):
            sys.exit('Contradictory test result')
        if node.get('nodeType') == 'Test Case':
            # Swift Testing parameter combinations are children of a test.
            # Match the source declaration without printing argument values.
            methods = set()
            for key in ('name', 'nodeIdentifier'):
                value = node.get(key)
                if isinstance(value, str):
                    method = value.split('(', 1)[0].rsplit('/', 1)[-1].rsplit('.', 1)[-1]
                    if method in expected_names:
                        methods.add(method)
            if len(methods) != 1 or node.get('result') != 'Passed':
                sys.exit('Unexpected test case')
            method = next(iter(methods))
            expected_bundle = 'UI test bundle' if method in ui_methods else 'Unit test bundle'
            if current and current != expected_bundle:
                sys.exit('Wrong method bundle')
            yield method
        yield from passed_methods(node.get('children', []), expected_names, current)


def inspect_cases(nodes):
    # Keep diagnostics available on a red simulator without reporting a
    # successful job. Never include source labels or parameter values.
    for node in nodes:
        if node.get('nodeType') == 'Test Case':
            child_count = sum(c.get('nodeType') == 'Test Case Run' for c in node.get('children', []))
            method = identifier(node.get('name'))
            if method in unit_methods:
                yield method, node.get('result') == 'Passed', child_count
        yield from inspect_cases(node.get('children', []))

units = count('Tests', r'^\s*@Test\b')
interface = count('UITests', r'^\s*func test\w+\s*\(')
if len(sys.argv) > 2:
    plan = runpy.run_path(str(Path(__file__).with_name('ui-plan.py')))
    if Counter(plan['methods']('all')) != Counter(ui_methods) or interface != len(ui_methods):
        sys.exit('UI methods outside the test plan')
    ui_methods = plan['methods'](sys.argv[2])
    interface = len(ui_methods)
    print('Verified group assignment:', sys.argv[2], interface)
bundle = Path(sys.argv[1]).name
if bundle not in ('Tests.xcresult', 'Compact.xcresult'):
    sys.exit('Unknown result bundle')
result = report('summary')
for key in ['result', 'passedTests', 'failedTests', 'skippedTests']:
    value = result.get(key)
    if key == 'result':
        valid = value in ('Passed', 'Failed')
    else:
        valid = type(value) is int and 0 <= value <= 1000000
    if not valid:
        sys.exit('Malformed result summary')
    print(key, value)
if result.get('testFailures'):
    lifecycle_failure = runpy.run_path(str(Path(__file__).with_name('test-progress.py')))['lifecycle_failure']
for failure in result.get('testFailures', []):
    case = identifier(failure.get('testName'))
    if case:
        print('Test failure:', case)
    text = failure.get('failureText') or ''
    category = lifecycle_failure(text)
    if category:
        print('Failure type:', category)
    for filename, line in re.findall(r'([A-Za-z0-9_]+[.]swift):([1-9][0-9]{0,3})\b', text):
        if int(line) <= locations.get(filename, 0):
            print('Assertion location:', filename + ':' + line)
    # A longer assertion marker must not also report its shorter prefix.
    markers = set(re.findall(r'(?<![\w-])check-[a-z-]+(?![\w-])', text))
    for condition in ('XCTAssertTrue', 'XCTAssertEqual', 'XCTAssertFalse', 'XCTAssertGreaterThanOrEqual',
                      'Expectation failed', 'Failed to tap', 'not hittable', 'Timed out', 'Caught error',
                      'waiting for application to quiesce', 'loading snapshot', 'launching', 'terminating',
                      'check-private-card', 'check-target-height', 'check-target-width', 'check-switch-state',
                      'check-row-covered', 'check-row-missing', 'check-row-snapshot',
                      'check-reveal', 'check-terminated', 'check-foreground', 'check-create', 'check-profile',
                      'check-draft', 'check-resume', 'check-resumed', 'check-discard', 'check-dismissed', 'check-appearance',
                      'check-selected-day', 'check-trial-profile', 'check-trial-pay', 'check-trial-method',
                      'check-select-a', 'check-break-a', 'check-ready-b', 'check-select-b', 'check-work-b',
                      'check-picker-owner', 'check-picker-selected', 'check-option-enabled', 'check-option-reachable',
                      'check-offset-owner', 'check-offset-value', 'check-offset-visible', 'check-option-present',
                      'check-preview-control', 'check-preview-present', 'check-preview-reachable',
                      'check-rule-enabled', 'check-rule-state',
                      'check-action-owner', 'check-date-save-present', 'check-date-save-enabled', 'check-date-save-reachable',
                      'check-return-a', 'check-rest-a', 'check-choice-viewport', 'XCTFail',
                      'check-type-create', 'check-type-done', 'check-type-keyboard', 'check-type-add',
                      'check-type-offset', 'check-month-picker', 'check-month-day', 'check-pay-keyboard',
                      'check-type-clearance', 'check-pay-done', 'check-pay-clearance', 'XCTAssertLessThanOrEqual',
                      'check-next-month', 'check-next-days', 'check-rest-date', 'check-work-date',
                      'check-work-active', 'check-module-open', 'check-keyboard', 'check-ready',
                      'check-focus', 'check-clearance', 'check-keyboard-action',
                      'check-editor-focus', 'check-editor-keyboard', 'check-editor-clearance', 'check-sample-empty',
                      'check-effective-offset', 'check-effective-return', 'check-effective-unchanged',
                      'check-report-missing', 'check-report-ambiguous', 'check-module-tab', 'check-module-title',
                      'check-module-shell', 'check-report-bar',
                      'check-report-menu', 'check-report-picker', 'check-report-dismissed', 'check-report-dismiss',
                      'check-trial-discard', 'check-trial-forms', 'check-trial-field',
                      'check-profile-ready', 'Failed to scroll', 'Failed to synthesize event', 'Failed to get matching snapshot'):
        if condition in (markers if condition.startswith('check-') else text):
            print('Failure type:', condition)
trees = report('tests').get('testNodes', [])
cases = list(inspect_cases(trees))
print('Ordinary methods with passing nodes:', sum(passed for _, passed, _ in cases))
print('Ordinary methods with run children:', sum(children > 0 for _, _, children in cases))
print('Ordinary run children:', sum(children for _, _, children in cases))
if result.get('failedTests'):
    for tree in trees:
        walk(tree)
    failures = result.get('testFailures') or []
    before_ui = ((bundle == 'Compact.xcresult' and result.get('passedTests') == 0)
                 or (bundle == 'Tests.xcresult' and units > 0 and result.get('passedTests') == units))
    if (before_ui and result.get('result') == 'Failed' and interface > 0
            and result.get('skippedTests') == 0 and result['failedTests'] == 1 and len(failures) == 1
            and (failures[0].get('testName') or '').startswith('WorktactUITests-Runner (')
            and 'Timed out waiting for AX loaded notification' in (failures[0].get('failureText') or '')):
        print('Simulator accessibility initialization failed before any UI scenario')
        sys.exit(75)
    sys.exit('One or more tests failed')
if result.get('testFailures', []) != []:
    sys.exit('Inconsistent failure list')
if not result.get('passedTests') or result.get('skippedTests') != 0 or result.get('failedTests') != 0:
    sys.exit('Missing tests or skipped scenarios')

expected = interface if bundle == 'Compact.xcresult' else interface + units
print('Expected test count:', expected)
if not units or not interface or result.get('result') != 'Passed' or result.get('passedTests') != expected:
    sys.exit('Test discovery or completion mismatch')
methods = ui_methods if bundle == 'Compact.xcresult' else ui_methods + unit_methods
if len(methods) != expected or len(set(methods)) != expected:
    sys.exit('Ambiguous test declarations')
if Counter(passed_methods(trees, set(methods))) != Counter(methods):
    sys.exit('Method discovery or completion mismatch')
print('Verified unique test methods:', expected)
print('Verified unique UI methods:', interface)
