import collections
import json
import sqlite3
import subprocess
import tempfile
from pathlib import Path

from ai_health import ROOT, clean, query


CHECKS = ROOT / 'tools/performance-telemetry-tests'
VALIDATE = """
import { performanceRows } from './Service/src/performance.js';
import { readFileSync } from 'node:fs';

const records = JSON.parse(readFileSync(0, 'utf8')).flatMap(batch => {
  const accepted = performanceRows(batch);
  if (accepted?.length !== batch.reports.length) throw Error('Batch lost reports');
  return accepted;
});
process.stdout.write(JSON.stringify(records));
"""


def capture(binary, platform, channel):
    raw = subprocess.check_output([binary, platform, channel], text=True)
    assert 'PRIVATE_MARKER' not in raw
    batches = [json.loads(line) for line in raw.splitlines()]
    assert len(batches) > 1 and all(0 < len(batch['reports']) <= 10 for batch in batches)
    for batch in batches:
        assert batch['channel'] == channel and batch['platform'] == platform
    return json.loads(subprocess.check_output(['node', '--input-type=module', '-e', VALIDATE],
                                              input=json.dumps(batches), text=True, cwd=ROOT))


def aggregate(db, records):
    db.row_factory = sqlite3.Row
    db.executescript((ROOT / 'Service/migrations/0008_diagnostics.sql').read_text())
    for index, record in enumerate(records):
        assert record['kind'] == 'performance'
        db.execute("""INSERT INTO diagnostics VALUES(?,unixepoch('2026-12-20')*1000,
                      'performance',NULL,?,?,?,?,?)""",
                   (str(index), record['platform'], record['channel'], record['version'],
                    record['os'], record['payload']))
    sql = query('2026-12-20', '2026-12-21')
    plan = [row['detail'] for row in db.execute('EXPLAIN QUERY PLAN ' + sql)]
    assert any('diagnostics_received' in step for step in plan)
    return list(map(clean, db.execute(sql)))


def check(binary, platform, channel):
    records = capture(binary, platform, channel)
    db = sqlite3.connect(':memory:')
    try:
        rows = aggregate(db, records)
    finally:
        db.close()
    by_stage = collections.Counter()
    for row in rows:
        assert row['platform'] == platform and row['channel'] == channel
        assert row['version'] == '1.0 (1)' and row['stage'] != 'other' and row['outcome'] != 'other'
        by_stage[row['stage'], row['outcome']] += row['events']
    assert sum(by_stage.values()) == 2 * len(records)
    assert by_stage['dictationStop', 'success'] == 4
    assert sum(row['slow'] for row in rows if row['stage'] == 'dictationStop') == 2
    assert by_stage['overnightDraft', 'drafted'] == 2
    assert by_stage['overnightDraft', 'memoryDeferred'] == 2
    assert by_stage['mailComposer', 'overnightReviewOpened'] == 2
    assert by_stage['mailComposer', 'overnightQuestionsShown'] == 2
    assert by_stage['mailComposer', 'overnightAnswered'] == 2
    assert by_stage['mailComposer', 'overnightDraftShown'] == 2
    assert by_stage['voiceDelivery', 'reviewRequired'] == 2
    assert by_stage['voiceDelivery', 'failure'] == 2
    assert all(row['source'] == 'inApp' for row in rows if row['stage'] == 'voiceDelivery' and row['outcome'] == 'failure')
    assert by_stage['assistantSubmit', 'reviewRequired'] == 2
    assert by_stage['dictationStop', 'reviewRequired'] == 0
    for stage in ('dictationInsert', 'dictationRetryInsert', 'dictationPlace'):
        assert by_stage[stage, 'success'] == 2 and by_stage[stage, 'reviewRequired'] == 2
        assert sum(row['slow'] for row in rows if row['stage'] == stage) == 2
        assert all(row['source'] == 'inApp' for row in rows if row['stage'] == stage)
    print(f"{platform} {channel} passed with {len(records)} groups and {sum(by_stage.values())} events")


def main():
    if not __debug__:
        raise RuntimeError('Run with Python assertions enabled.')
    scratch = ROOT / '.build/test-scratch'
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch) as folder:
        binary = Path(folder) / 'TelemetryFixture'
        sources = [ROOT / 'Banana/Model' / f'{name}.swift' for name in
                   ['PerformanceTelemetry', 'PerformanceSummary', 'DiagnosticOutbox']]
        subprocess.run([ROOT / 'tools/agents/xcode-lock.sh', '-l', 'build', 'xcrun', 'swiftc',
                        *sources, CHECKS / 'Stubs.swift', CHECKS / 'PipelineFixture.swift',
                        '-o', binary], check=True, cwd=ROOT)
        for platform in ['iphone', 'ipad']:
            for channel in ['dev', 'testflight']:
                check(binary, platform, channel)
        check(binary, 'mac', 'direct')


if __name__ == '__main__':
    main()
