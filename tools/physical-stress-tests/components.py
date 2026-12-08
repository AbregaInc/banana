#!/usr/bin/env python3
"""Run the reviewed component workloads in the separately signed physical stress app."""
import argparse
import hashlib
import json
import math
import plistlib
from pathlib import Path
import subprocess
import time
import uuid


ROOT = Path(__file__).resolve().parents[2]
BUNDLE = "com.boris.banana.stressreview"


def command(*args, timeout=35):
    return subprocess.run(args, capture_output=True, timeout=timeout, check=True)


def device(*args, timeout=35):
    return command("xcrun", "devicectl", "device", *args, "--timeout", str(timeout - 5), timeout=timeout)


def read_launch_file(identifier, name, run_id, destination, deadline):
    temporary = destination.with_suffix(".pending")
    while time.monotonic() < deadline:
        temporary.unlink(missing_ok=True)
        try:
            device("copy", "from", "--device", identifier, "--domain-type", "appDataContainer",
                   "--domain-identifier", BUNDLE, "--source", "Documents/" + name,
                   "--destination", str(temporary), timeout=15)
            data = json.loads(temporary.read_text())
            if data.get("runID") == run_id:
                temporary.replace(destination)
                return data
        except (subprocess.SubprocessError, OSError, ValueError):
            pass
        time.sleep(1)
    temporary.unlink(missing_ok=True)
    raise ValueError(f"No fresh {name} for this launch")


def check_measurements(data, reference):
    if not data.get("platform", "").startswith("iOS physical device"):
        raise ValueError("Component results must come from physical iOS")
    for key in ("schemaVersion", "days", "emails", "events", "notes", "podcasts", "episodes"):
        if data[key] != reference[key]:
            raise ValueError(f"Workload mismatch for {key}")
    expected = {item["name"]: item for item in reference["metrics"]}
    if len(data["metrics"]) != len(expected) or {item["name"] for item in data["metrics"]} != expected.keys():
        raise ValueError("A component operation is missing, duplicated or unexpected")
    failures = []
    for item in data["metrics"]:
        name = item["name"]
        values = item.get("samplesMS")
        if not isinstance(values, list) or len(values) != 7 or any(
                type(v) not in (float, int) or not math.isfinite(v) or v < 0 for v in values):
            raise ValueError(f"Missing or invalid raw samples for {name}")
        median = sorted(values)[3]
        if median != item["medianMS"] or max(values) != item["p95MS"]:
            raise ValueError(f"Summary disagrees with the samples for {name}")
        if any(item[k] != expected[name][k] for k in ("budgetMS", "checksum")):
            raise ValueError(f"Output or time budget changed for {name}")
        if max(values) > min(100, item["budgetMS"]):
            failures.append(name)
    if type(data.get("passed")) is not bool or data["passed"] != (len(failures) == 0):
        raise ValueError("Collector verdict disagrees with its raw samples")
    for key in ("residentMB", "physicalFootprintMB"):
        value = data.get(key)
        if type(value) not in (int, float) or not math.isfinite(value) or value <= 0:
            raise ValueError(f"Missing physical memory observation for {key}")
    return failures


