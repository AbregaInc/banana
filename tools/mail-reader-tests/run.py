#!/usr/bin/env python3
"""Test the actual reader's asynchronous body handoff without the app service graph."""
import argparse, hashlib, json, os, shutil, subprocess, re, sys
from pathlib import Path
root=Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'tools'))
from mail_presentation import presentation_sources
p=argparse.ArgumentParser(description=__doc__);p.add_argument('--out',required=True,type=Path)
p.add_argument('--scratch-path',type=Path,default=root/'.build/mail-reader')
a=p.parse_args()
a.out.mkdir(parents=True,exist_ok=False);target=a.out/'Tests';target.mkdir()
paths = presentation_sources(root)
paths += [root/'Banana/Model/Mail'/name for name in ['MailAddress.swift','MailSource+NotYet.swift','MailFileName.swift','MailOutgoingDraft.swift']]
paths += [root/'Banana/Model/MailUI/Pure'/name for name in ['MailReaderModel.swift','MailReaderTime.swift','MailVerificationCode.swift','MailConversationFacts.swift','MailMessageDisplay.swift','MailAttachmentKind.swift','MailAttachmentText.swift','MailAttributedText.swift','MailBodyHTML.swift','MailPlainText.swift']]
paths += [root/'BananaTests/MailReaderModelTests.swift', root/'BananaTests/MailVerificationCodeTests.swift', root/'BananaTests/MailLinkTests.swift']
paths += [root/'BananaTests/MailSyncProgressTests.swift']
paths += [root/'Banana/Model/PermissionUpgrade.swift', root/'BananaTests/PermissionUpgradeTests.swift',
          root/'BananaTests/MailSenderImagesTests.swift']
for path in paths: shutil.copy2(path,target/path.name)
policy=root/'Banana/Model/Mail/MailSenderPolicy.swift'
s=policy.read_text()
(target/'MailSenderPolicyTarget.swift').write_text(s[s.index('import Foundation'):s.index('protocol MailSenderPolicyAPI:')])
opener=root/'Banana/Model/MailUI/Pure/MailComposerFiles.swift';s=opener.read_text().replace('#if !BANANA_PUBLIC\n', '').removesuffix('#endif\n');start=s.index('@MainActor\nfinal class MailAttachmentOpener')
(target/'MailAttachmentOpener.swift').write_text('import Foundation\nimport Combine\n'+s[start:])
(a.out/'source-sha256.json').write_text(json.dumps({str(p.relative_to(root)):hashlib.sha256(p.read_bytes()).hexdigest() for p in paths+[policy,opener]},indent=2))
(a.out/'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package=Package(name:"MailReaderChecks",platforms:[.macOS("26.0")],targets:[.testTarget(name:"MailReaderChecks",path:"Tests",swiftSettings:[.swiftLanguageMode(.v5)],linkerSettings:[.linkedFramework("SwiftUI")])])
''')
cmd=['swift','test','--package-path',str(a.out.resolve()),'-c','release','--jobs',os.environ.get('BUILD_JOBS') or str(os.cpu_count() or 4),'--scratch-path',str(a.scratch_path.resolve())]
with (a.out/'test.log').open('w') as f: r=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT)
log=(a.out/'test.log').read_text()
expected=sum(len(re.findall(r'(?m)^\s*func test\w+\(', path.read_text())) for path in paths if path.name.endswith('Tests.swift'))
passed=expected > 0 and r.returncode == 0 and f'Executed {expected} tests, with 0 failures' in log and not re.search(r'Test Case .* skipped',log)
(a.out/'status.json').write_text(json.dumps({'command':cmd,'exitCode':r.returncode,'passed':passed,'scope':'Reader correctness, not app or device performance acceptance'},indent=2))
print(f'Reader checks exited {r.returncode}: {a.out}/test.log');raise SystemExit(0 if passed else 1)
