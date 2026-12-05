#!/usr/bin/env python3
"""Align the physical Mail test's native touch timestamps with recorded readable paragraphs."""
import argparse
from bisect import bisect_left
import hashlib
import json
import math
import os
import re
import subprocess
import tempfile
from pathlib import Path
from presentation_clock import align, capture, timeline, transition_bounds


def has_opening_paragraph(words):
    # A list snippet or two section numbers alone cannot establish that the sentence is readable.
    return re.search(r"\bsection\s+1\b[.\s]+the\s+team\s+reviewed\s+the\s+calendar\s+and\s+travel\s+arrangements\b",
                     words, re.IGNORECASE) is not None


def readable_frames(movie, rotation, start, end, window=None, rect=None, paragraph_only=False, through=None):
    filters = [rotation] if rotation else []
    filters.append(f"select=between(t\\,{start}\\,{end})")
    if window:
        sw, sh = map(round, window)
        filters.append(f"scale={sw}:{sh}")
    if rect:
        x, y, width, height = rect
        right, bottom = round(x + width), round(y + height)
        x, y = max(0, round(x)), max(0, round(y))
        width, height = min(sw, right) - x, min(sh, bottom) - y
        if width < 1 or height < 1:
            raise ValueError("The measured reader is outside the recorded window")
        filters.append(f"crop={width}:{height}:{x}:{y}")
    filters += ["scale=780:-2", "showinfo"]
    result = []
    with tempfile.TemporaryDirectory(prefix="mail-readable-") as folder:
        frames = Path(folder)
        decode = subprocess.run(["ffmpeg", "-nostdin", "-v", "info", "-threads", "2", "-copyts", "-noautorotate", "-i", movie,
                                 "-vf", ",".join(filters), "-fps_mode", "passthrough", "-enc_time_base", "filter",
                                 "-q:v", "2", frames / "%05d.jpg"], capture_output=True, check=True)
        times = [float(value) for value in re.findall(rb"\bn:\s*\d+\s+pts:\s*\d+\s+pts_time:([.\d]+)", decode.stderr)]
        files = sorted(frames.glob("*.jpg"))
        if len(times) != len(files):
            raise ValueError("Could not align sampled frames with their timestamps")
        previous_image = None
        for timestamp, path in zip(times, files):
            # Sparse recordings can repeat the same pixels in a fixed reader region.
            # Reuse only the previous transcription and still emit every timestamp.
            image = path.read_bytes()
            if image != previous_image:
                words = capture(["tesseract", path, "stdout", "--psm", "6"], stderr=subprocess.DEVNULL,
                                env={**os.environ, "OMP_THREAD_LIMIT": "1"}).decode(errors="replace").lower()
                sections = sorted({int(number) for number in re.findall(r"\bsection\s+(\d+)\b", words)})
                readable = 1 in sections and any(number in sections for number in range(2, 7))
                paragraph = has_opening_paragraph(words)
                previous_image = image
            result.append({"recordingSeconds": timestamp, "sectionNumbers": sections, "readable": readable,
                           "openingParagraph": paragraph})
            if (paragraph if paragraph_only else readable) and (through is None or timestamp >= through):
                break
    return result


def readable_body_time(read):
    if "openingReady" not in read and "openingBlocks" not in read:
        return read["ended"]
    if (read.get("preparedHit") != 1 or not 0 < read.get("openingBlocks", 0) < read.get("blocks", 0)
            or not read["began"] <= read.get("openingReady", -1) <= read["ended"]):
        raise ValueError("Invalid native opening timestamp or block count")
    return read["openingReady"]


