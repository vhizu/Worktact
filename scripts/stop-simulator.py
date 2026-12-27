"""Stop only the requested simulator, including destinations Xcode already stopped."""
import json
import re
import subprocess
import sys


def stop(identifier):
    if not re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", identifier):
        return 1
    status = subprocess.run(["xcrun", "simctl", "shutdown", identifier], capture_output=True)
    if status.returncode == 0:
        return 0
    # Do not inspect the localized error string or log identifiers, paths,
    # names or unrelated devices. Recheck the state of this destination.
    current = subprocess.run(["xcrun", "simctl", "list", "devices", "-j"], capture_output=True)
    if current.returncode != 0:
        return 1
    try:
        groups = json.loads(current.stdout)["devices"]
        states = [item["state"] for group in groups.values() for item in group
                  if item["udid"] == identifier]
    except (AttributeError, KeyError, TypeError, ValueError):
        return 1
    if states != ["Shutdown"]:
        return 1
    print("Simulator already shut down")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2 or stop(sys.argv[1]):
        sys.exit("Simulator shutdown could not be confirmed")
