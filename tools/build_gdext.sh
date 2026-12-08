#!/usr/bin/env bash
# Сборка gdext-моста и копирование в shipyard-godot/bin/.
#
# ВАЖНО: кодоген godot-core требует >1 ГБ RAM. В CI-контейнере с 1 ГБ проходит
# только `cargo check` (фронтенд), полная сборка падает по OOM. Собирай на
# dev-машине (8 ГБ+). См. docs/godot_integration.md, раздел «Риски».
#
# Использование: bash tools/build_gdext.sh [--debug]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT/shipyard-core"

PROFILE="release"
PROFILE_DIR="release"
if [[ "${1:-}" == "--debug" ]]; then
  PROFILE="dev"
  PROFILE_DIR="debug"
fi

# Крейт вне workspace (exclude), поэтому свой target: crates/shipyard-gdext/target/.
echo ">> сборка shipyard-gdext ($PROFILE)…"
cargo build -j1 --manifest-path crates/shipyard-gdext/Cargo.toml \
  $( [[ "$PROFILE" == "release" ]] && echo "--release" )

SRC="crates/shipyard-gdext/target/$PROFILE_DIR"
DST="$ROOT/shipyard-godot/bin"
mkdir -p "$DST"

# Копируем артефакт под именем, которое ждёт .gdextension.
if [[ -f "$SRC/libshipyard_gdext.so" ]]; then
  cp "$SRC/libshipyard_gdext.so" "$DST/"
  echo "OK: $DST/libshipyard_gdext.so"
elif [[ -f "$SRC/shipyard_gdext.dll" ]]; then
  cp "$SRC/shipyard_gdext.dll" "$DST/"
  echo "OK: $DST/shipyard_gdext.dll"
elif [[ -f "$SRC/libshipyard_gdext.dylib" ]]; then
  cp "$SRC/libshipyard_gdext.dylib" "$DST/"
  echo "OK: $DST/libshipyard_gdext.dylib"
else
  echo "ОШИБКА: артефакт не найден в $SRC" >&2
  exit 1
fi

echo ">> Проверка моста в Godot (headless):"
echo "   godot --headless --path shipyard-godot --script res://tests/acceptance_phase2.gd"
