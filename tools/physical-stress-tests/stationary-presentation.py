#!/usr/bin/env python3
"""Match the actual reminder and Undo contacts to native row geometry and recorded pixels."""
import argparse
from bisect import bisect_left, bisect_right
import hashlib
import json
import math
from pathlib import Path
import subprocess

import numpy as np
from presentation_clock import align, capture, timeline, transition_bounds


def grid_top(sample):
    return sample["rulerY"] + sample["scrollY"]


def comparison_inputs(report):
    phases = [row["phase"] for row in report["actions"]]
    if len(phases) != len(set(phases)) or not {"reminder-completion", "reminder-undo"}.issubset(phases):
        raise ValueError("Incomplete or ambiguous stationary replay")
    geometry = report["rescheduleGeometry"]
    targets = [geometry]
    if report["mode"] == "week":
        targets.append(geometry["neighbouringDay"])
    return {"mode": report["mode"], "anchor": report["anchor"], "manualTap": report["manualTap"],
            "overlapReadsDelivered": report["overlapReadsDelivered"], "actions": phases,
            "edits": [{key: row[key] for key in ("day", "editedID", "timeShiftSeconds", "requestedStart")}
                      for row in targets]}


def completion_work(actions):
    phases = [row["phase"] for row in actions]
    expected = ["reminder-completion", "read-started-before-tick", "read-confirming-tick", "reminder-undo"]
    start = phases.index(expected[0])
    if phases[start:start + len(expected)] != expected:
        raise ValueError("Incomplete or reordered reminder and overlapping-read sequence")
    rows = actions[start:start + 3]
    total = {key: sum(row[key] for row in rows) for key in ("layouts", "configurations")}
    if any("configurationsByOrigin" in row for row in rows):
        origins = ("modelApply", "dequeue", "willDisplay")
        by_origin = {key: 0 for key in origins}
        for row in rows:
            counts = row["configurationsByOrigin"]
            if set(counts) != set(origins) or sum(counts.values()) != row["configurations"]:
                raise ValueError("Cell configuration origins do not explain the recorded count")
            for key in origins:
                by_origin[key] += counts[key]
        total["configurationsByOrigin"] = by_origin
    return total


def dequeues_by_phase(report):
    phases = report["actions"]
    starts = [phase["began"] for phase in phases]
    if starts != sorted(set(starts)):
        raise ValueError("Ambiguous action timestamps")
    counts = {}
    for sample in report["dequeuedCells"]:
        index = bisect_right(starts, sample["time"]) - 1
        if index < 0:
            raise ValueError("Cell sample precedes the recorded actions")
        phase = phases[index]["phase"]
        x, y, w, h = sample["frame"]
        bx, by, bw, bh = sample["bounds"]
        intersects = min(x + w, bx + bw) > max(x, bx) and min(y + h, by + bh) > max(y, by)
        row = counts.setdefault(phase, {"insideViewport": 0, "outsideViewport": 0})
        row["insideViewport" if intersects else "outsideViewport"] += 1
    return counts


def reading_position(report):
    frames = report["frames"]
    baseline = frames["quiet"][-1]
    fields = {"x": "maxHorizontalPt", "y": "maxVerticalPt", "rulerY": "maxRulerPt"}
    if not all(field in baseline for field in fields):
        raise ValueError("The quiet stage did not end with a visible reading anchor")
    result = {}
    for action in report["actions"]:
        phase = action["phase"]
        samples = frames.get(phase, [])
        row = {"samples": len(samples), "missingAnchor": sum("x" not in s or "y" not in s for s in samples)}
        for field, key in fields.items():
            distances = [abs(s[field] - baseline[field]) for s in samples if field in s]
            row[key] = round(max(distances), 3) if distances else None
        result[phase] = row
    return result


