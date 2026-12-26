"""Allowlist test identifiers and locations. Do not print raw XCTest messages."""
import json
import re
import subprocess
import sys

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

result = report('summary')
for key in ['result', 'passedTests', 'failedTests', 'skippedTests']:
    print(key, result.get(key))
for failure in result.get('testFailures', []):
    case = failure.get('testName') or ''
    if re.fullmatch(r'[A-Za-z0-9._()/ :\-]{1,140}', case):
        print('Test failure:', case)
    text = failure.get('failureText') or ''
    for location in re.findall(r'[A-Za-z]+Tests[.]swift:[0-9]+', text):
        print('Assertion location:', location)
    for condition in ('XCTAssertTrue', 'XCTAssertEqual', 'XCTAssertFalse', 'XCTAssertGreaterThanOrEqual',
                      'Expectation failed', 'Failed to tap', 'not hittable', 'Timed out', 'Caught error'):
        if condition in text:
            print('Failure type:', condition)
if result.get('failedTests'):
    for tree in report('tests').get('testNodes', []):
        walk(tree)
    sys.exit('One or more tests failed')
if not result.get('passedTests') or result.get('skippedTests'):
    sys.exit('Missing tests or skipped scenarios')
