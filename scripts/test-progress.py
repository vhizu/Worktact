"""Report only source-known test names and locations while xcodebuild runs.

Never echo the input, including paths, simulator identifiers or XCTest values.
This is a progress indicator only. xcresulttool checks the final result.
"""
import re
import sys
from pathlib import Path

names = set()
locations = {}
for root in ("Tests", "UITests"):
    for path in Path(root).rglob("*.swift"):
        source = path.read_text(encoding="utf-8")
        locations[path.name] = len(source.splitlines())
        if root == "UITests":
            names.update(re.findall(r"^\s*func (test[A-Za-z0-9_]+)\s*\(", source, re.M))


def emit(message):
    print(message, flush=True)


# Emit a source-defined category even when a runner timeout later prevents
# the xcresult export. No runner-supplied descriptions or UI values.
diagnostics = (
    ('check-terminated', 'termination-wait'),
    ('check-foreground', 'foreground-wait'),
    ('check-effective-offset', 'effective-offset'),
    ('check-effective-return', 'effective-return'),
    ('check-effective-unchanged', 'effective-changed'),
    ('check-report-missing', 'report-cancel-missing'),
    ('check-report-ambiguous', 'report-cancel-ambiguous'),
    ('check-module-tab', 'module-tab'),
    ('check-module-title', 'module-title'),
    ('check-module-shell', 'module-shell'),
    ('check-profile-ready', 'profile-ready'),
    ('check-profile', 'localized-profile'),
    ('check-report-bar', 'report-bar'),
    ('check-report-menu', 'report-menu'),
    ('check-report-picker', 'report-picker'),
    ('check-report-dismissed', 'report-still-open'),
    ('check-report-dismiss', 'report-dismiss'),
    ('check-target-height', 'target-height'),
    ('check-target-width', 'target-width'),
    ('check-row-covered', 'row-covered'),
    ('check-row-missing', 'row-missing'),
    ('check-row-snapshot', 'row-snapshot'),
    ('check-private-card', 'income-visible'),
    ('check-switch-state', 'switch-state'),
    ('check-picker-owner', 'picker-owner'),
    ('check-picker-selected', 'picker-selection'),
    ('check-offset-visible', 'clock-visibility'),
    ('check-option-present', 'option-missing'),
    ('check-option-reachable', 'option-covered'),
    ('check-option-enabled', 'option-disabled'),
    ('check-offset-owner', 'clock-owner'),
    ('check-offset-value', 'clock-offset'),
    ('check-preview-control', 'preview-control'),
    ('check-preview-present', 'preview-missing'),
    ('check-preview-reachable', 'preview-covered'),
    ('check-rule-enabled', 'rule-disabled'),
    ('check-rule-state', 'rule-transition'),
    ('check-action-owner', 'shift-choice'),
    ('check-date-save-present', 'missing-date-action'),
    ('check-date-save-enabled', 'invalid-date-draft'),
    ('check-date-save-reachable', 'date-action-covered'),
    ('check-keyboard-action', 'keyboard-action'),
    ('check-editor-keyboard', 'keyboard-missing'),
    ('check-sample-empty', 'sample-not-empty'),
    ('check-editor-focus', 'editor-focus'),
    ('check-editor-clearance', 'editor-clearance'),
    ('check-clearance', 'keyboard-overlap'),
    ('check-reveal', 'unreachable-control'),
    ('Failed to get matching snapshot', 'accessibility-snapshot'),
    ('Timed out waiting for AX loaded notification', 'accessibility-start'),
    ('Failed to synthesize event', 'input-event'),
    ('has keyboard focus', 'input-focus'),
    ('Failed to type', 'typing'),
    ('Failed to tap', 'tap'),
    ('not hittable', 'hit-target'),
    ('XCTAssertEqual failed', 'expected-value'),
    ('XCTAssertTrue failed', 'condition'),
)


def lifecycle_failure(text):
    # Return only constants, even when the match precedes an identifier.
    for phrase, category in (
        ('failed to launch', 'app-launch'),
        ('did not launch', 'app-launch'),
        ('failed to terminate', 'app-termination'),
        ('failed to get pid', 'app-process'),
        ('failed to establish a connection', 'app-connection'),
        ('application crashed', 'app-crash'),
    ):
        if re.search(r'(?<![\w-])' + re.escape(phrase) + r'(?![\w-])', text, re.I):
            return category
    return None


def monitor(lines):
    last = None
    for data in lines:
        line = data.decode("utf-8", errors="replace").strip()
        case = re.fullmatch(
            r"Test Case '[-+]\[[A-Za-z0-9_.]+ (test[A-Za-z0-9_]+)\]' "
            r"(started|passed|failed)(?: \([0-9.]+ seconds\))?\.?", line
        )
        if not case:
            # Parallel execution reports a clone name and a process ID.
            # Emit neither. Validate the method against the current sources.
            case = re.fullmatch(
                r"Test case '[A-Za-z0-9_.]+[. ](test[A-Za-z0-9_]+)(?:\(\))?' "
                r"(passed|failed|started) on .+", line, re.I
            )
        if case and case[1] in names:
            emit("UI " + case[1] + " " + case[2].lower())
            last = None
        point = re.fullmatch(r"Worktact step ([A-Za-z0-9_]+UITests|ModuleScenarios)\.swift:([1-9][0-9]{0,3})", line)
        if point:
            filename = point[1] + ".swift"
            number = int(point[2])
            if number <= locations.get(filename, 0) and last != (filename, number):
                emit("Step " + filename + ":" + str(number))
                last = filename, number
        if "error:" in line or "failed at" in line or "Issue recorded" in line:
            for filename, digits in re.findall(r"([A-Za-z0-9_]+\.swift):([1-9][0-9]{0,3})\b", line):
                if int(digits) <= locations.get(filename, 0):
                    emit("Issue " + filename + ":" + digits)
                    if filename.endswith('UITests.swift') or filename == 'ModuleScenarios.swift':
                        markers = set(re.findall(r'(?<![\w-])check-[a-z-]+(?![\w-])', line))
                        for pattern, category in diagnostics:
                            if pattern in (markers if pattern.startswith('check-') else line):
                                emit("UI diagnostic " + category)
                                break
                        else:
                            category = lifecycle_failure(line)
                            if category:
                                emit("UI diagnostic " + category)


if __name__ == "__main__":
    monitor(sys.stdin.buffer)
