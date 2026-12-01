#!/usr/bin/env python3
"""Does a build with no optional module still compile? Answered from the source, in a second.

    tools/modules/fences.py            list every place the no-module build would name a module's own type

Each module names, in Config/Modules.json, the types that exist only with it ("markers"). A build that
carries no module is compiled with every `BANANA_MODULE_*` and `BANANA_FEATURE_*` condition off, so any
line that is still compiled then and names one of those types is a compile error (the App Store app
carries no module). Conditions are evaluated with the modules and the developer-only flags off and everything
else on (so a debug-only line counts: the screenshot build is a Debug build); Email is
fenced by its own scheme and is not read here. The archive's `check-release.sh` finds the same
leftovers in the finished binary, minutes later.
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FOLDERS = ("Banana", "Shared", "BananaMac", "BananaWidget")
# Conditions no shipping build sets: a developer's (Pi, performance, stress) and the open-source export's
# (BANANA_PUBLIC). The App Store app, TestFlight and Beta are all built with them off.
DEVELOPMENT = {"PI_DEVELOPMENT", "BANANA_DEVELOPMENT", "PERFORMANCE_TESTING", "STRESS_DEVICE_AUDIT", "BANANA_PUBLIC"}


# Types that exist only with a module but are not in its release-check markers (those are the stores a binary
# is searched for): the ones the Assistant reaches for. Each is defined inside its module's own fence.
ALSO = {
    "food": ["MealEntry", "ResolvedFoodItem", "ExtractedFoodItem", "FoodTextExtractor", "FoodTextCaptureView",
             "AssistantNutrition", "AssistantNutritionSurface", "AssistantNutritionView"],
    "notes": ["VoiceNote"],
}


def owners(root: Path = ROOT) -> dict[str, str]:
    """Each type that exists only with a module -> that module's name."""
    map_ = json.loads((root / "Config/Modules.json").read_text())
    modules = {**map_["modules"], **{k: v for k, v in map_.get("features", {}).items() if isinstance(v, dict)}}
    found: dict[str, str] = {}
    for name, module in modules.items():
        if name == "email":
            continue
        for marker in module.get("markers", []):
            if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", marker):
                found[marker] = name
    for name, types in ALSO.items():
        for type_name in types:
            found[type_name] = name
    return found


def holds(expression: str) -> bool:
    """An `#if` condition with every module condition off and every other one on."""
    # os(iOS), canImport(X), targetEnvironment(simulator): one atom each, assumed on
    tokens = re.findall(r"&&|\|\||!|\(|\)|[A-Za-z_][A-Za-z0-9_]*\([^()]*\)|[A-Za-z_][A-Za-z0-9_]*|\S", expression)
    position = 0

    def peek() -> str | None:
        return tokens[position] if position < len(tokens) else None

    def take() -> str | None:
        nonlocal position
        position += 1
        return tokens[position - 1] if position <= len(tokens) else None

    def parse_or() -> bool:
        value = parse_and()
        while peek() == "||":
            take(); right = parse_and(); value = value or right
        return value

    def parse_and() -> bool:
        value = parse_not()
        while peek() == "&&":
            take(); right = parse_not(); value = value and right
        return value

    def parse_not() -> bool:
        if peek() == "!":
            take(); return not parse_not()
        if peek() == "(":
            take(); value = parse_or(); take(); return value
        symbol = take() or ""
        if symbol.startswith(("BANANA_MODULE_", "BANANA_FEATURE_")) or symbol in DEVELOPMENT:
            return False
        return True

    return parse_or()


def compiled_with_no_module(lines: list[str]) -> list[tuple[int, str]]:
    """(line number, code) for each line a build with every module off still compiles."""
    live: list[tuple[int, str]] = []
    stack: list[bool] = []      # whether the branch we are in is compiled
    taken: list[bool] = []      # whether an earlier branch of this #if was
    in_block = False
    for number, raw in enumerate(lines, 1):
        text = raw.strip()
        if text.startswith("#if"):
            outer = all(stack); value = holds(text[3:]); stack.append(value); taken.append(value and outer)
            continue
        if text.startswith("#elseif"):
            value = holds(text[7:]) and not taken[-1]; stack[-1] = value; taken[-1] = taken[-1] or value
            continue
        if text.startswith("#else"):
            stack[-1] = not taken[-1]
            continue
        if text.startswith("#endif"):
            stack.pop(); taken.pop()
            continue
        if not all(stack):
            continue
        code = raw
        if in_block:                                   # inside /* ... */ from an earlier line
            if "*/" not in code:
                continue
            code = code.split("*/", 1)[1]
            in_block = False
        while "/*" in code:                            # a comment that opens (and maybe closes) on this line
            before, rest = code.split("/*", 1)
            if "*/" in rest:
                code = before + rest.split("*/", 1)[1]
            else:
                code, in_block = before, True
                break
        code = code.split("//", 1)[0]
        if code.strip():
            live.append((number, code))
    return live


def violations(root: Path = ROOT) -> list[tuple[str, int, str, str]]:
    types = owners(root)
    pattern = re.compile(r"\b(" + "|".join(sorted(types, key=len, reverse=True)) + r")\b")
    found: list[tuple[str, int, str, str]] = []
    for folder in FOLDERS:
        for path in sorted((root / folder).rglob("*.swift")):
            for number, code in compiled_with_no_module(path.read_text().splitlines()):
                for match in pattern.finditer(code):
                    found.append((str(path.relative_to(root)), number, match.group(1), types[match.group(1)]))
    return found


def main() -> int:
    found = violations()
    for path, number, marker, module in found:
        print(f"{path}:{number}: {marker} is {module}'s, and this line is compiled with {module} off")
    print(f"{len(found)} place(s)" if found else "OK: nothing a no-module build compiles names a module's type")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
