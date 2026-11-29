#!/bin/bash
# One-off iPad Simulator build for the Google OAuth review: Beta app (Mail) on the PRODUCTION Google project + service.
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/config.sh require
eval "$(python3 - <<'PY'
import os, re, shlex
t = open(os.path.expanduser('~/.config/banana/Local.xcconfig')).read()
v = dict(re.findall(r'^\s*([A-Z_]+)\s*=\s*(.*?)\s*$', t, re.M))
for k in ('BANANA_GOOGLE_CLIENT', 'BANANA_GOOGLE_SERVER_CLIENT', 'BANANA_SERVICE_HOST'):
    assert v.get(k), k
    print(f'PROD_{k}={shlex.quote(v[k])}')
PY
)"
xcodegen generate >/dev/null
banana_xcode -project Banana.xcodeproj -scheme BananaBeta -configuration Release \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/sim-review ARCHS=arm64 \
  BANANA_UNRELEASED=NO BANANA_LOCAL_EMAIL=YES BANANA_LOCAL_AI=YES \
  "BANANA_SOURCE_COMMIT=$(git rev-parse HEAD)" \
  "BANANA_GOOGLE_CLIENT_BETA=$PROD_BANANA_GOOGLE_CLIENT" \
  "BANANA_GOOGLE_SERVER_CLIENT_BETA=$PROD_BANANA_GOOGLE_SERVER_CLIENT" \
  "BANANA_SERVICE_HOST_BETA=$PROD_BANANA_SERVICE_HOST" \
  build
