# First-use dictation on a phone

This experiment installs and foregrounds a separate Pi Model Bench app on a designated physical
test device. Reserve that device for the run. The bundle identifier is shared with other Pi
benchmarks. Check that there is no other test installation or active use before starting.
Use a configured workspace with existing signing and a free storage reserve.

```sh
. tools/config.sh require
mkdir -p .build/test-scratch/cold
xcodegen generate --spec tools/voice/cold/project.yml --project .build/test-scratch/cold
banana_xcodebuild -project .build/test-scratch/cold/DictationBench.xcodeproj -scheme DictationBench -destination 'generic/platform=iOS' -configuration Release -derivedDataPath .build/phone-bench -quiet build
python3 -B -m unittest discover -s tools/voice/cold
python3 -B tools/voice/cold/run.py '<device-udid>' .build/phone-bench/Build/Products/Release-iphoneos/DictationBench.app private/research/voice/first-run --setup serial --repeats 1
```

Use one new output directory per attempt. Compare `serial` against `transfer` in both orders
with the same signed binary, phone, operating system, network and fixtures. Keep the device
cool and record any concurrent activity. Remove only the experiment's own test app and its
container between fresh setups and at the end. The runner removes its main weights. Its VAD
and vocabulary caches persist until that separate test container is removed. A fresh container
cannot guarantee a cold system compiler or network cache.

Read `manifest.json` and `trials.jsonl`. The setup row measures transfer and one recognizer
preparation. `readyMs` ends when preparation returns. The additional companion check and file
verification are outside that interval. Peak memory is sampled. The next row measures a new
process. Repeated trials rotate the order of full preparation, ordinary on-demand use and model
load without the silent warm-up. `--lead` supplies simulated silence in milliseconds. `bare`
installs without preparing the main recognizer. Keep this control separate.

Input uses six fixed synthesized PCM clips and does not use the microphone or any real conversation.
Report word errors, failures and medians by condition. Do not extrapolate these clips to natural
speech, a different device or tap-to-microphone latency.
