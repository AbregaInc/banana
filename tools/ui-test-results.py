#!/usr/bin/env python3
"""Check a UI test run against the requested class and method selectors."""
import json
import subprocess
import sys


def cases(nodes):
    for node in nodes:
        if node.get("nodeType") == "Test Case":
            yield node["nodeIdentifier"].removesuffix("()"), node.get("result")
        yield from cases(node.get("children", []))


def missing_selections(tree, selected):
    passed = {name for name, result in cases(tree["testNodes"]) if result == "Passed"}
    return [selector for selector in selected
            if not any(name == selector or name.startswith(selector + "/") for name in passed)]


def main():
    device, bundle, *options = sys.argv[1:]
    # The runner constructs -only-testing:Target, Target/Class, or Target/Class/method.
    selected = [option.split("/", 1)[1] for option in options if "/" in option]

    def read(kind):
        return json.loads(subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "test-results", kind, "--path", bundle],
            timeout=45))

    try:
        summary = read("summary")
        missing = missing_selections(read("tests"), selected) if selected else []
        for failure in summary.get("testFailures", []):
            identifier = failure.get("testIdentifierString") or failure.get("testName")
            print("FAILED", failure.get("targetName", ""), identifier, "|",
                  " ".join(failure.get("failureText", "").split())[:300])
        for selector in missing:
            print("No passing test for requested selection", selector)
        print(f"{device}: {summary['passedTests']} passed, {summary['failedTests']} failed, "
              f"{summary['skippedTests']} skipped")
        return 0 if (summary.get("result") == "Passed" and summary["failedTests"] == 0
                     and summary["passedTests"] > 0 and not missing) else 1
    except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError) as error:
        print("Could not verify the UI test result bundle:", error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
