# Assistant speech synthesis benchmark

Use the same English Assistant replies with the Mac's default
[AVSpeechSynthesizer buffer callback](https://developer.apple.com/documentation/avfaudio/avspeechsynthesizer/write%28_%3Atobuffercallback%3A%29)
and [Phonon 31M](https://huggingface.co/gradium/phonon-31m-en). Apple's API matches
the app's synthesizer, though the app plays the utterance while this test collects
buffers. Phonon uses the [Gradium runtime](https://github.com/gradium-ai/xn-ptts/blob/main/ptts-pyo3/README.md),
Apache 2.0 English Q8 weights, the checkpoint's default voice, two CPU threads,
all number rewrites and seed 42. No microphone, speaker or app launch is involved.

## Repeat on macOS

From the repo root on an English Apple silicon Mac with uv installed, choose
a fresh output folder for each run. Use the same system language, default
voice, machine and load when comparing versions.

```sh
python3 -B -m unittest discover -s tools/voice -p test_tts.py
tools/voice/tts/run.sh --output "private/voice-evidence/tts-$(date +%s)"
```

The tests need NumPy. The runner uses Python 3.11 wheels and downloads about
213 MB of pinned public model files to temporary storage. Set
`BANANA_TTS_MODELS` to keep verified weights between runs. After priming that
directory and the uv cache, use `UV_OFFLINE=1` with the same weights.
For strictly local execution, run `bench.py` in an environment with the
dependencies in `requirements.txt` and supply `--models` and `--output`.
Only the wrapper opts into `--download`. Pass `--model apple` or
`--model phonon` to isolate a provider. Each provider writes a JSON report.
An invalid waveform, checksum mismatch or missing callback stops the run.

To add an engine, implement `render(text)` returning monotonic delivery
timestamps, sample rates and one-dimensional float PCM buffers in order.
Record the settings and register the constructor in `providers`. New replies
go in `replies.json`. Keep the references fixed across providers. Changes to
the judge, normalization or timing definition require a suite version bump.

## Measurements

Each engine gets one initial request and three measured passes over 12 fixed
replies. Model initialization includes imports. The cold sample starts after
initialization and reflects the first request in this process. Warm first
buffer timing can look good even when the first buffer contains silence.
To estimate audible onset, calculate the minimum delay that lets every buffer
arrive before playback reaches it, then add the time to the first sample at
or above −40 dBFS. This omits the OS audio route and hardware latency.
Real-time factor divides time to the final PCM chunk by audio duration.

After synthesis, resample to 16 kHz and decode each reply independently with
[Whisper base.en](https://huggingface.co/ggerganov/whisper.cpp) on the CPU.
Count exact normalized matches against the reference and listed equivalent
number forms. Use the fewest edits against those alternatives, divided by
the original reference word count for round-trip WER. These scores combine
synthesis and recognition errors. They cannot establish naturalness,
pronunciation quality or whether people prefer a voice.

## First run

On macOS 27.2.1 arm64 with other work running, the 36 warm trials represented
12 distinct English texts. Both engines returned finite audio with no clipped samples.

| Metric | Apple default | Phonon 31M Q8 |
|---|---:|---:|
| Exact round trips | 30/36 | 33/36 |
| Word errors | 9/309 (2.91%) | 6/309 (1.94%) |
| Initialization ms | 154 | 103 |
| First request to first buffer ms, one sample | 808 | 46 |
| Warm first buffer p50 / p95 ms | 13 / 58 | 14 / 92 |
| Warm estimated onset p50 / p95 ms | 17 / 59 | 153 / 258 |
| Median real-time factor | 0.016 | 0.063 |

Whisper misspelled the contact name for both voices. It also omitted the
opening article on Apple's date reply. That single difference accounts
for the gap across all three passes. Keep the current app voice pending
blind listening tests, an iOS measurement of interruption and cancellation,
and a comparison with the actual iOS Phonon runtime. These Mac measurements
cover synthesis alone. They exclude question recognition and reply generation.
