"""Allowlist test identifiers and locations. Do not print raw XCTest messages."""
import json
from collections import Counter
import re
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
    return json.loads(subprocess.check_output(command))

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

def passed_methods(nodes, expected_names):
    for node in nodes:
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
            yield next(iter(methods))
        yield from passed_methods(node.get('children', []), expected_names)

units = count('Tests', r'^\s*@Test\b')
interface = count('UITests', r'^\s*func test\w+\s*\(')
bundle = Path(sys.argv[1]).name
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
for failure in result.get('testFailures', []):
    case = identifier(failure.get('testName'))
    if case:
        print('Test failure:', case)
    text = failure.get('failureText') or ''
    for filename, line in re.findall(r'([A-Za-z0-9_]+[.]swift):([1-9][0-9]{0,3})\b', text):
        if int(line) <= locations.get(filename, 0):
            print('Assertion location:', filename + ':' + line)
    for condition in ('XCTAssertTrue', 'XCTAssertEqual', 'XCTAssertFalse', 'XCTAssertGreaterThanOrEqual',
                      'Expectation failed', 'Failed to tap', 'not hittable', 'Timed out', 'Caught error',
                      'waiting for application to quiesce', 'loading snapshot', 'launching', 'terminating',
                      'check-reveal', 'check-terminated', 'check-foreground', 'check-create', 'check-profile',
                      'check-draft', 'check-resume', 'check-resumed', 'check-discard', 'check-dismissed', 'check-appearance',
                      'check-selected-day', 'check-trial-profile', 'check-trial-pay', 'check-trial-method',
                      'check-select-a', 'check-break-a', 'check-ready-b', 'check-select-b', 'check-work-b',
                      'check-return-a', 'check-rest-a', 'check-choice-viewport', 'XCTFail',
                      'check-type-create', 'check-type-done', 'check-type-keyboard', 'check-type-add',
                      'check-type-offset', 'check-month-picker', 'check-month-day', 'check-pay-keyboard',
                      'check-type-clearance', 'check-pay-done', 'check-pay-clearance', 'XCTAssertLessThanOrEqual',
                      'check-next-month', 'check-next-days', 'check-rest-date', 'check-work-date',
                      'check-work-active', 'check-module-open',
                      'check-trial-discard', 'check-trial-forms', 'check-trial-field',
                      'check-profile-ready', 'Failed to scroll', 'Failed to synthesize event', 'Failed to get matching snapshot'):
        if condition in text:
            print('Failure type:', condition)
if result.get('failedTests'):
    for tree in report('tests').get('testNodes', []):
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
if Counter(passed_methods(report('tests').get('testNodes', []), set(methods))) != Counter(methods):
    sys.exit('Method discovery or completion mismatch')
print('Verified unique test methods:', expected)
print('Verified unique UI methods:', interface)
