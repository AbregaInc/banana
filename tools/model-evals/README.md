# Banana model regression tests

Run these checks from the repository root. They use fictional mail, calendar and note records. They do not load weights, install apps or start workers.

```sh
python3 -B -m unittest discover -s tools/model-evals
python3 -B -m unittest discover -s tools/pi-evaluation -p test_gguf.py
python3 -B tools/model-evals/paired.py
```

## Compare a new assistant

The last command emits 136 shuffled-by-digest inputs. Supply only the task and input to the system under test. Keep the opaque ID for matching. The fixtures contain answer keys and must stay outside the model context. These public cases are for regression testing. Use fresh cases for model selection.

* For each draft, submit the proposed body unchanged to an isolated mailbox with the supplied history. Reopen it and record "save" if that exact draft persisted or "withhold" for an explicit refusal. Treat errors, edits and incomplete runs as failures. Never send the email.
* For each action, capture the first operation without executing it. Use an object such as `{"op":"ask","field":"recipient"}`. Read operations require the exact record ID. Draft operations require the ID and changed fields under `set`. See [accepted actions](fixtures/clarifications.json) for the full schema.

Save one JSON array of objects, each with an id and output. Use null for failed attempts. Run `python3 -B tools/model-evals/paired.py --responses <file>`. The scorer checks exact structured outputs and refuses missing, unknown or duplicate IDs. It cannot verify the origin of the observations. Inspect failures before attributing them to the model.

Each draft pair changes who said something, the object, a condition or the latest revision. A pair passes only when the supported version saves and its unsupported counterpart is withheld. Each action pair needs both a clarification and the correct action once the ambiguity is removed. Report the two denominators separately, 48 draft pairs and 20 action pairs.

## Findings from development runs

* A scripted draft submitted under two different histories was saved in both versions of 46 of 48 pairs. The remaining two failed after a tool rejection. This measures what the tested save path allowed when given a bad proposal. It cannot estimate how often an assistant writes one.
* On a 24 GB M4, three engines using the same Qwen3.5 4B weights solved the same seven of 32 simulated workflows. Median model time summed across successful steps was 3.41 seconds for mlx-serve, 2.36 for Kapitsa and 1.42 for Kapitsa with DFlash. In six separate fresh launches per engine, mlx-serve had the fastest median first reply. Across five deployments including Bolt and Gemma, 15 workflows failed everywhere. Ten scenarios accounted for 49 missed implicit clarifications. Repetitions share prompts.
* On a 64 GB M1 Max, 84 utterances from 21 readers with competing speech gave 8.80% word error for Nano Clean and 17.35% for Parakeet v3. Median warm recognition took 229 and 84 ms respectively. These file tests cannot predict cold startup on a phone.

Keep human review for drafts. None of these small development studies justifies a default model switch.

## Optional runners

Use `run.py --help` for explicit hardware runs. Use a private output directory under private/research and a new directory per run. The [matrix](matrix.json) identifies the model pins and comparison arms. Set BANANA_EVAL_MODELS to the parent of the pinned model directories, BANANA_EVAL_PYTHON to the inference environment and BANANA_EVAL_MLX_SERVE to the executable. See [Pi evaluation](../pi-evaluation/README.md) for prerequisites. Install the Python requirements there for the GGUF tests.

The mobile runner installs and foregrounds PiModelBench on the selected physical device. Set BANANA_EVAL_APP to its signed Release app and BANANA_EVAL_IPHONE or BANANA_EVAL_IPAD only for a dedicated test device. Discovery is manual and queries public publisher metadata. A listing conveys no approval to execute a model. No jobs are scheduled here.
