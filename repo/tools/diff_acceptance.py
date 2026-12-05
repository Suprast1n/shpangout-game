#!/usr/bin/env python3
"""Сравнение двух прогонов acceptance-сцены «Шпангоут» на детерминизм.

CI (PACKAGE-001b) запускает `res://tests/acceptance_phase2.tscn` дважды и скармливает
оба stdout этому инструменту. Детерминированное ядро обязано дать побайтово одинаковый
результат: совпадают осадка, хеши состояния, тик, число вершин, GM и вердикт PASS.

Использование:
    python3 tools/diff_acceptance.py run1.log run2.log

Код возврата: 0 — прогоны идентичны и оба PASS; 1 — есть расхождение или FAIL.
"""
import re
import sys

# Ключи, которые печатает acceptance_phase2_scene.gd (порядок не важен).
KEYS = [
    "draft0",
    "draft60",
    "hash run1",
    "hash run2",
    "tick",
    "mesh vertices",
    "outward normal fraction",
    "GM",
]
VERDICT = "ACCEPTANCE PHASE 2"


def parse(text):
    """Извлекает канонические значения из stdout acceptance."""
    values = {}
    verdict = None
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith(VERDICT):
            # "ACCEPTANCE PHASE 2: PASS" / "...: FAIL"
            verdict = line.split(":", 1)[1].strip()
            continue
        if " = " not in line:
            continue
        key, _, rest = line.partition(" = ")
        key = key.strip()
        if key not in KEYS:
            continue
        # Отбрасываем хвост " (expect ...)" и единицы " m".
        val = rest.split(" (expect", 1)[0].strip()
        val = re.sub(r"\s*m$", "", val).strip()
        values[key] = val
    return values, verdict


def main(argv):
    if len(argv) != 3:
        print("Использование: diff_acceptance.py run1.log run2.log", file=sys.stderr)
        return 2
    with open(argv[1], encoding="utf-8", errors="replace") as f:
        v1, verdict1 = parse(f.read())
    with open(argv[2], encoding="utf-8", errors="replace") as f:
        v2, verdict2 = parse(f.read())

    print("DIFF ACCEPTANCE «Шпангоут»: прогон 1 vs прогон 2 (детерминизм)")
    print(f"{'ключ':<26}{'прогон 1':<24}{'прогон 2':<24}статус")
    print("-" * 86)

    failed = False
    for key in KEYS:
        a = v1.get(key)
        b = v2.get(key)
        if a is None or b is None:
            status = "НЕТ ДАННЫХ"
            failed = True
        elif a == b:
            status = "OK"
        else:
            status = "РАСХОЖДЕНИЕ"
            failed = True
        print(f"{key:<26}{str(a):<24}{str(b):<24}{status}")

    # Вердикт: оба прогона обязаны быть PASS и совпадать.
    for label, verdict in (("прогон 1", verdict1), ("прогон 2", verdict2)):
        if verdict != "PASS":
            print(f"{label}: вердикт = {verdict!r} (ожидался PASS)")
            failed = True
    if verdict1 != verdict2:
        print(f"Вердикты различаются: {verdict1!r} vs {verdict2!r}")
        failed = True

    print("-" * 86)
    if failed:
        print("ПРОВАЛ: прогоны не идентичны или не PASS.")
        return 1
    print("OK: оба прогона идентичны и PASS. Детерминизм подтверждён.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
