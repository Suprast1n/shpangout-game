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

# При повторной сборке старый файл может быть отображён в память
# запущенного Godot. Публикуем готовую копию одним переименованием.
artifact=""
for name in libshipyard_gdext.so shipyard_gdext.dll libshipyard_gdext.dylib; do
  if [[ -f "$SRC/$name" ]]; then
    artifact="$name"
    break
  fi
done
if [[ -z "$artifact" ]]; then
  echo "ОШИБКА: артефакт не найден в $SRC" >&2
  exit 1
fi
staging="$(mktemp -d "$DST/.gdext.XXXXXXXX")"
cp "$SRC/$artifact" "$staging/$artifact"
mv -f "$staging/$artifact" "$DST/$artifact"
rmdir "$staging"
echo "OK: $DST/$artifact"

echo ">> Проверка моста в Godot (headless):"
echo "   godot --headless --path shipyard-godot --script res://tests/acceptance_phase2.gd"
