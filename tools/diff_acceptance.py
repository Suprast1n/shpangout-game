#!/usr/bin/env python3
"""Сравнение двух прогонов headless-приёмки (детерминизм, ПАКЕТ 001b/009).

Использование:
    python3 tools/diff_acceptance.py run1.log run2.log

Сравнивает значимые строки вывода (осадка/хеши/тики/GM/меш/радиусы/притоки/
вердикт), игнорируя служебный шум Godot. Код возврата 0 — прогоны идентичны
и оба PASS; 1 — расхождение или FAIL.
"""

import re
import sys

# Значимые строки приёмки Фаз 2–6 (детерминированный вывод).
KEEP = re.compile(
    r"^(draft|hash|tick|GM|mesh|outward|A:|B:|C:|P3:|P6:|WALK:|COMPARE:|SHAPED:|DECKS:|STORM TRIAL:|BAR TRIAL:|STORM BAR:|SLAM SPRAY:|WEATHER STEEL:|STORM VIS:|WAVE INTERACTION:|WEATHER DECK:|PROFILE HATCH:|BOW WAVE:|PORT CURRENT:|PORT MOORING:|DECK SCUPPER:|HULL COMPARISON:|EDITOR CONTROLS:|LINER LESSON:|determinism|ACCEPTANCE)"
)
VOLATILE = re.compile(r"(Godot Engine|OpenGL|Vulkan|WARNING|at: |ERROR)")


def significant(path: str) -> list[str]:
    lines = []
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f:
            line = raw.strip()
            if line.startswith(("ERROR:", "SCRIPT ERROR:", "FAIL:")):
                print(f"ПРОВАЛ: {path}: {line}")
                return []
            if not line or VOLATILE.search(line):
                continue
            if KEEP.match(line):
                lines.append(line)
    return lines


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    a, b = significant(sys.argv[1]), significant(sys.argv[2])
    ok = True
    if not a or not b:
        print("ПРОВАЛ: в одном из логов нет значимых строк приёмки")
        return 1
    verdicts = [l for l in a + b if l.startswith("ACCEPTANCE")]
    if len(verdicts) != 2:
        print("ПРОВАЛ: ожидается один вердикт в каждом логе")
        return 1
    for v in verdicts:
        if "PASS" not in v:
            print(f"ПРОВАЛ: вердикт не PASS: {v}")
            ok = False
    if len(a) != len(b):
        print(f"ПРОВАЛ: разное число значимых строк: {len(a)} vs {len(b)}")
        ok = False
    for i, (x, y) in enumerate(zip(a, b)):
        if x != y:
            print(f"ПРОВАЛ: расхождение в строке {i + 1}:\n  run1: {x}\n  run2: {y}")
            ok = False
    if ok:
        print(f"OK: {len(a)} значимых строк идентичны, вердикты PASS")
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
