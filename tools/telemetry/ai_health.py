import argparse
import json
import os
import re
import subprocess
from datetime import date, datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / "private/research/beta-ai-health"
OPERATIONS = """
load inference model queue tool turn overnightDraft overnightPass mailReply mailComposer
dictationLoad dictationStop dictationCapture dictationFinalWait dictationSlot dictationRecognize
dictationInsert dictationRetryInsert dictationPlace
dictationRefine dictationReady dictationInstall dictationSetup dictationFallback dictationRecovery speechStart speechPlayback
voiceDelivery assistantSubmit meetingSummary meetingAnswer transcription structuredGeneration
""".split()
OUTCOMES = """
success failure cancelled empty drafted ruleSkipped ruleAbstained skipped abstained noRecipient
needsOwner unchanged retry memoryDeferred failed unavailable interrupted noActivity partial accepted
blocked reviewRequired denied noReply note questions applied suggested overnightPresented manualPresented dismissed
overnightDismissed overnightReviewOpened overnightAnswered overnightDraftShown overnightQuestionsShown overnightNoteShown overnightNoReplyShown
manualDraftShown manualQuestionsShown manualNoteShown manualNoReplyShown
""".split()
SOURCES = """
prewarm prepare demand reused decoded chunked fallback inApp system appleDevice appleCloud parakeet
appleSpeech local peer unknown none qwen3.5-4b-4bit gemma-4-26b-a4b-it-4bit nemotron-3.5-bolt-e4b-optiq-4bit
qwen3.8-27b-4bit apple-foundation check_reply read_thread read_attachments check_time prepare_event_rsvp
app_workspace nutrition_view filter_nutrition prepare_meal prepare_event prepare_task prepare_mail_reply
check_calendar_interval check_time_from_mail create_note day_plan find_free_time list_calendar_events
list_notes list_tasks read_booking_link read_mail_attachments read_mail_inbox read_mail_thread read_note
read_nutrients read_personal_context read_sleep_health read_weather read_workouts search_app search_contacts search_mail
""".split()
BUCKETS = "lt10 10-49 50-99 100-499 500-999 1000-4999 5000-14999 15000-59999 60000+".split()
CHIPS = "M1 M2 M3 M4 M5 M6 A15 A16 A17 A18 A19 A20".split()


def query(start, end):
    if date.fromisoformat(start) >= date.fromisoformat(end):
        raise ValueError("Expected increasing dates")
    start, end = date.fromisoformat(start).isoformat(), date.fromisoformat(end).isoformat()
    names = ", ".join(f"'{name}'" for name in SOURCES)
    known = ", ".join(f"'{value}'" for value in BUCKETS)
    histogram = ", ".join(
        f"sum(CASE WHEN duration='{value}' THEN n ELSE 0 END) b{i}"
        for i, value in enumerate(BUCKETS))
    return f"""
    WITH stages AS (
        SELECT platform, version, channel, json_extract(payload,'$.chip') chip,
        json_extract(payload,'$.chipClass') variant, json_extract(payload,'$.operation') stage,
        json_extract(payload,'$.outcome') outcome, json_extract(payload,'$.duration') duration,
        json_extract(payload,'$.recovery') recovery, json_extract(payload,'$.ttft') ttft,
        json_extract(payload,'$.prefill') prefill, json_extract(payload,'$.decode') decode,
        json_extract(payload,'$.engine') engine, json_extract(payload,'$.memory') memory,
        CASE WHEN json_extract(payload,'$.name') IN ({names}) THEN json_extract(payload,'$.name') ELSE 'other' END source,
        json_extract(payload,'$.count') n
        FROM diagnostics WHERE kind='performance' AND json_valid(payload)
        AND received_at >= unixepoch('{start}')*1000 AND received_at < unixepoch('{end}')*1000
    )
    SELECT platform,version,chip,variant,stage,outcome,channel,source,engine,memory,count(*) batches,sum(n) events,
        sum(CASE WHEN duration IN ('5000-14999','15000-59999','60000+') THEN n ELSE 0 END) slow,
        sum(CASE WHEN duration IN ({known}) THEN n ELSE 0 END) timed,
        sum(CASE WHEN recovery='memoryStop' THEN n ELSE 0 END) stops,
        sum(CASE WHEN ttft IN ({known}) THEN n ELSE 0 END) first,
        sum(CASE WHEN ttft='buffered' THEN n ELSE 0 END) buffered,
        sum(CASE WHEN prefill IN ({known}) THEN n ELSE 0 END) prefilled,
        sum(CASE WHEN decode IN ({known}) THEN n ELSE 0 END) decoded, {histogram}
    FROM stages WHERE typeof(n)='integer' AND n BETWEEN 1 AND 10000
    GROUP BY platform,version,chip,variant,stage,outcome,channel,source,engine,memory
    ORDER BY 1,2,3,4,5,6,7,8,9,10
    """


def completed(stage, outcome):
    return outcome == "success" or outcome in {
        "mailReply": {"drafted", "questions", "note", "noReply", "needsOwner"},
        "assistantSubmit": {"accepted"},
        "meetingAnswer": {"abstained"},
        "overnightPass": {"noActivity"},
    }.get(stage, ())


def clean(row):
    def known(key, allowed):
        return row[key] if row[key] in allowed else "other"
    version = row["version"] or ""
    family = known("chip", CHIPS)
    variant = known("variant", ["base", "pro", "max", "ultra"])
    chip = family if family == "other" or variant == "other" else f"{family} {variant}"
    return dict(platform=known("platform", ["mac", "ipad", "iphone"]),
                channel=known("channel", ["dev", "direct", "testflight", "appstore"]),
                version=version if isinstance(version, str) and re.fullmatch(r"\d+(?:\.\d+){1,2} \(\d+\)", version) else "other",
                hardware=chip, memory=known("memory", "lt8 8-15 16-23 24-31 32-63 64+".split()),
                source=known("source", SOURCES), engine=known("engine", ["mlx-serve", "mlx", "locals", "apple-foundation"]),
                stage=known("stage", OPERATIONS), outcome=known("outcome", OUTCOMES),
                completed=completed(row["stage"], row["outcome"]),
                histogram=[int(row[f"b{i}"]) for i in range(len(BUCKETS))],
                **{k: int(row[k]) for k in ("batches", "events", "slow", "timed", "stops", "first",
                                            "buffered", "prefilled", "decoded")})


def fetch(sql):
    response = subprocess.check_output(["wrangler", "d1", "execute", "banana-service-beta", "--env", "beta",
                                        "--remote", "--json", "--command", sql], cwd=ROOT / "Service",
                                       env=dict(os.environ, WRANGLER_SEND_METRICS="false"))
    result, = json.loads(response)
    if not result["success"]:
        raise RuntimeError("Beta query failed")
    return result["results"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--start", required=True)
    parser.add_argument("--end", required=True, help="Exclusive UTC date")
    args = parser.parse_args()
    sql = query(args.start, args.end)
    rows = [clean(row) for row in fetch(sql)]
    data = json.dumps(dict(start=args.start, end=args.end, observed=datetime.now(timezone.utc).isoformat(),
                           buckets=BUCKETS, rows=rows), indent=2)
    page = Path(__file__).with_suffix(".html").read_text().replace("__DATA__", data.replace("<", "\\u003c"))
    folder = OUTPUT / f"{args.start}_{args.end}"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "summary.json").write_text(data)
    (folder / "index.html").write_text(page)
    print(folder, sum(row["batches"] for row in rows), sum(row["events"] for row in rows))
