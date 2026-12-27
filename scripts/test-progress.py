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
        point = re.fullmatch(r"Worktact step ([A-Za-z0-9_]+UITests)\.swift:([1-9][0-9]{0,3})", line)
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


if __name__ == "__main__":
    monitor(sys.stdin.buffer)