def check_redraw(data, route):
    root = {"notes": "NotesView", "library": "PodcastsView", "plan": "PlannerTab", "mail": "MailSection"}[route]
    seconds = data.get("seconds")
    if (data.get("clockTicks") != 100 or type(seconds) not in (int, float)
            or not math.isfinite(seconds) or seconds < 10 or data.get("observedRoot") is not True):
        raise ValueError("The requested screen or playback-clock workload was missing")
    rates = data.get("rendersPerSecond")
    if (data.get("budgetRendersPerSecond") != 2 or not isinstance(rates, dict)
            or root not in rates or "RootView" not in rates):
        raise ValueError("The requested screen or its redraw measurements were missing")
    if any(type(rate) not in (int, float) or not math.isfinite(rate) or rate < 0 for rate in rates.values()):
        raise ValueError("Invalid redraw rate")
    watched = {"RootView", "PlannerTab", "WeekView", "TodayView", "NotesView",
               "PodcastsView", "PodcastDetailView", "MailSection"}
    storms = sorted(name for name, rate in rates.items() if name in watched and rate > 2)
    if type(data.get("passed")) is not bool or data["passed"] != (len(storms) == 0):
        raise ValueError("Redraw collector verdict disagrees with observed rates")
    return ["idle-redraw." + name for name in storms]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True, help="Explicitly selected physical test-device identifier")
    parser.add_argument("--app", required=True, type=Path, help="Signed Banana Stress Review.app")
    parser.add_argument("--out", required=True, type=Path, help="New local evidence folder")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=False)
    inventory = json.loads(command("xcrun", "devicectl", "list", "devices", "--json-output", "-",
                                   "--timeout", "15").stdout)["result"]["devices"]
    matching = [d for d in inventory if d["hardwareProperties"].get("reality") == "physical"
                and d["hardwareProperties"].get("deviceType") in ("iPhone", "iPad")
                and args.device in (d["identifier"], d["hardwareProperties"].get("udid"))]
    if len(matching) != 1:
        parser.error("Select one paired physical iPhone or iPad")
    hardware = matching[0]
    identifier = hardware["identifier"]
    app = args.app.resolve()
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != BUNDLE:
        parser.error("The selected app must be the isolated stress review build")
    command("codesign", "--verify", "--deep", "--strict", str(app))
    entitlements = plistlib.loads(command("codesign", "-d", "--entitlements", "-", "--xml", str(app)).stdout)
    if not entitlements.get("get-task-allow") or any(
            part in key for key in entitlements for part in ("icloud", "application-groups", "healthkit")):
        parser.error("The stress app requires its isolated development entitlements")
    digest = hashlib.sha256((app / info["CFBundleExecutable"]).read_bytes()).hexdigest()
    device("install", "app", "--device", identifier, str(app), timeout=160)
    policy = json.loads((ROOT / "docs/performance/regression-baseline.json").read_text())
    result = {"device": hardware["hardwareProperties"]["marketingName"],
              "os": hardware["deviceProperties"]["osVersionNumber"], "binarySHA256": digest, "cases": {}}
    for case in policy["cases"]:
        name, days = case["name"], case["days"]
        run_id = str(uuid.uuid4()).upper()
        output = args.out / name
        output.mkdir()
        row = {"runID": run_id, "route": case["route"]}
        result["cases"][name] = row
        print("Measuring", name, flush=True)
        try:
            command("xcrun", "devicectl", "device", "process", "launch", "--device", identifier,
                    "--activate", "--terminate-existing", "--environment-variables", json.dumps({"SCALE_STRESS_RUN": run_id}),
                    "--timeout", "35", BUNDLE, "--", "--" + case["route"], "--stress-days", str(days),
                    "--stress-measure", "--stress-diagnostics", "--stress-actionable-calendar", "--disable-icloud", "--no-space-sync",
                    "--mail-fresh", "-planMode", "week", "-mobileWeekLayout", "calendar",
                    "-onboardingCompleted", "YES", "--stress-idle-seconds", "10" if case["redraw"] else "0", timeout=40)
            deadline = time.monotonic() + 300
            data = read_launch_file(identifier, "scale-stress.json", run_id, output / "components.json", deadline)
            reference = json.loads((ROOT / case["reference"]).read_text())
            failures = check_measurements(data, reference)
            if case["redraw"]:
                idle = read_launch_file(identifier, "scale-idle.json", run_id, output / "redraw.json", deadline)
                failures.extend(check_redraw(idle, case["route"]))
            row.update(status="fail" if failures else "pass", failedOperations=failures,
                       peakRSSMiB=data["residentMB"], physicalFootprintMiB=data["physicalFootprintMB"])
        except subprocess.CalledProcessError as error:
            row.update(status="unmeasured", error=f"Device command exited {error.returncode}")
        except subprocess.TimeoutExpired:
            row.update(status="unmeasured", error="Device command timed out")
        except (ValueError, KeyError, OSError) as error:
            row.update(status="unmeasured", error=str(error))
        (args.out / "summary.json").write_text(json.dumps(result, indent=2) + "\n")
    return 0 if all(row["status"] == "pass" for row in result["cases"].values()) else 1


if __name__ == "__main__":
    raise SystemExit(main())
