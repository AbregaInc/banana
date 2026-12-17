from importlib.util import find_spec
import unittest
from unittest.mock import Mock, patch

import numpy as np

if __package__:
    from . import sov
else:
    import sov


class SOVInputTest(unittest.TestCase):
    def test_generation_turns_and_audio_expansion(self):
        tokenizer = Mock()
        tokenizer.apply_chat_template.return_value = [5, 258881, 6, 7]
        ids = sov.prompt_tokens(tokenizer, "Answer concisely", 3, "Summarize")
        self.assertEqual(ids, [5, 258881, 258881, 258881, 6, 7])
        tokenizer.apply_chat_template.assert_called_once_with([
            {"role": "system", "content": "Answer concisely"},
            {"role": "user", "content": [{"type": "audio"}, {"type": "text", "text": "Summarize"}]},
        ], tokenize=True, add_generation_prompt=True, enable_thinking=False, return_dict=False)

    def test_reject_missing_or_ambiguous_audio(self):
        tokenizer = Mock()
        for ids, count in [([5], 1), ([258881, 258881], 1), ([258881], 0)]:
            tokenizer.apply_chat_template.return_value = ids
            with self.subTest(ids=ids, count=count), self.assertRaises(ValueError):
                sov.prompt_tokens(tokenizer, "Transcribe", count)

    def test_reject_empty_multichannel_and_nonfinite_waveforms(self):
        for samples in [[], [[0, 1]], [np.nan], [np.inf]]:
            with self.subTest(samples=samples), self.assertRaises(ValueError):
                sov.encode_audio({}, samples)

    @unittest.skipUnless(find_spec("transformers"), "Requires WhisperFeatureExtractor")
    def test_frontend_pads_a_short_clip_to_full_whisper_window(self):
        mel = sov._frontend()(np.zeros(160, dtype=np.float32), sampling_rate=16000, return_tensors="np")
        self.assertEqual(mel.input_features.shape, (1, 128, 3000))
        np.testing.assert_allclose(mel.input_features, -1.5)


@unittest.skipUnless(find_spec("mlx"), "Requires MLX")
class SOVProjectionTest(unittest.TestCase):
    def test_stack_zero_pad_and_project_against_numpy(self):
        import mlx.core as mx

        def norm(x):
            return x / np.sqrt((x**2).mean(axis=-1, keepdims=True) + 1e-6)

        rng = np.random.default_rng(12)
        states = rng.normal(size=(1, 9, 2)).astype(np.float32)
        shapes = dict(ln_pre=16, linear_1=(6, 16), ln_mid=3, linear_2=(5, 3))
        params = {k: rng.normal(size=v).astype(np.float32) for k, v in shapes.items()}
        stacked = np.pad(states.flatten(), (0, 14)).reshape(2, 16)
        x = (norm(stacked) * params["ln_pre"]) @ params["linear_1"].T
        value, gate = np.split(x, 2, axis=-1)
        y = norm(value * gate / (1 + np.exp(-gate))) * params["ln_mid"]
        weights = {f"multi_modal_projector.{k}.weight": mx.array(v) for k, v in params.items()}
        actual = sov._project(weights, mx.array(states))
        np.testing.assert_allclose(np.asarray(actual), y @ params["linear_2"].T, atol=1e-5)

    def test_each_window_keeps_its_own_partial_final_token(self):
        import mlx.core as mx

        full = mx.ones((188, 5376))
        with patch.object(sov, "_whisper") as encoder, patch.object(sov, "_project", side_effect=[full, -full]):
            actual = sov.encode_audio({}, np.zeros(480000 + 2561))
        self.assertEqual([call.args[1].size for call in encoder.call_args_list], [480000, 2561])
        self.assertEqual(actual.shape, (190, 5376))
        self.assertEqual(actual[:, 0].tolist(), [1] * 188 + [-1] * 2)

    def test_reject_incompatible_or_nonfinite_embeddings(self):
        import mlx.core as mx

        with patch.object(sov, "_whisper"), patch.object(sov, "_project") as project:
            for value in [mx.zeros((1, 32)), mx.full((1, 5376), np.nan)]:
                project.return_value = value
                with self.assertRaises(ValueError):
                    sov.encode_audio({}, [0])
