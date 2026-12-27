"""Allowlist test identifiers and locations. Do not print raw XCTest messages."""
import json
import re
import subprocess
import sys
from pathlib import Path

def report(kind):
    command = ['xcrun', 'xcresulttool', 'get', 'test-results', kind, '--path', sys.argv[1]]
    return json.loads(subprocess.check_output(command))

def walk(node):
    if node.get('result') == 'Failed' and node.get('nodeType') in ('Test Case', 'Test Suite', 'Unit test bundle', 'UI test bundle'):
        name = node.get('name') or ''
        if re.fullmatch(r'[A-Za-z0-9._()/ :\-]{1,140}', name):
            print('Failure:', name)
    for child in node.get('children', []):
        walk(child)

def count(folder, pattern):
    return sum(len(re.findall(pattern, file.read_text(encoding='utf-8'), re.M))
               for file in Path(folder).rglob('*.swift'))

units = count('Tests', r'^\s*@Test\b')
interface = count('UITests', r'^\s*func test\w+\s*\(')
bundle = Path(sys.argv[1]).name
result = report('summary')
for key in ['result', 'passedTests', 'failedTests', 'skippedTests']:
    print(key, result.get(key))
for failure in result.get('testFailures', []):
    case = failure.get('testName') or ''
    if re.fullmatch(r'[A-Za-z0-9._()/ :\-]{1,140}', case):
        print('Test failure:', case)
    text = failure.get('failureText') or ''
    for location in re.findall(r'(?:[A-Za-z]+Tests|ModuleScenarios)[.]swift:[0-9]+', text):
        print('Assertion location:', location)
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
if not result.get('passedTests') or result.get('skippedTests') != 0 or result.get('failedTests') != 0:
    sys.exit('Missing tests or skipped scenarios')

expected = interface if bundle == 'Compact.xcresult' else interface + units
print('Expected test count:', expected)
if not units or not interface or result.get('result') != 'Passed' or result.get('passedTests') != expected:
    sys.exit('Test discovery or completion mismatch')
