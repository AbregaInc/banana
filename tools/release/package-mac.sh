#!/bin/bash
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/release/lib.sh

[ $# -eq 5 ] || die "Usage: tools/release/package-mac.sh CHANNEL PLAN NOTES_FILE FEED_NOTES OUT"
channel=$1 plan=$2 notes=$3 feed_notes=$4 OUT=$5
STEP_TAG=${STEP_TAG:-p}
mac_package "$channel" "$plan" "$feed_notes" "$OUT"
mac_draft "$channel" "$plan" "$notes" "$OUT"