def native_response(report, phase, contact, target):
    actions = report["actions"]
    matching = [i for i, action in enumerate(actions) if action["phase"] == phase]
    if len(matching) != 1 or matching[0] == 0 or len(contact) < 2:
        raise ValueError(f"{phase}: missing baseline, action or touch samples")
    i = matching[0]
    action = actions[i]
    down, x, y = contact[0][:3]
    up = contact[-1][0]
    left, top, width, height = target
    if not (left <= x < left + width and top <= y < top + height
            and action["began"] <= down < up <= action["began"] + action["actionMS"] / 1000):
        raise ValueError(f"{phase}: contact does not belong to the tested control and native action")
    preceding = report["frames"][actions[i - 1]["phase"]]
    start_top = grid_top(preceding[-1])
    direction = -1 if phase == "reminder-completion" else 1
    samples = report["frames"][phase]
    movements = [s for s in samples if s["time"] >= down and direction * (grid_top(s) - start_top) > 2]
    changed = next((s for s in movements if s["time"] >= up), None)
    if changed is None:
        raise ValueError(f"{phase}: the native grid did not make the expected row change")
    # A busy main thread can leave a long gap between display callbacks. Keep the last
    # unchanged observation and the first changed one, including a change before lift.
    first = movements[0]
    previous = next((s for s in reversed(samples) if s["time"] < first["time"]
                     and direction * (grid_top(s) - start_top) <= 2), preceding[-1])
    return {"down": down, "up": up, "firstChangedGeometry": changed["time"],
            "beforeTopPt": start_top, "afterTopPt": grid_top(samples[-1]),
            "nativeGeometryChangeBoundsMS": [round((s["time"] - up) * 1000, 2) for s in (previous, first)],
            "firstGeometryAfterLiftMS": round((changed["time"] - up) * 1000, 2)}


def action_boundaries(events, phase, native):
    """Pair main-actor spans, preserving nesting and gaps between observed work."""
    up, end = native["up"], native["firstChangedGeometry"]
    model = {"reminder-completion": "modelToggle", "reminder-undo": "modelUndo"}[phase]
    stack, spans = [], []
    last = -math.inf
    for event in events:
        if event["phase"] != phase:
            continue
        name, stamp = event["event"], event["time"]
        if not math.isfinite(stamp) or stamp < last:
            raise ValueError("Unordered action boundaries")
        last = stamp
        if name in (model + "Begin", "gridApplyBegin", "gridLayoutBegin"):
            stack.append((name.removesuffix("Begin"), stamp))
        elif stack and name == stack[-1][0] + "End":
            operation, start = stack.pop()
            spans.append((start, stamp, operation))
        else:
            raise ValueError("Unexpected or unpaired action boundary")
    models = [(a, b) for a, b, op in spans if op == model]
    if stack or len(models) != 1 or not native["down"] <= models[0][0] <= end:
        raise ValueError("Expected one model action associated with the real touch")
    observed = []
    covered = 0.
    cursor = up
    for start, stop, operation in sorted(spans):
        if stop < up or start > end:
            continue
        left, right = max(start, up), min(stop, end)
        covered += max(0., right - max(cursor, left))
        cursor = max(cursor, right)
        observed.append({"operation": operation, "beginAfterLiftMS": round(1000 * (start - up), 2),
                         "endAfterLiftMS": round(1000 * (stop - up), 2)})
    return {"modelStartAfterLiftMS": round(1000 * (models[0][0] - up), 2),
            "modelDurationMS": round(1000 * (models[0][1] - models[0][0]), 2),
            "spansIntersectingLiftToGeometry": observed, "coveredMS": round(1000 * covered, 2),
            "outsideMeasuredCallsMS": round(1000 * (end - up - covered), 2)}


def recorded_region(movie, rotation, window, region, first, last):
    sw, sh = map(round, window)
    x, y, width, height = region
    filters = [rotation] if rotation else []
    filters += [f"select=between(n\\,{first}\\,{last})", f"scale={sw}:{sh}", "format=gray",
                f"crop={width}:{height}:{x}:{y}"]
    raw = capture(["ffmpeg", "-nostdin", "-v", "error", "-threads", "2", "-noautorotate", "-i", movie,
                   "-vf", ",".join(filters), "-fps_mode", "passthrough", "-enc_time_base", "filter",
                   "-f", "rawvideo", "-pix_fmt", "gray", "-"])
    images = np.frombuffer(raw, dtype=np.uint8).reshape((-1, height, width))
    if len(images) != last - first + 1:
        raise ValueError("Encoded frame timestamps and images differ")
    return images


def settled_interval(times, native, bounds):
    before = bisect_left(times, native["down"] + bounds[0] - .04) - 1
    after = bisect_right(times, native["firstChangedGeometry"] + bounds[1] + .06)
    if before < 0 or after >= len(times) or before >= after:
        raise ValueError("Recording lacks a settled frame on one side of the tap")
    return before, after


