"""Проверка шага настила через штатную сборку сети. Нужен собранный мост."""
from pathlib import Path
import subprocess
import sys


def main():
    script = Path(__file__).resolve().with_suffix(".gd")
    game = script.parent.parent / "shipyard-godot"
    command = ["godot", "--headless", "--path", game, "--script", script, "--"]
    subprocess.run([*command, *sys.argv[1:]], check=True)


if __name__ == "__main__":
    main()
