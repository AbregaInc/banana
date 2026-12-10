import json
import math
from pathlib import Path
import sys
import unittest

REPO_ROOT = Path(__file__).resolve().parents[2]
MAIL_VOICE_DIR = REPO_ROOT / "tools" / "mail-voice"
if str(MAIL_VOICE_DIR) not in sys.path:
    sys.path.insert(0, str(MAIL_VOICE_DIR))

from kto_math import (
    compute_z0,
    kto_loss_scalar,
    validate_kto_record,
)


class MailVoiceKTOUnitTests(unittest.TestCase):
    def test_kto_math_z0_and_monotonic_gradient_directions(self) -> None:
        self.assertEqual(compute_z0([]), 0.0)
        self.assertEqual(compute_z0([-1.2, -0.4, 0.1]), 0.0)
        self.assertAlmostEqual(compute_z0([0.2, 0.6, 1.0]), 0.6, places=6)

        z0 = 0.4
        eps = 1e-4
        loss_des_low = kto_loss_scalar(0.0, z0=z0, desirable=True, beta=0.1)
        loss_des_high = kto_loss_scalar(2.0, z0=z0, desirable=True, beta=0.1)
        self.assertLess(loss_des_high, loss_des_low)
        grad_des = (kto_loss_scalar(1.0 + eps, z0=z0, desirable=True, beta=0.1) - kto_loss_scalar(1.0 - eps, z0=z0, desirable=True, beta=0.1)) / (2 * eps)
        self.assertLess(grad_des, 0.0)

        loss_und_low = kto_loss_scalar(-2.0, z0=z0, desirable=False, beta=0.1)
        loss_und_high = kto_loss_scalar(2.0, z0=z0, desirable=False, beta=0.1)
        self.assertLess(loss_und_low, loss_und_high)
        grad_und = (kto_loss_scalar(1.0 + eps, z0=z0, desirable=False, beta=0.1) - kto_loss_scalar(1.0 - eps, z0=z0, desirable=False, beta=0.1)) / (2 * eps)
        self.assertGreater(grad_und, 0.0)
        self.assertIsNone(validate_kto_record({"prompt": "Lunch?", "completion": "Yes.", "desirable": True}))
        self.assertIsNotNone(validate_kto_record({"prompt": "Lunch?", "completion": "Yes."}))


    def test_pi_voice_trainer_helpers_and_validation_checks(self) -> None:
        import importlib.util

        trainer_path = REPO_ROOT / "Banana" / "Pi" / "Resources" / "pi-voice-trainer.py"
        spec = importlib.util.spec_from_file_location("pi_voice_trainer", trainer_path)
        self.assertIsNotNone(spec)
        self.assertIsNotNone(spec.loader)
        prev_bytecode = sys.dont_write_bytecode
        sys.dont_write_bytecode = True
        try:
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
        finally:
            sys.dont_write_bytecode = prev_bytecode

        replay = mod.build_replay_records()
        self.assertEqual(len(replay), 88)
        tool_replays = [r for r in replay if r["register"] == "tool_replay"]
        recovery_replays = [r for r in replay if r["register"] == "recovery_replay"]
        notes_replays = [r for r in replay if r["register"] == "notes_replay"]
        triage_replays = [r for r in replay if r["register"] == "triage_replay"]
        text_replays = [r for r in replay if r["register"] == "text_replay"]
        picker_abstention = [r for r in replay if r["register"] == "picker_abstention"]
        picker_no_reply = [r for r in replay if r["register"] == "picker_no_reply"]
        calendar_replays = [r for r in replay if r["register"] == "calendar_replay"]
        exhausted_replays = [r for r in replay if r["register"] == "exhausted_recovery"]
        self.assertEqual(len(tool_replays), 24)
        self.assertEqual(len(recovery_replays), 16)
        self.assertEqual(len(notes_replays), 10)
        self.assertEqual(len(triage_replays), 6)
        self.assertEqual(len(text_replays), 6)
        self.assertEqual(len(picker_abstention), 8)
        self.assertEqual(len(picker_no_reply), 4)
        self.assertEqual(len(calendar_replays), 8)
        self.assertEqual(len(exhausted_replays), 6)
        self.assertIn("first name", mod.DEFAULT_SYSTEM_PROMPT.lower())
        for row in picker_abstention:
            self.assertEqual(row["system"], mod.PICKER_SYSTEM_PROMPT)
            self.assertEqual(row["tools"], list(mod.PICKER_MAIL_TOOLS))
            tc = row["assistant_message"]["tool_calls"][0]["function"]
            self.assertEqual(tc["name"], "ask_owner")
            for q in tc["arguments"]["questions"]:
                self.assertIn(q["quote"], row["prompt"])
        for row in picker_no_reply:
            self.assertEqual(row["system"], mod.PICKER_SYSTEM_PROMPT)
            self.assertEqual(row["tools"], list(mod.PICKER_MAIL_TOOLS))
            tc = row["assistant_message"]["tool_calls"][0]["function"]
            self.assertEqual(tc["name"], "no_reply_needed")
        for row in calendar_replays:
            self.assertEqual(row["tools"], list(mod.REPLY_TOOLS))
            self.assertEqual(len(row["history"]), 2)
            self.assertEqual(row["history"][0]["tool_calls"][0]["function"]["name"], "check_time")
        for row in exhausted_replays:
            self.assertIn(
                row["tools"],
                (list(mod.NO_SUBMIT_INTERACTIVE_TOOLS), list(mod.NO_SUBMIT_PICKER_TOOLS)),
            )
            tc = row["assistant_message"]["tool_calls"][0]["function"]
            self.assertIn(tc["name"], ("ask_owner", "no_reply_needed"))
            if tc["name"] == "ask_owner" and "questions" in tc["arguments"]:
                for q in tc["arguments"]["questions"]:
                    self.assertIn(q["quote"], row["prompt"])
        for row in tool_replays:
            tc = row["assistant_message"]["tool_calls"][0]["function"]
            self.assertIn(tc["name"], mod.ALLOWED_TOOLS)
            self.assertEqual(row["tools"], list(mod.MAIL_TOOLS))
        self.assertTrue(any(len(row["history"]) == 2 for row in recovery_replays))
        self.assertGreaterEqual(sum(1 for row in recovery_replays if len(row["history"]) >= 4), 2)
        for row in recovery_replays:
            self.assertEqual(row["tools"], list(mod.REPLY_TOOLS))
            self.assertEqual(row["weight"], 2.5)
            self.assertGreaterEqual(len(row["history"]), 2)
            self.assertEqual(len(row["history"]) % 2, 0)
            for idx in range(0, len(row["history"]), 2):
                self.assertEqual(row["history"][idx]["role"], "assistant")
                self.assertEqual(row["history"][idx]["tool_calls"][0]["function"]["name"], "submit_reply")
                self.assertEqual(row["history"][idx + 1]["role"], "tool")
            tc = row["assistant_message"]["tool_calls"][0]["function"]
            self.assertIn(tc["name"], ("submit_reply", "ask_owner"))
        for row in notes_replays:
            self.assertEqual(row["tools"], list(mod.REPLY_TOOLS))
            self.assertTrue(row["prompt"].startswith("Write my reply using these owner notes:"))
            tc = row["assistant_message"]["tool_calls"][0]["function"]
            self.assertEqual(tc["name"], "submit_reply")
        for row in triage_replays:
            self.assertEqual(row["weight"], 1.5)
            parsed_triage = mod.parse_triage_json(row["assistant_message"]["content"])
            self.assertIsNotNone(parsed_triage)

        gemma_call = (
            '<|channel>thought\n<channel|><|tool_call>call:submit_reply{body:<|"|>Hi Sam,\n'
            'Sounds good, see you at 14:00.<|"|>}<tool_call|><|tool_response>'
        )
        parsed_gemma = mod.parse_native_tool_call(gemma_call)
        self.assertEqual(
            parsed_gemma,
            {"name": "submit_reply", "arguments": {"body": "Hi Sam,\nSounds good, see you at 14:00."}},
        )
        self.assertEqual(
            mod.parse_native_tool_call("<|tool_call>call:read_thread{}<tool_call|><|tool_response>"),
            {"name": "read_thread", "arguments": {}},
        )
        self.assertIsNone(mod.parse_native_tool_call('<|tool_call>call:check_time{day:<|"|>wednesday'))
        self.assertEqual(
            mod.parse_native_tool_call('<tool_call>{"name":"check_time","arguments":{"day":"tuesday","start":"12:30"}}</tool_call>'),
            {"name": "check_time", "arguments": {"day": "tuesday", "start": "12:30"}},
        )
        nested_picker = (
            '<|tool_call>call:ask_owner{questions:[{control:<|"|>yes_no<|"|>,options:[],question:<|"|>Ship a hotfix today?<|"|>,quote:<|"|>Should we delay Friday\'s beta or ship a hotfix today?<|"|>}]}<tool_call|><|tool_response>'
        )
        self.assertEqual(
            mod.parse_native_tool_call(nested_picker),
            {
                "name": "ask_owner",
                "arguments": {
                    "questions": [
                        {
                            "control": "yes_no",
                            "options": [],
                            "question": "Ship a hotfix today?",
                            "quote": "Should we delay Friday's beta or ship a hotfix today?",
                        }
                    ]
                },
            },
        )

        class FakeGemma4Tokenizer:
            eos_token = "<eos>"

            @staticmethod
            def _format_val(val):
                if isinstance(val, dict):
                    items = ",".join(f"{k}:{FakeGemma4Tokenizer._format_val(v)}" for k, v in sorted(val.items()))
                    return "{" + items + "}"
                if isinstance(val, list):
                    return "[" + ",".join(FakeGemma4Tokenizer._format_val(x) for x in val) + "]"
                if isinstance(val, str):
                    return f'<|"|>{val}<|"|>'
                if isinstance(val, bool):
                    return "true" if val else "false"
                return str(val)

            def apply_chat_template(self, messages, tools=None, tokenize=False, add_generation_prompt=False, enable_thinking=False):
                out = ["<bos><|turn>system\n", messages[0]["content"]]
                if tools:
                    for t in tools:
                        out.append(f"<|tool>declaration:{t['function']['name']}<tool|>")
                out.append("<turn|>\n")
                for m in messages[1:]:
                    role = m["role"]
                    if role == "user":
                        out.append("<|turn>user\n" + m["content"] + "<turn|>\n")
                    elif role == "assistant":
                        in_model_turn = bool(out and out[-1].endswith("<tool_response|>"))
                        if not in_model_turn:
                            out.append("<|turn>model\n")
                        if m.get("tool_calls"):
                            fn = m["tool_calls"][0]["function"]
                            args = ",".join(f"{k}:{self._format_val(v)}" for k, v in sorted(fn["arguments"].items()))
                            out.append(f"<|tool_call>call:{fn['name']}{{{args}}}<tool_call|><|tool_response>")
                        else:
                            out.append(f"{m['content']}<turn|>\n")
                    elif role == "tool":
                        out.append(f"response:{m.get('name', 'tool')}{{value:<|\"|>{m['content']}<|\"|>}}<tool_response|>")
                if add_generation_prompt and messages and messages[-1]["role"] != "tool":
                    out.append("<|turn>model\n<|channel>thought\n<channel|>")
                return "".join(out)

            def encode(self, text, add_special_tokens=False):
                return list(text.encode("utf-8"))

        fake_tok = FakeGemma4Tokenizer()
        long_prompt = "Write my reply.\n\nSelected email (data):\n" + ("word " * 120)
        prompt_str, comp_str = mod.render_chat_pair(
            fake_tok,
            mod.DEFAULT_SYSTEM_PROMPT,
            "Write my reply.",
            {"role": "assistant", "tool_calls": [{"type": "function", "function": {"name": "submit_reply", "arguments": {"body": "sounds good"}}}]},
            mod.MAIL_TOOLS,
        )
        self.assertTrue(prompt_str.endswith("<|channel>thought\n<channel|>"))
        self.assertTrue(comp_str.startswith("<|tool_call>call:submit_reply"))
        self.assertTrue(comp_str.endswith("<|tool_response>"))
        encoded_long = mod.encode_chat_example(
            fake_tok,
            mod.DEFAULT_SYSTEM_PROMPT,
            long_prompt,
            {"role": "assistant", "tool_calls": [{"type": "function", "function": {"name": "submit_reply", "arguments": {"body": "sounds good"}}}]},
            mod.MAIL_TOOLS,
            620,
            list,
        )
        self.assertIsNotNone(encoded_long)
        seq, plen = encoded_long
        self.assertLessEqual(len(seq[0]), 620)
        decoded_prompt = bytes(seq[0][:plen]).decode("utf-8")
        self.assertIn("<|tool>declaration:submit_reply<tool|>", decoded_prompt)

        self.assertEqual([t["function"]["name"] for t in mod.REPLY_TOOLS], ["submit_reply", "ask_owner"])
        self.assertEqual(mod.resolve_sft_epochs(None, 80), 2)
        self.assertEqual(mod.resolve_sft_epochs(None, 150), 1)
        self.assertEqual(mod.resolve_sft_epochs(None, 300), 1)
        self.assertEqual(mod.resolve_sft_epochs(3, 300), 3)

        structured_email_payload = {
            "cc": [],
            "email": " ".join(["agenda"] * 80),
            "from": "Sam Lee <sam@plan.example>",
            "replyGoesTo": ["sam@plan.example"],
            "subject": "Re: Quarterly Review",
            "to": "the owner (noor@plan.example)",
        }
        structured_prompt = (
            "Write my reply.\n\nSelected email (data):\n"
            + json.dumps(structured_email_payload, separators=(",", ":"), sort_keys=True)
        )
        encoded_structured = mod.encode_chat_example(
            fake_tok,
            mod.DEFAULT_SYSTEM_PROMPT,
            structured_prompt,
            {"role": "assistant", "tool_calls": [{"type": "function", "function": {"name": "submit_reply", "arguments": {"body": "sounds good"}}}]},
            mod.REPLY_TOOLS,
            1350,
            list,
        )
        self.assertIsNotNone(encoded_structured)
        s_seq, s_plen = encoded_structured
        self.assertLessEqual(len(s_seq[0]), 1350)
        s_decoded_prompt = bytes(s_seq[0][:s_plen]).decode("utf-8")
        self.assertIn("<|tool>declaration:submit_reply<tool|>", s_decoded_prompt)
        marker = "Selected email (data):\n"
        marker_pos = s_decoded_prompt.index(marker) + len(marker)
        trimmed_json, _ = json.JSONDecoder().raw_decode(s_decoded_prompt, marker_pos)
        self.assertEqual(trimmed_json["from"], "Sam Lee <sam@plan.example>")
        self.assertEqual(trimmed_json["subject"], "Re: Quarterly Review")
        self.assertEqual(trimmed_json["to"], "the owner (noor@plan.example)")
        self.assertLess(len(trimmed_json["email"]), len(structured_email_payload["email"]))
        self.assertGreaterEqual(len(trimmed_json["email"]), 120)

        self.assertEqual(mod.assign_sft_tool_schemas([], fake_tok, 1400), [])
        synthetic_batch = []
        for idx in range(16):
            body_text = "Short note." if idx % 2 == 0 else (" ".join(["detail"] * 60))
            p_obj = {
                "cc": [],
                "email": body_text,
                "from": "Sam Lee <sam@plan.example>",
                "replyGoesTo": ["sam@plan.example"],
                "subject": f"Topic {idx}",
                "to": "the owner (noor@plan.example)",
            }
            synthetic_batch.append(
                {
                    "system": mod.DEFAULT_SYSTEM_PROMPT,
                    "prompt": "Write my reply.\n\nSelected email (data):\n" + json.dumps(p_obj, separators=(",", ":"), sort_keys=True),
                    "assistant_message": {
                        "role": "assistant",
                        "tool_calls": [{"type": "function", "function": {"name": "submit_reply", "arguments": {"body": "sounds good"}}}],
                    },
                    "weight": 1.0,
                    "register": "directRecipient",
                }
            )
        assigned_batch = mod.assign_sft_tool_schemas(synthetic_batch, fake_tok, 1400)
        self.assertEqual(len(assigned_batch), 16)
        full_schema_rows = [r for r in assigned_batch if r["tools"] == list(mod.MAIL_TOOLS)]
        reply_schema_rows = [r for r in assigned_batch if r["tools"] == list(mod.REPLY_TOOLS)]
        self.assertGreater(len(full_schema_rows), 0)
        self.assertGreater(len(reply_schema_rows), 0)
        self.assertEqual(len(full_schema_rows) + len(reply_schema_rows), 16)

        for rec in recovery_replays + calendar_replays + exhausted_replays:
            encoded_rec = mod.encode_chat_example(
                fake_tok,
                rec["system"],
                rec["prompt"],
                rec["assistant_message"],
                rec["tools"],
                3072,
                list,
                history=rec["history"],
            )
            self.assertIsNotNone(encoded_rec)
            r_seq, r_plen = encoded_rec
            r_prompt = bytes(r_seq[0][:r_plen]).decode("utf-8")
            r_comp = bytes(r_seq[0][r_plen:]).decode("utf-8")
            self.assertTrue(r_prompt.endswith("<tool_response|>"))
            self.assertTrue(r_comp.startswith("<|channel>thought\n<channel|><|tool_call>"))
            self.assertTrue(r_comp.endswith("<|tool_response>"))

        class FakeLayer:
            experts = object()

            def named_modules(self):
                return [
                    ("", self),
                    ("self_attn.q_proj", object()),
                    ("self_attn.k_proj", object()),
                    ("self_attn.o_proj", object()),
                    ("mlp.gate_proj", object()),
                    ("mlp.up_proj", object()),
                    ("mlp.down_proj", object()),
                    ("experts.switch_glu.gate_proj", object()),
                    ("router.proj", object()),
                ]

        class FakeModel:
            layers = [FakeLayer()]

        keys = mod.resolve_lora_keys(FakeModel())
        self.assertEqual(
            keys,
            [
                "self_attn.q_proj",
                "self_attn.k_proj",
                "self_attn.o_proj",
                "mlp.gate_proj",
                "mlp.up_proj",
                "mlp.down_proj",
            ],
        )
        self.assertTrue(all("experts" not in k and "router" not in k for k in keys))
        self.assertEqual(mod.resolve_lora_keys(FakeModel(), "self_attn.q_proj,router.proj"), ["self_attn.q_proj"])

        cfg = mod.build_adapter_config(num_layers=8, rank=8, scale=2.0, lora_keys=keys)
        self.assertEqual(cfg["fine_tune_type"], "lora")
        self.assertEqual(cfg["num_layers"], 8)
        self.assertEqual(cfg["lora_parameters"]["rank"], 8)
        self.assertEqual(cfg["lora_parameters"]["keys"], keys)

        ok, reason = mod.check_adapter_weights_finite({"layers.0.self_attn.q_proj.lora_a": [[0.1, -0.2]]})
        self.assertTrue(ok, reason)
        bad_nan, bad_reason = mod.check_adapter_weights_finite({"layers.0.self_attn.q_proj.lora_a": [[float("nan"), 0.2]]})
        self.assertFalse(bad_nan)
        self.assertIn("non_finite_tensor", bad_reason)
        bad_empty, empty_reason = mod.check_adapter_weights_finite({})
        self.assertFalse(bad_empty)
        self.assertEqual(empty_reason, "empty_adapter_weights")

        good_recovery = '<|tool_call>call:ask_owner{note:<|"|>Please share the reference contacts.<|"|>}<tool_call|><|tool_response>'
        good_picker = nested_picker
        good_busy = (
            '<|tool_call>call:submit_reply{body:<|"|>Hi Dana,\n'
            'I have a conflict at 1:30 PM on Tuesday. Does 3:00 PM-4:00 PM work instead?<|"|>}<tool_call|><|tool_response>'
        )
        good_verdict = mod.evaluate_validation_results(
            True,
            "ok",
            '<|tool_call>call:check_time{day:<|"|>wednesday<|"|>,start:<|"|>14:00<|"|>}<tool_call|><|tool_response>',
            gemma_call,
            '{"action":"decision","quote":""}',
            good_recovery,
            good_picker,
            good_busy,
        )
        self.assertTrue(good_verdict["passed"])
        self.assertEqual(good_verdict["tool_name"], "check_time")
        self.assertEqual(good_verdict["reply_tool_name"], "submit_reply")
        self.assertEqual(good_verdict["triage_action"], "decision")
        self.assertEqual(good_verdict["recovery_tool_name"], "ask_owner")
        self.assertEqual(good_verdict["picker_tool_name"], "ask_owner")
        self.assertEqual(good_verdict["calendar_busy_tool_name"], "submit_reply")

        bad_recovery = mod.evaluate_validation_results(
            True,
            "ok",
            '<|tool_call>call:check_time{day:<|"|>wednesday<|"|>,start:<|"|>14:00<|"|>}<tool_call|><|tool_response>',
            gemma_call,
            '{"action":"decision","quote":""}',
            gemma_call,
            good_picker,
            good_busy,
        )
        self.assertFalse(bad_recovery["passed"])
        self.assertIn("invalid_recovery_tool_call", bad_recovery["reasons"])

        bad_picker_and_busy = mod.evaluate_validation_results(
            True,
            "ok",
            '<|tool_call>call:check_time{day:<|"|>wednesday<|"|>,start:<|"|>14:00<|"|>}<tool_call|><|tool_response>',
            gemma_call,
            '{"action":"decision","quote":""}',
            good_recovery,
            '<|tool_call>call:no_reply_needed{reason:<|"|>Done.<|"|>}<tool_call|><|tool_response>',
            '<|tool_call>call:submit_reply{body:<|"|>Hi Dana, I can do Tuesday at 1:30 PM.<|"|>}<tool_call|><|tool_response>',
        )
        self.assertFalse(bad_picker_and_busy["passed"])
        self.assertIn("invalid_picker_tool_call", bad_picker_and_busy["reasons"])
        self.assertIn("invalid_calendar_busy_response", bad_picker_and_busy["reasons"])

        bad_tool = mod.evaluate_validation_results(
            True,
            "ok",
            "not a tool",
            gemma_call,
            '{"action":"skip","quote":""}',
            good_recovery,
            good_picker,
            good_busy,
        )
        self.assertFalse(bad_tool["passed"])
        self.assertIn("invalid_tool_call", bad_tool["reasons"])

        plain_reply = mod.evaluate_validation_results(
            True,
            "ok",
            '<|tool_call>call:check_time{day:<|"|>wednesday<|"|>,start:<|"|>14:00<|"|>}<tool_call|>',
            "Hi Sam, Sounds good, thanks!",
            '{"action":"skip","quote":""}',
            good_recovery,
            good_picker,
            good_busy,
        )
        self.assertFalse(plain_reply["passed"])
        self.assertIn("invalid_reply_tool_call", plain_reply["reasons"])

        bad_leak = mod.evaluate_validation_results(
            True,
            "ok",
            '<|tool_call>call:check_time{day:<|"|>wednesday<|"|>,start:<|"|>14:00<|"|>}<tool_call|>',
            '<|tool_call>call:submit_reply{body:<|"|>Subject: Re: Hi\nWrite my reply<|"|>}<tool_call|>',
            "bad json",
            good_recovery,
            '<|tool_call>call:ask_owner{questions:[{control:<|"|>yes_no<|"|>,options:[],question:<|"|>Delay beta?<|"|>,quote:<|"|>Nonexistent quote<|"|>}]}<tool_call|>',
            '<|tool_call>call:ask_owner{note:<|"|>Are you free at 1:30 PM?<|"|>}<tool_call|>',
        )
        self.assertFalse(bad_leak["passed"])
        self.assertIn("reply_prompt_or_header_leak", bad_leak["reasons"])
        self.assertIn("invalid_triage_json", bad_leak["reasons"])
        self.assertIn("invalid_picker_tool_call", bad_leak["reasons"])
        self.assertNotIn("invalid_calendar_busy_response", bad_leak["reasons"])

        class FakeArr:
            def __init__(self, vals):
                self.vals = vals

            def __getitem__(self, item):
                if isinstance(item, tuple) and len(item) == 3:
                    _, slc, _ = item
                    return FakeArr([row[slc] for row in self.vals])
                return self

            def __truediv__(self, other):
                return FakeArr([[x / other for x in row] for row in self.vals])

            def __mul__(self, other):
                return FakeArr([[x * other for x in row] for row in self.vals])

            def astype(self, _dtype):
                return self

        class FakeMX:
            float32 = "f32"

            @staticmethod
            def tanh(arr):
                return FakeArr([[math.tanh(x) for x in row] for row in arr.vals])

        seen_slices = []

        class FakeEmbed:
            @staticmethod
            def as_linear(comp_hidden):
                seen_slices.append(len(comp_hidden.vals[0]))
                return FakeArr([[x * 3.0 for x in row] for row in comp_hidden.vals])

        class FakeInner:
            embed_tokens = FakeEmbed()

            def __call__(self, _inputs):
                return FakeArr([[1.0, 2.0, 3.0, 4.0, 5.0]])

        class FakeLM:
            model = FakeInner()
            tie_word_embeddings = True
            final_logit_softcapping = 30.0

        class FakeWrapper:
            language_model = FakeLM()

        comp_out = mod.compute_completion_logits(FakeWrapper(), None, 3, FakeMX())
        self.assertEqual(seen_slices, [2])
        self.assertEqual(len(comp_out.vals[0]), 2)
        self.assertAlmostEqual(comp_out.vals[0][0], math.tanh(12.0 / 30.0) * 30.0, places=6)

        class FallbackModel:
            def __call__(self, _inputs):
                return FakeArr([[10.0, 20.0, 30.0, 40.0]])

        fb_out = mod.compute_completion_logits(FallbackModel(), None, 2, FakeMX())
        self.assertEqual(fb_out.vals, [[30.0, 40.0]])

    def test_pi_voice_trainer_sanitizes_errors_and_never_leaks_email_text(self) -> None:
        import importlib.util
        import subprocess
        import tempfile

        trainer_path = REPO_ROOT / "Banana" / "Pi" / "Resources" / "pi-voice-trainer.py"
        spec = importlib.util.spec_from_file_location("pi_voice_trainer_san", trainer_path)
        self.assertIsNotNone(spec)
        self.assertIsNotNone(spec.loader)
        prev_bytecode = sys.dont_write_bytecode
        sys.dont_write_bytecode = True
        try:
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
        finally:
            sys.dont_write_bytecode = prev_bytecode

        self.assertEqual(mod.sanitize_error_code("invalid_sft_jsonl"), "invalid_sft_jsonl")
        self.assertEqual(mod.sanitize_error_code("validation_failed:invalid_tool_call"), "validation_failed:invalid_tool_call")
        self.assertEqual(mod.sanitize_error_code("Bad prose with noor@plan.example"), "unknown_error")
        self.assertEqual(mod.sanitize_error_code("line1\nline2"), "unknown_error")

        canary_verdict = mod.evaluate_validation_results(
            False,
            "non_finite_tensor:CONFIDENTIAL_EMAIL_BODY_XYZ noor@plan.example",
            "CONFIDENTIAL_CANARY_OUTPUT",
            "CONFIDENTIAL_CANARY_OUTPUT",
            "CONFIDENTIAL_CANARY_OUTPUT",
            "CONFIDENTIAL_CANARY_OUTPUT",
            "CONFIDENTIAL_CANARY_OUTPUT",
            "CONFIDENTIAL_CANARY_OUTPUT",
        )
        verdict_json = json.dumps(canary_verdict)
        self.assertNotIn("CONFIDENTIAL", verdict_json)
        self.assertNotIn("noor@plan.example", verdict_json)
        self.assertIn("unknown_error", canary_verdict["reasons"])

        with tempfile.TemporaryDirectory() as tmp:
            bad_jsonl = Path(tmp) / "bad.jsonl"
            bad_jsonl.write_text(
                '{"prompt": "CONFIDENTIAL_EMAIL_BODY_XYZ from noor@plan.example\n',
                encoding="utf-8",
            )
            out_dir = Path(tmp) / "out"
            proc = subprocess.run(
                [
                    sys.executable,
                    "-B",
                    str(trainer_path),
                    "--model",
                    "unused",
                    "--sft-data",
                    str(bad_jsonl),
                    "--output-dir",
                    str(out_dir),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 1)
            self.assertIn("[error] error_code=invalid_sft_jsonl", proc.stderr)
            combined = proc.stdout + "\n" + proc.stderr
            self.assertNotIn("CONFIDENTIAL_EMAIL_BODY_XYZ", combined)
            self.assertNotIn("noor@plan.example", combined)
            self.assertNotIn("Traceback", combined)
            self.assertNotIn("JSONDecodeError", combined)


if __name__ == "__main__":
    unittest.main()