def recorded_response(movie, times, rotation, window, region, native, offset, bounds):
    sw, sh = map(round, window)
    x, y, width, height = region
    x0, y0 = max(0, round(x)), max(0, round(y))
    width, height = min(sw, round(x + width)) - x0, min(sh, round(y + height)) - y0
    if width < 3 or height < 3:
        raise ValueError("No visible control region")
    first = max(0, bisect_left(times, native["down"] + bounds[0] - .45) - 1)
    last = min(len(times) - 1, bisect_right(times, native["firstChangedGeometry"] + bounds[1] + .55))
    selected = times[first:last + 1]
    images = recorded_region(movie, rotation, window, (x0, y0, width, height), first, last)
    before, after = settled_interval(selected, native, bounds)
    base = images[before].astype(np.int16)
    new = images[after].astype(np.int16)
    changed = np.abs(new - base) >= 24
    if changed.sum() < 32:
        raise ValueError("Too little visible change inside the measured control region")
    # A tap highlight can briefly differ from both states. Require two consecutive
    # images distinctly closer to the settled correct state of the reminder.
    scores = []
    for i in range(before, len(images)):
        pixels = images[i][changed].astype(np.int16)
        old_error = np.abs(pixels - base[changed]).mean()
        new_error = np.abs(pixels - new[changed]).mean()
        scores.append((i, new_error * 2 < old_error))
    seen = next((i for (i, yes), (_, still) in zip(scores, scores[1:]) if yes and still), None)
    if seen is None:
        raise ValueError("No stable visual change in the measured control")
    previous, visible = selected[seen - 1], selected[seen]
    return {"changedPixels": int(changed.sum()), "previousMoviePTS": previous, "firstChangedMoviePTS": visible,
            "settledBeforeTouchPTS": selected[before], "settledAfterChangePTS": selected[after],
            "firstRecordedAfterLiftMS": round(1000 * (visible - offset - native["up"]), 2),
            "presentationAfterLiftBoundsMS": [round(1000 * (previous - bounds[1] - native["up"]), 2),
                                               round(1000 * (visible - bounds[0] - native["up"]), 2)]}


def ruler_position(images, timestamps):
    from presentation_motion import translation

    if (len(timestamps) < 3 or len(images) != len(timestamps)
            or any(later <= earlier for earlier, later in zip(timestamps, timestamps[1:]))):
        raise ValueError("The recording lacks three ruler frames spanning the action")
    # The crop is decoded at one pixel per window point. Compare every recorded frame
    # to the last settled one before contact so a jump followed by a return stays visible.
    samples = []
    reference_contrast = float(images[0].std())
    for timestamp, frame in zip(timestamps, images):
        shift, score, margin = translation(images[0].T, frame.T)
        contrast = float(frame.std())
        # Compression noise on a nearly solid gutter can align perfectly with itself.
        reliable = min(reference_contrast, contrast) >= 4 and score >= .62 and margin >= .08
        samples.append({"moviePTS": timestamp, "verticalShiftPt": shift, "correlation": round(score, 4),
                        "margin": round(margin, 4), "contrast": round(contrast, 2), "reliable": reliable})
    measured = all(s["reliable"] for s in samples)
    return {"status": "measured" if measured else "unmeasured", "samples": samples,
            "maxShiftPt": max(abs(s["verticalShiftPt"]) for s in samples) if measured else None}


def recorded_ruler(movie, times, rotation, window, region, native, bounds):
    x, y, width, height = region
    sw, sh = window
    if min(x, y) < 0 or width < 3 or height < 16 or x + width > sw or y + height > sh:
        raise ValueError("The ruler region must contain visible hour labels within the window")
    first, last = settled_interval(times, native, bounds)
    images = recorded_region(movie, rotation, window, region, first, last)
    return dict(ruler_position(images, times[first:last + 1]), regionPoints=region)


