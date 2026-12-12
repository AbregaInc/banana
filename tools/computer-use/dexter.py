from io import BytesIO
import json
import math
import os
from pathlib import Path


SIZE = (1280, 800)
STEPS = 10


def _point(x, y):
    return [min(max(round(value * extent), 0), extent - 1) for value, extent in zip((x, y), SIZE)]


def _predict(runner, image, instruction):
    from dexter_model.episode import ObservationHistory, TaskStatus, format_task_prompt, obs_history_native_offsets
    from dexter_server.config import COMPLETE_THRESHOLD, IMPOSSIBLE_THRESHOLD, PLAY_NUMBERS, PROMPT_DEVICE
    from dexter_server.runner import Fire

    if image.mode != "RGB" or image.size != SIZE or not instruction.strip():
        raise ValueError("Expected an RGB 1280x800 frame and a nonempty instruction")
    buffer = BytesIO()
    image.save(buffer, "JPEG", quality=50)
    jpeg = buffer.getvalue()
    task = format_task_prompt(instruction.strip(), PROMPT_DEVICE, *SIZE)
    config = runner.checkpoint
    offsets = obs_history_native_offsets(config.n_history_cursor_states, config.history_stride,
                                          config.control_hz, config.control_hz)
    history = ObservationHistory(offsets, input_frame_stride_ms=config.input_frame_stride_ms,
                                 frames_kept=STEPS * config.chunk_size + config.action_offset,
                                 control_hz=config.control_hz)
    steps = []

    def observe(x, y):
        frame = len(history)
        history.append(jpeg, [x / SIZE[0], y / SIZE[1], 0.0, 0.0, 0.0], frame, frame / config.control_hz)

    def finish(reason, point=None):
        raw = json.dumps({"reason": reason, "steps": steps}, allow_nan=False, separators=(",", ":"))
        return {"point": point, "raw": raw}

    for _ in range(config.action_offset):
        observe(*_point(0.5, 0.5))
    for step in range(STEPS):
        window = history.read_window(step * config.chunk_size, config.click_hold_ms)
        result = runner.run(Fire(window.frames, window.states, window.times, 0.0, task))
        if result.actions.shape != (config.chunk_size, 5):
            raise ValueError("Unexpected Dexter action shape")
        rows = result.actions.tolist()
        steps.append({"actions": rows, "pointer": result.pointer_xy, "status": result.task_status})
        for x, y, left, right, scroll in rows:
            if not all(math.isfinite(v) for v in (x, y, left, right, scroll)):
                raise ValueError("Non-finite Dexter prediction")
            if right > PLAY_NUMBERS.button_threshold or abs(scroll) >= PLAY_NUMBERS.scroll_threshold:
                return finish("other_gesture")
            point = _point(x, y)
            if left > PLAY_NUMBERS.button_threshold:
                return finish("left_down", point)
            observe(*point)
        terminal = TaskStatus.crossed(result.task_status, COMPLETE_THRESHOLD, IMPOSSIBLE_THRESHOLD)
        if terminal is not None:
            return finish(terminal.name.lower())
    return finish("limit")


def load(checkpoint: Path):
    os.environ["HF_HUB_OFFLINE"] = "1"
    import mlx.core as mx
    from dexter_model.episode import PixelSize
    from dexter_server.mlx_runner import MlxRunner
    from dexter_server.runner import require_model_dir

    runner = MlxRunner.load(require_model_dir(checkpoint.resolve()), mx.bfloat16, (PixelSize(*SIZE),))

    def predict(image, instruction: str):
        return _predict(runner, image, instruction)

    return predict
