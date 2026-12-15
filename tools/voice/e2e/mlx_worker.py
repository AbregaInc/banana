import json
import os
from pathlib import Path
import re
import sys

os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
from mlx_lm import generate, load
from mlx_lm.sample_utils import make_sampler

MODEL_DIR = Path(sys.argv[1])
model, tokenizer = load(str(MODEL_DIR))

TOOL_CALL_RE = re.compile(r"<tool_call>(.*?)</tool_call>", re.DOTALL)
FUNC_RE = re.compile(r"<function=([^>\s]+)>(.*?)</function>", re.DOTALL)
PARAM_RE = re.compile(r"<parameter=([^>\s]+)>(.*?)</parameter>", re.DOTALL)
FENCE_RE = re.compile(r"^```(?:json)?\s*|\s*```$", re.DOTALL)
THINK_RE = re.compile(r"<think>.*?</think>", re.DOTALL)


def convert_messages(instructions, raw_messages):
    msgs = [{"role": "system", "content": instructions}]
    for m in raw_messages:
        role = m.get("role")
        if role == "user":
            msgs.append({"role": "user", "content": m.get("text", "")})
        elif role == "assistant":
            texts = []
            calls = []
            for part in m.get("content", []):
                if part.get("type") == "text":
                    texts.append(part.get("text", ""))
                elif part.get("type") == "toolCall":
                    raw_args = part.get("arguments", {})
                    if isinstance(raw_args, str):
                        try:
                            raw_args = json.loads(raw_args)
                        except Exception:
                            raw_args = {}
                    calls.append({
                        "id": part.get("id", "tc1"),
                        "type": "function",
                        "function": {
                            "name": part.get("name", ""),
                            "arguments": raw_args if isinstance(raw_args, dict) else {},
                        },
                    })
            msg = {"role": "assistant", "content": "\n".join(texts) or ""}
            if calls:
                msg["tool_calls"] = calls
            msgs.append(msg)
        elif role == "toolResult":
            msgs.append({"role": "tool", "name": m.get("toolName", ""), "content": m.get("text", "")})
    return msgs


def parse_output(raw_text, tools, response_schema=None):
    cleaned = THINK_RE.sub("", raw_text).strip()
    if response_schema and not tools:
        stripped = FENCE_RE.sub("", cleaned).strip()
        try:
            obj = json.loads(stripped)
            return {"content": [{"type": "text", "text": json.dumps(obj)}]}
        except Exception:
            m = re.search(r"\{.*\}", stripped, re.DOTALL)
            if m:
                try:
                    obj = json.loads(m.group(0))
                    return {"content": [{"type": "text", "text": json.dumps(obj)}]}
                except Exception:
                    pass
            return {"content": [{"type": "text", "text": stripped}]}
    tool_names = {t["name"] for t in tools}
    matches = TOOL_CALL_RE.findall(cleaned)
    calls = []
    for idx, block in enumerate(matches):
        body = block.strip()
        fn = FUNC_RE.search(body)
        if fn:
            name = fn.group(1).strip()
            params = {}
            for pname, pval in PARAM_RE.findall(fn.group(2)):
                val = pval.strip()
                try:
                    params[pname] = json.loads(val)
                except Exception:
                    params[pname] = val
            if name in tool_names:
                calls.append({"type": "toolCall", "id": f"qwen-{idx+1}", "name": name, "arguments": params})
            continue
        try:
            obj = json.loads(body)
            name = obj.get("name")
            args = obj.get("arguments", {})
            if isinstance(name, str) and name in tool_names and isinstance(args, dict):
                calls.append({"type": "toolCall", "id": f"qwen-{idx+1}", "name": name, "arguments": args})
        except Exception:
            pass
    if calls:
        return {"content": calls}
    text = TOOL_CALL_RE.sub("", cleaned).strip()
    return {"content": [{"type": "text", "text": text}]}


for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        req = json.loads(line)
        instructions = req.get("instructions", "")
        raw_tools = req.get("tools", [])
        response_schema = req.get("responseSchema")
        tools = [
            {
                "type": "function",
                "function": {
                    "name": t["name"],
                    "description": t.get("description", ""),
                    "parameters": t.get("parameters", {"type": "object", "properties": {}}),
                },
            }
            for t in raw_tools
        ]
        if response_schema and not tools:
            instructions += f"\nRespond with ONLY valid JSON matching this JSON schema:\n{json.dumps(response_schema)}"
        elif req.get("toolChoice") == "required" and len(tools) == 1:
            instructions += f"\nRespond ONLY by calling tool {tools[0]['function']['name']}."
        msgs = convert_messages(instructions, req.get("messages", []))
        prompt = tokenizer.apply_chat_template(
            msgs,
            tools=tools or None,
            add_generation_prompt=True,
            enable_thinking=False,
        )
        max_tokens = min(int(req.get("maxTokens", 512) or 512), 768)
        temp = float(req.get("temperature", 0.0) or 0.0)
        out = generate(model, tokenizer, prompt=prompt, max_tokens=max_tokens, sampler=make_sampler(temp=temp), verbose=False)
        print(json.dumps(parse_output(out, raw_tools, response_schema)), flush=True)
    except Exception as exc:
        print(json.dumps({"error": str(exc)}), flush=True)
