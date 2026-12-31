#!/usr/bin/env python3
"""Compile actual Mail index/store sources with the project-pinned GRDB and run disk paging checks."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'tools'))
from performance_host import HostMonitor
pin = 'b83108d10f42680d78f23fe4d4d80fc88dab3212'
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out', required=True, type=Path)
parser.add_argument('--filter', help='Swift test name filter for focused correctness checks; not full-suite acceptance')
parser.add_argument('--grdb-checkout', type=Path)
parser.add_argument('--swiftsoup-checkout', type=Path)
parser.add_argument('--archive-input', type=Path, action='append', help='Replay input.html fixtures and export native output and sanitized HTML locally')
parser.add_argument('--scratch-path', type=Path, help='Reuse disposable compiler products; do not share with a concurrent run')
parser.add_argument('--body-replay', action='store_true', help='Run the fixed original-only and prepared disk-body replay')
parser.add_argument('--trec-fixture', type=Path, help='Include the native known-item search replay on a prepared public W3C fixture')
parser.add_argument('--ranked-fixture', type=Path, help='Disposable migrated Beta mailbox and first-query tasks')
args = parser.parse_args()
out = args.out.resolve()
if args.body_replay:
    args.filter = args.filter or 'MailBodyReplayTests'
if args.archive_input:
    if not out.is_relative_to(root / 'private'):
        parser.error('Keep archive replay outputs under private/')
    if any(not directory.is_dir() for directory in args.archive_input):
        parser.error('--archive-input must name a fixture directory')
    args.filter = args.filter or 'ArchiveReplayTests'
out.mkdir(parents=True, exist_ok=False)
target = out / 'Tests'
target.mkdir()
sources = [p for p in sorted((root / 'Banana/Model/Mail').glob('*.swift')) if p.name != 'MailVoiceCandidateSelector.swift'] + [
    root / 'Banana/Model/LiveFilter.swift',
    root / 'Banana/Model/RetryPause.swift',
    root / 'Banana/Model/PowerTrace.swift',
    root / 'Banana/Model/AppSupport.swift',
    root / 'Banana/Model/PersonalContextProfile.swift',
    root / 'Shared/SnapshotPersistence.swift',
    root / 'Shared/URLPath.swift',
    root / 'Banana/Pi/AssistantCalendarIdentity.swift',
    root / 'Banana/Pi/AssistantCalendarQuery.swift',
    root / 'Banana/Pi/AssistantFailure.swift',
    root / 'Banana/Pi/AssistantMailQuery.swift',
    root / 'Banana/Pi/AssistantSandboxRequest.swift',
]
sources += [root / 'Banana/Model/Mail/Testing/Hostile/MailHostileMessages.swift']
sources += [root / 'Banana/Model/Mail/Testing/MailLongReaderFixture.swift',
            root / 'tools/mail-index-tests/MailBodyReplayTests.swift']
if args.archive_input:
    sources += [root / 'BananaTests/MailHTMLPreparerTests.swift',
                root / 'tools/reports/mail-review/ArchiveReplayTests.swift']
else:
    sources += [root / 'BananaTests' / (name + '.swift') for name in ['AssistantMailQueryTests', 'MailSenderTests', 'MailAuthRulesTests', 'MailSyncProgressTests', 'MailLegacyMigrationTests', 'MailDraftDriverTests', 'MailReadBackoffTests', 'GmailMailboxSyncTests', 'MailSyncFillTests', 'MailSyncCheckpointTests', 'MailRemovalCoordinatorTests', 'GmailVerificationSyncTests', 'MailVerificationIndexTests', 'GmailReconcileSyncTests', 'MailReconcileIndexTests', 'GmailHistorySyncTests', 'MailHistoryIndexTests', 'MailRemovalRulesTests', 'MailHistoryRulesTests', 'GmailWireTests', 'MailIndexSchemaTests', 'MailIndexReaderTests', 'MailIndexWriterTests', 'MailMessageImporterTests', 'MailMIMETests', 'MailBlobStoreTests', 'MailHTMLPreparerTests', 'GmailPageLoaderTests', 'MailLiveSourceTests', 'MailLocalSearchTests', 'MailLocalSearchReference', 'MailGmailSearchTests', 'MailConversationReaderTests', 'GmailConversationLoaderTests', 'MailIntentStoreTests', 'OutboxRulesTests', 'GmailIntentDeliveryTests', 'MailActionCoordinatorTests', 'MailLabelCatalogTests']]
sources += [root / 'Banana/Model/MailUI/Pure' / name for name in [
    'MailAttachmentKind.swift', 'MailAttachmentText.swift', 'MailAttributedText.swift', 'MailBodyHTML.swift',
    'MailConversationFacts.swift', 'MailFace.swift', 'MailMessageDisplay.swift', 'MailPictureLoader.swift',
    'MailPlainText.swift', 'MailRichText.swift', 'MailRowDisplay.swift', 'MailScheduleCopy.swift',
    'MailSenderImages.swift', 'MailToastText.swift', 'MailActions.swift']]
sources += [root / 'BananaTests/CostBudget.swift']
if args.trec_fixture:
    sources.append(root / 'tools/search-eval/TRECMailTests.swift')
if args.ranked_fixture:
    sources.append(root / "tools/search-eval/RankedMailReplayTests.swift")
identities = {}
for source in sources:
    destination = target / source.name
    if destination.exists():
        raise SystemExit(f'Duplicate source filename: {source.name}')
    shutil.copy2(source, destination)
    identities[str(source.relative_to(root))] = hashlib.sha256(source.read_bytes()).hexdigest()
dependency = f'.package(url: "https://github.com/groue/GRDB.swift.git", revision: "{pin}")'
if args.grdb_checkout:
    checkout = args.grdb_checkout.resolve()
    revision = subprocess.check_output(['git', '-C', str(checkout), 'rev-parse', 'HEAD'], text=True).strip()
    clean = subprocess.run(['git', '-C', str(checkout), 'diff', '--quiet', 'HEAD']).returncode == 0
    if revision != pin or not clean:
        raise SystemExit('Local GRDB must match the clean project-pinned revision')
    dependency = f'.package(path: {json.dumps(str(checkout))})'
soup_pin = '18b80329749eca5ea29fc50211dca5c7eff5bfec'
soup_dependency = f'.package(url: "https://github.com/scinfu/SwiftSoup.git", revision: "{soup_pin}")'
if args.swiftsoup_checkout:
    checkout = args.swiftsoup_checkout.resolve()
    revision = subprocess.check_output(['git', '-C', str(checkout), 'rev-parse', 'HEAD'], text=True).strip()
    clean = subprocess.run(['git', '-C', str(checkout), 'diff', '--quiet', 'HEAD']).returncode == 0
    if revision != soup_pin or not clean:
        raise SystemExit('Local SwiftSoup must match the clean project-pinned revision')
    soup_dependency = f'.package(path: {json.dumps(str(checkout))})'
(out / 'source-sha256.json').write_text(json.dumps(identities, indent=2) + '\n')
(out / 'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "MailIndexChecks", platforms: [.macOS("26.0")],
    dependencies: [DEPENDENCY, SOUP_DEPENDENCY, MAIL_TANTIVY],
    targets: [.testTarget(name: "MailIndexChecks", dependencies: [.product(name: "MailTantivy", package: "MailTantivy"), .product(name: "GRDB", package: "GRDB.swift"), .product(name: "SwiftSoup", package: "SwiftSoup")],
        path: "Tests", swiftSettings: [.swiftLanguageMode(.v5), .define("MAIL_FIXTURES"), .define("MAIL_ENGINE_HARNESS")])])
'''.replace('MAIL_TANTIVY', f'.package(path: {json.dumps(str(root / "Packages/MailTantivy"))})').replace('SOUP_DEPENDENCY', soup_dependency).replace('DEPENDENCY', dependency))
command = ['swift', 'test', '--package-path', str(out), '-c', 'release', '--jobs', os.environ.get('BUILD_JOBS') or str(os.cpu_count() or 4)]
if args.scratch_path:
    command += ['--scratch-path', str(args.scratch_path.resolve())]
build_command = ['swift', 'build', '--build-tests', *command[2:]]
with (out / 'build.log').open('w') as log:
    build = subprocess.run(build_command, cwd=root, stdout=log, stderr=subprocess.STDOUT)
if build.returncode:
    (out / 'status.json').write_text(json.dumps({'buildCommand': build_command,
        'exitCode': build.returncode, 'tests': 0, 'status': 'unmeasured',
        'reason': 'Test build failed'}, indent=2) + '\n')
    raise SystemExit(2)
if args.body_replay:
    from profile_body import retain_bundle
    product_dir = Path(subprocess.check_output(['swift', 'build', '--show-bin-path', *command[2:]], text=True).strip())
    bundle, = product_dir.glob('*.xctest')
    (out / 'body-replay-build.json').write_text(json.dumps(retain_bundle(bundle, out), indent=2) + '\n')
command += ['--skip-build']
if args.filter:
    command += ['--filter', args.filter]
with (out / 'test.log').open('w') as log:
    environment = dict(os.environ, MAIL_RECONCILE_STATEMENTS_OUTPUT=str(out / "reconcile-statements.json"), MAIL_REMOVAL_REVIEW_BENCHMARK_OUTPUT=str(out / 'removal-review-benchmark.json'), MAIL_VERIFICATION_BENCHMARK_OUTPUT=str(out / 'verification-benchmark.json'), MAIL_RECONCILE_BENCHMARK_OUTPUT=str(out / 'reconcile-benchmark.json'), MAIL_HISTORY_INDEX_BENCHMARK_OUTPUT=str(out / 'history-index-benchmark.json'), MAIL_HISTORY_BENCHMARK_OUTPUT=str(out / 'history-benchmark.json'), MAIL_IMPORT_BENCHMARK_OUTPUT=str(out / 'import-benchmark.json'), MAIL_ACTION_BENCHMARK_OUTPUT=str(out / 'action-benchmark.json'), MAIL_SEARCH_BENCHMARK_OUTPUT=str(out / 'search-benchmark.json'), MAIL_INDEX_BENCHMARK_OUTPUT=str(out / 'benchmark.json'), MAIL_MIME_BENCHMARK_OUTPUT=str(out / 'mime-benchmark.json'), MAIL_HTML_BENCHMARK_OUTPUT=str(out / 'html-benchmark.json'))
    if args.trec_fixture:
        environment.update(TREC_MAIL_FIXTURE=str(args.trec_fixture.resolve()), TREC_MAIL_RULES=str(root / 'Shared/LiveFilterRules.json'),
                           TREC_MAIL_RESULTS=str(out / 'trec-native.json'))
    if args.ranked_fixture:
        environment.update(RANKED_MAIL_FIXTURE=str(args.ranked_fixture.resolve()), RANKED_MAIL_RESULTS=str(out / 'ranked-results.json'), TREC_MAIL_RULES=str(root / 'Shared/LiveFilterRules.json'))
    environment['MAIL_BODY_REPLAY_OUTPUT'] = str(out / 'body-replay.json')
    if args.archive_input:
        environment['MAIL_ARCHIVE_INPUTS'] = json.dumps([str(directory.resolve()) for directory in args.archive_input])
        environment['MAIL_ARCHIVE_OUTPUT'] = str(out / 'snapshots')
    process = subprocess.Popen(command, cwd=root, env=environment, stdout=log, stderr=subprocess.STDOUT)
    with HostMonitor(out / 'host.json', workload_pid=process.pid):
        exit_code = process.wait()
log = (out / 'test.log').read_text()
counts = [(int(a), int(b)) for a, b in re.findall(r'Executed (\d+) tests?, with (?:\d+ tests? skipped and )?(\d+) failures?', log)]
tests = max((a for a, _ in counts), default=0)
passed = exit_code == 0 and tests >= (1 if args.filter else 237) and not any(b for _, b in counts)
passed = passed and not re.search(r'Test Case .* skipped', log)
if args.body_replay or args.filter is None:
    passed = passed and (out / 'body-replay.json').is_file()
(out / 'status.json').write_text(json.dumps({'buildCommand': build_command, 'command': command, 'exitCode': exit_code,
    'tests': tests, 'status': 'pass' if passed else 'fail', 'grdbRevision': pin, 'swiftSoupRevision': soup_pin,
    'filter': args.filter, 'scope': 'Focused correctness only' if args.filter else 'Real disk index correctness; not integrated UI or performance acceptance'}, indent=2) + '\n')
print(f'Mail index checks {"pass" if passed else "fail"} ({tests} tests); {out / "test.log"}')
raise SystemExit(0 if passed else 1)