def measure(folder, native_file, ruler_region=None, match_workload=None):
    attachments = json.loads((folder / "manifest.json").read_text())[0]["attachments"]
    def artifact(prefix):
        matches = [a for a in attachments if a["suggestedHumanReadableName"].startswith(prefix)]
        if len(matches) != 1:
            raise ValueError(f"Expected one {prefix} attachment")
        return folder / matches[0]["exportedFileName"]
    clock = json.loads(artifact("stationary-calendar-reminder-contact").read_text())[0]
    native_bytes = native_file.read_bytes()
    report = json.loads(native_bytes)
    if not report.get("manualTap") or not report.get("tickAndUndoObserved") or len(clock.get("taps", [])) != 2:
        raise ValueError("Both real controls must complete their actions")
    result = {"mode": report["mode"], "status": "measured", "stability": report["summary"], "actions": {},
              "nativeReportSHA256": hashlib.sha256(native_bytes).hexdigest()}
    if any(row["phase"] in ("read-started-before-tick", "read-confirming-tick") for row in report["actions"]):
        result["completionThroughConfirmingRead"] = completion_work(report["actions"])
    if report.get("dequeuedCells") is not None:
        result["sampledDequeuesByPhase"] = dequeues_by_phase(report)
    if match_workload:
        inputs = comparison_inputs(report)
        reference = comparison_inputs(json.loads(match_workload.read_text()))
        for key in inputs:
            if inputs[key] != reference[key]:
                raise ValueError(f"Stationary reference differs in {key}")
        result["matchedWorkloadSHA256"] = hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()
    try:
        result["readingPosition"] = reading_position(report)
    except (ValueError, KeyError, IndexError) as error:
        result.update(status="unmeasured", readingPositionError=str(error))
    for phase, tap, control in zip(("reminder-completion", "reminder-undo"), clock["taps"], ("reminderFrame", "undoFrame")):
        try:
            result["actions"][phase] = native_response(report, phase, tap, clock[control])
        except (ValueError, KeyError, IndexError) as error:
            result["actions"][phase] = {"geometryError": str(error)}
            result["status"] = "unmeasured"
    if "actionBoundaries" in report:
        for phase, row in result["actions"].items():
            if "geometryError" in row:
                continue
            try:
                row["actionBoundaries"] = action_boundaries(report["actionBoundaries"], phase, row)
            except (ValueError, KeyError, TypeError) as error:
                row["actionBoundaryError"] = str(error)
                result["status"] = "unmeasured"
    try:
        movie = artifact("Screen Recording")
        with movie.open("rb") as data:
            result["movieSHA256"] = hashlib.file_digest(data, "sha256").hexdigest()
        recording = timeline(movie)
        times = recording[0]
        observed, rotation, offset, _, _ = align(movie, clock, recording)
        bounds, common = transition_bounds(times, observed, clock["pulses"])
        result.update(rotation=rotation or "upright", clockEnvelopeMS=round((bounds[1] - bounds[0]) * 1000, 2))
        result["commonClockOffsetWidthMS"] = round((common[1] - common[0]) * 1000, 2) if common else None
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        result.update(status="unmeasured", recordingError=str(error))
        return result
    for phase, row in result["actions"].items():
        if "geometryError" in row:
            continue
        # Keep the original reminder-region measurement for both actions. The Undo
        # button is a separate region: its dismissal and the restored row can differ.
        regions = [("recording", "reminderFrame")]
        if phase == "reminder-undo":
            regions.append(("undoControlRecording", "undoFrame"))
        for field, region in regions:
            try:
                visible = recorded_response(movie, times, rotation, clock["window"], clock[region], row, offset, bounds)
                visible["regionPoints"] = clock[region]
                if common:
                    visible["presentationAfterLiftUnderConstantOffsetMS"] = [
                        round((visible["previousMoviePTS"] - common[1] - row["up"]) * 1000, 2),
                        round((visible["firstChangedMoviePTS"] - common[0] - row["up"]) * 1000, 2)]
                row[field] = visible
            except (ValueError, OSError, subprocess.SubprocessError) as error:
                row[field + "Error"] = str(error)
                result["status"] = "unmeasured"
                # A sparse calibration transition may widen the full envelope enough
                # to select a frame from before the Undo button appeared. Report the
                # independent constant-offset estimate without passing the full gate.
                if common:
                    estimate = field + "UnderConstantOffset"
                    try:
                        sample = recorded_response(movie, times, rotation, clock["window"], clock[region],
                                                   row, sum(common) / 2, common)
                        row[estimate] = dict(sample, regionPoints=clock[region])
                    except (ValueError, OSError, subprocess.SubprocessError) as narrower_error:
                        row[estimate + "Error"] = str(narrower_error)
        if ruler_region is not None:
            try:
                row["rulerPixels"] = recorded_ruler(movie, times, rotation, clock["window"], ruler_region, row, bounds)
            except (ValueError, OSError, ImportError, subprocess.SubprocessError) as error:
                row["rulerPixels"] = {"status": "unmeasured", "regionPoints": ruler_region, "error": str(error)}
            if row["rulerPixels"]["status"] == "unmeasured":
                result["status"] = "unmeasured"
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("attachments", type=Path)
    parser.add_argument("--native-report", required=True, type=Path)
    parser.add_argument("--match-workload", type=Path, help="Require the same anchor, edits, target dates and action order as this raw report")
    parser.add_argument("--ruler-region", type=int, nargs=4, metavar=("X", "Y", "WIDTH", "HEIGHT"),
                        help="Window-point rectangle containing the same visible hour labels throughout both actions")
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    try:
        result = measure(args.attachments, args.native_report, args.ruler_region, args.match_workload)
    except (ValueError, OSError, KeyError, IndexError, subprocess.SubprocessError) as error:
        result = {"status": "unmeasured", "error": str(error)}
    args.out.write_text(json.dumps(result, indent=2) + "\n")
    raise SystemExit(0 if result["status"] == "measured" else 2)