def disk_to_paragraph(audit, observed, offset, bounds, common):
    """Time from a single measured disk read to a confirmed sentence in the reader."""
    reads = audit.get("diskReads", [])
    if len(reads) != 1:
        return {"status": "unmeasured", "reason": "Expected exactly one body read"}
    read = reads[0]
    if not {"began", "ended", "blocks", "preparedHit"} <= read.keys():
        return {"status": "unmeasured", "reason": "Missing body-read timing or cache outcome"}
    if (not audit["up"] <= audit["selected"] <= read["began"] <= read["ended"]
            or read["blocks"] < 1 or read["preparedHit"] not in (0, 1)):
        return {"status": "unmeasured", "reason": "Body read does not follow the selected row"}
    available = readable_body_time(read)
    upper = observed - bounds[0] - available
    if upper < 0:
        return {"status": "unmeasured", "reason": "Confirmed frame precedes the body read"}
    # Failure to recognize the sentence in an earlier frame cannot prove it was
    # invisible. The disk result is the earliest possible appearance of this body.
    ms = lambda seconds: round(seconds * 1000, 2)
    result = {"status": "bounded", "preparedHit": read["preparedHit"], "blocks": read["blocks"],
              "liftToSelectionMS": ms(audit["selected"] - audit["up"]),
              "selectionToReadMS": ms(read["began"] - audit["selected"]),
              "diskReadMS": ms(read["ended"] - read["began"]),
              "readEndToObservedFrameMS": ms(observed - offset - read["ended"]),
              "readEndToPresentationBoundsMS": [0, ms(upper)]}
    if "storeReturned" in read:
        returned = read["storeReturned"]
        if not isinstance(returned, (int, float)) or not read["began"] <= returned <= read["ended"]:
            raise ValueError("Store return is outside the caller's read interval")
        result["readStartToStoreReturnMS"] = ms(returned - read["began"])
        result["storeReturnToMainActorMS"] = ms(read["ended"] - returned)
    if "openingReady" in read:
        result["openingBlocks"] = read["openingBlocks"]
        result["readStartToOpeningReadyMS"] = ms(available - read["began"])
        result["openingReadyToObservedFrameMS"] = ms(observed - offset - available)
        result["openingReadyToPresentationBoundsMS"] = result.pop("readEndToPresentationBoundsMS")
    stages = [audit.get(key) for key in ("bodyPublished", "readerAppeared", "firstObservedCommitAfterAppearance")]
    if all(isinstance(t, (float, int)) for t in stages):
        published, appeared, committed = stages
        if available <= published <= appeared <= committed:
            result["nativeReaderStagesMS"] = {
                "availableBodyToPublication": ms(published - available),
                "publicationToReaderAppearance": ms(appeared - published),
                "readerAppearanceToObservedCommit": ms(committed - appeared),
                "liftToObservedCommit": ms(committed - audit["up"]),
            }
    if common and observed >= available + common[0]:
        key = "openingReadyToPresentationUnderConstantOffsetMS" if "openingReady" in read else "readEndToPresentationUnderConstantOffsetMS"
        result[key] = [0, ms(observed - common[0] - available)]
    return result


def opening_budget(paragraph, interval):
    """Only the calibrated interval can establish the 100 ms physical UI ceiling."""
    disk = paragraph.get("diskToParagraph", {})
    if (paragraph.get("status") not in ("bounded", "measured") or disk.get("status") != "bounded"
            or disk.get("blocks") != 1200
            or not isinstance(interval, list) or len(interval) != 2
            or not all(isinstance(v, (int, float)) and math.isfinite(v) for v in interval)
            or not 0 <= interval[0] <= interval[1]):
        return "unmeasured"
    if interval[0] > 100:
        return "fail"
    if interval[1] <= 100:
        return "pass"
    return "inconclusive"


