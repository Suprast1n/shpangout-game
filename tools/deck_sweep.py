"""Проверка чувствительности палубы грузового парохода. Нужен собранный мост.

Запуск из корня проекта: python3 tools/deck_sweep.py
Временные копии сети нужны только испытанию. Чертёж не меняется.
"""
import json
import math
from pathlib import Path
import subprocess
import tempfile


def refine(net, count):
    """Делим поперёк судна только полосы 3,75…5,40 м от ДП у обоих бортов."""
    if count == 1:
        return
    cells, links = net["compartments"], net["openings"]
    groups = {}
    for i, c in enumerate(cells[:]):
        if not (c.get("weather_deck") and math.isclose(abs(c["y_center"]), 4.575)
                and math.isclose(c["breadth"], 1.65)):
            continue
        ids = groups[i] = []
        for j in range(count):
            ids.append(i if j == 0 else len(cells))
            sub = dict(c, breadth=c["breadth"] / count,
                       air_volume0=c["air_volume0"] / count,
                       y_center=c["y_center"] + c["breadth"] * ((j + .5) / count - .5),
                       name=f"{c['name']}.{j}")
            if j == 0:
                cells[i] = sub
            else:
                cells.append(sub)
                net["last_net_flow"].append(0.)
    assert groups, "В чертеже изменилась ширина прохода"
    for o in links[:]:
        if not o["open"]:
            continue
        a, b = [o[p]["Compartment"] if isinstance(o[p], dict) else -1 for p in ("a", "b")]
        if a not in groups and b not in groups:
            continue
        # Продольные проходы получают ту же суммарную площадь.
        if a in groups and b in groups and cells[a]["x_start"] != cells[b]["x_start"]:
            assert o["kind"] == "Passage"
            o["area"] /= count
            for j, (left, right) in enumerate(zip(groups[a], groups[b])):
                y = cells[left]["y_center"]
                assert math.isclose(y, cells[right]["y_center"])
                entry = dict(o) if j else o
                entry.update(a=dict(Compartment=left), b=dict(Compartment=right), xy=[o["xy"][0], y])
                if j:
                    links.append(entry)
        else:
            assert o["kind"] in ("Passage", "Gunwale")
            assert min(a, b) < 0 or cells[a]["x_start"] == cells[b]["x_start"]
            for port, i in [("a", a), ("b", b)]:
                if i in groups:
                    ids = groups[i]
                    y = o["xy"][1]
                    assert y <= cells[ids[0]]["y_center"] or y >= cells[ids[-1]]["y_center"]
                    o[port] = dict(Compartment=ids[0] if y < cells[ids[0]]["y_center"] else ids[-1])
    for ids in groups.values():
        for a, b in zip(ids, ids[1:]):
            c = cells[a]
            links.append(dict(name="Настил", kind="Passage", open=True,
                              a=dict(Compartment=a), b=dict(Compartment=b),
                              area=c["length"] * c["height"], span=c["height"], cd=.7,
                              z=c["base_z"] + c["height"] / 2,
                              xy=[c["x_start"] + c["length"] / 2, c["y_center"] + c["breadth"] / 2],
                              patch_factor=1., cracked=False, operable=False, shattered=False))


def main():
    script = Path(__file__).resolve().with_suffix(".gd")
    game = script.parent.parent / "shipyard-godot"
    command = ["godot", "--headless", "--path", game, "--script", script, "--"]
    with tempfile.TemporaryDirectory() as directory:
        source = Path(directory) / "net.json"
        subprocess.run([*command, source], check=True)
        paths = []
        for k in (1, 2, 4, 8):
            net = json.loads(source.read_text(encoding="utf-8"))
            refine(net, k)
            path = source.with_name(f"{k}.json")
            path.write_text(json.dumps(net, ensure_ascii=False), encoding="utf-8")
            paths.append(path)
        subprocess.run([*command, *paths], check=True)


if __name__ == "__main__":
    main()
