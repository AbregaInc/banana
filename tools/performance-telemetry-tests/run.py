import argparse
from pathlib import Path
import shutil
import subprocess

root = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument('--out', required=True, type=Path)
args = parser.parse_args()
out = args.out.resolve()
target = out / 'Tests'
target.mkdir(parents=True, exist_ok=True)
for source in ['Banana/Model/DiagnosticOutbox.swift', 'Banana/Model/PerformanceSummary.swift', 'Banana/Model/PerformanceTelemetry.swift',
               'tools/performance-telemetry-tests/Stubs.swift', 'tools/performance-telemetry-tests/PerformanceTelemetryTests.swift']:
    shutil.copy2(root / source, target)
(out / 'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "PerformanceTelemetryChecks", platforms: [.macOS(.v14)],
 targets: [.testTarget(name: "PerformanceTelemetryChecks", path: "Tests", swiftSettings: [.swiftLanguageMode(.v5)])])
''')
raise SystemExit(subprocess.run(['swift', 'test', '--package-path', str(out), '--jobs', '4'], cwd=root).returncode)