def measure(folder):
    entries = json.loads((folder / "manifest.json").read_text())[0]["attachments"]

    def attachment(prefix):
        return folder / next(a["exportedFileName"] for a in entries if a["suggestedHumanReadableName"].startswith(prefix))

    audit = json.loads(attachment("Mail touch and recording clock").read_text())[0]
    movie = attachment("Screen Recording")
    recording = timeline(movie)
    pulses, rotation, offset, offsets, all_offsets = align(movie, audit, recording)
    bounds, common = transition_bounds(recording[0], pulses, audit["pulses"])
    if not audit["down"] < audit["up"] <= audit["selected"]:
        raise ValueError("Native selection does not follow the measured row contact")
    lift = audit["up"] + offset
    times = recording[0]
    start = times[max(0, bisect_left(times, lift - .4) - 1)]
    observations = readable_frames(movie, rotation, max(0, start - .001), lift + 2,
                                   window=audit["window"], rect=audit.get("readerRect"))
    section_index = next((i for i, frame in enumerate(observations) if frame["readable"]), None)
    if section_index is None:
        raise ValueError("No recorded frame in the opening interval showed two correct paragraphs")
    first = observations[section_index]["recordingSeconds"]

    def ms(seconds):
        return round(1000 * seconds, 2)

    body_available = max([audit["selected"], *(readable_body_time(r) for r in audit.get("diskReads", []))])
    earliest = offset + body_available - (max(offsets) - min(offsets))
    if first < earliest:
        raise ValueError("The readable frame predates native selection or completion of the requested disk read")

    previous = observations[section_index - 1]["recordingSeconds"] if section_index > 0 else None
    if previous is None:
        raise ValueError("The previous unreadable frame is missing from the opening interval")
    with movie.open("rb") as source:
        digest = hashlib.file_digest(source, "sha256").hexdigest()
    # The inbox preview can cross the final paragraph's coordinates during navigation.
    # Confirm the complete sentence in its own row with a second body section in the same frame.
    paragraph_frames = readable_frames(movie, rotation, max(0, start - .001), lift + 2, window=audit["window"],
                                       rect=audit["firstParagraphRect"], paragraph_only=True, through=first) if "firstParagraphRect" in audit else []
    paragraph_index = next((i for i, frame in enumerate(paragraph_frames)
                            if frame["recordingSeconds"] >= first and frame["openingParagraph"]), None)
    paragraph = {"status": "unmeasured", "reason": "No confirmed body frame showed the complete sentence in its recorded row"}
    interval = None
    if paragraph_index is not None and paragraph_index > 0:
        observed = paragraph_frames[paragraph_index]["recordingSeconds"]
        confirmed = observed == first
        if not confirmed:
            body_frames = readable_frames(movie, rotation, observed - .0001, observed + .0001,
                                          window=audit["window"], rect=audit.get("readerRect"))
            confirmed = any(frame["readable"] and frame["recordingSeconds"] == observed for frame in body_frames)
        # The probe records this message's first publication immediately before
        # assigning its opening/full body. Neither can appear before that write.
        published = audit.get("bodyPublished")
        lower_source = "native body availability"
        earliest_paragraph = body_available
        if published is not None:
            if not isinstance(published, (int, float)) or not math.isfinite(published) or published < body_available:
                raise ValueError("First reader publication precedes native body availability or is invalid")
            earliest_paragraph = published
            lower_source = "first native body publication"
        lower = earliest_paragraph - audit["up"]
        upper = observed - bounds[0] - audit["up"]
        if confirmed and upper >= lower:
            interval = [lower * 1000, upper * 1000]
            earlier_sentence = any(frame["openingParagraph"] for frame in paragraph_frames[:paragraph_index])
            paragraph = {"diskToParagraph": disk_to_paragraph(audit, observed, offset, bounds, common),
                         "status": "bounded" if earlier_sentence else "measured",
                         "lowerBoundSource": lower_source,
                         "firstConfirmedBodyFrameAfterLiftMS": ms(observed - lift),
                         "presentationAfterLiftBoundsMS": [ms(lower), ms(upper)]}
    return {"status": "measured", "timestampBasis": "original stream PTS", "movieSHA256": digest, "rotation": rotation or "none",
            "touchAndClock": audit, "firstRecordingTimeByCode": pulses,
            "calibrationOffsetSeconds": offset, "calibrationOffsetRangeMS": ms(max(offsets) - min(offsets)),
            "selectionAfterTouchUpMS": ms(audit["selected"] - audit["up"]),
            "firstObservedReadableAfterTouchUpMS": ms(first - lift),
            "firstObservedReadableAfterSelectionMS": ms(first - offset - audit["selected"]),
            "firstReadableAfterLiftRangeOverTransitionsMS": [ms(first - audit["up"] - max(offsets)),
                                                            ms(first - audit["up"] - min(offsets))],
            "firstReadableAfterLiftRangeOverAllAnchorsMS": [ms(first - audit["up"] - max(all_offsets.values())),
                                                           ms(first - audit["up"] - min(all_offsets.values()))],
            "previousRecordedFrameAfterTouchUpMS": ms(previous - lift),
            "presentationAfterLiftBoundsMS": [ms(body_available - audit["up"]), ms(first - bounds[0] - audit["up"])],
            "presentationAfterLiftUnderConstantOffsetMS": [ms(body_available - audit["up"]), ms(first - common[0] - audit["up"])] if common and first - common[0] >= body_available else None,
            "openingParagraph": paragraph, "diskOpeningBudget": opening_budget(paragraph, interval),
            "paragraphFrames": paragraph_frames, "openingFrames": observations}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("attachments", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--require-opening-budget", action="store_true",
                        help="Require a confirmed disk-backed sentence within 100 ms of finger release")
    args = parser.parse_args()
    try:
        result = measure(args.attachments)
    except (ValueError, OSError, KeyError, IndexError, StopIteration, subprocess.SubprocessError) as error:
        result = {"status": "unmeasured", "error": str(error) or "Missing recording or contact data"}
    result.setdefault("diskOpeningBudget", "unmeasured")
    args.out.write_text(json.dumps(result, indent=2) + "\n")
    if args.require_opening_budget and result["diskOpeningBudget"] != "pass":
        raise SystemExit(2)
    raise SystemExit(0 if result["status"] == "measured" else 2)
