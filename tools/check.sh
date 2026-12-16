#!/usr/bin/env bash
# Единая проверка ядра: fmt → clippy → тесты (однопоточно и с rayon) → harness → CLI-смoke.
# Код возврата != 0, если хотя бы один этап упал.
#
# Использование: bash tools/check.sh [--quick]
#   --quick — без clippy и без прогона CLI (только fmt-check, тесты, harness)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT/shipyard-core"

QUICK=0
[[ "${1:-}" == "--quick" ]] && QUICK=1

FAIL=0
step() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
fail() { printf '\033[31mПРОВАЛ: %s\033[0m\n' "$1"; FAIL=1; }
ok()   { printf '\033[32mOK: %s\033[0m\n' "$1"; }

if ! command -v cargo >/dev/null 2>&1; then
  echo "cargo не найден. Сначала: bash tools/bootstrap_rust.sh && eval \"\$(bash tools/bootstrap_rust.sh --env)\""
  exit 127
fi

# Сборка одним джобом: nalgebra→simba→wide не влезает в 1 ГБ RAM при -j2.
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-1}"

step "cargo fmt --check"
if cargo fmt --version >/dev/null 2>&1; then
  cargo fmt --all -- --check && ok "форматирование" || fail "форматирование (запусти cargo fmt --all)"
else
  echo "rustfmt не установлен (профиль minimal) — пропускаю. Поставь: rustup component add rustfmt"
fi

if [[ $QUICK -eq 0 ]]; then
  step "cargo clippy"
  if cargo clippy --version >/dev/null 2>&1; then
    cargo clippy -j1 --workspace --all-targets -- -D warnings && ok "clippy" || fail "clippy"
  else
    echo "clippy не установлен — пропускаю. Поставь: rustup component add clippy"
  fi
fi

step "cargo build"
cargo build -j1 --workspace && ok "сборка" || fail "сборка"

step "cargo test (однопоточно)"
cargo test -j1 && ok "тесты" || fail "тесты"

step "cargo test --features parallel (детерминизм rayon)"
cargo test -j1 -p shipyard-core --features parallel && ok "тесты parallel" || fail "тесты parallel"

step "differential harness"
cargo run -j1 -q -p shipyard-harness && ok "harness" || fail "harness"

if [[ $QUICK -eq 0 ]]; then
  step "CLI smoke: barge | beam | flood | sim | presets"
  for cmd in barge beam flood sim presets; do
    cargo run -j1 -q -p shipyard-cli -- "$cmd" >/dev/null || fail "cli $cmd"
  done
  ok "cli"
fi

printf '\n'
if [[ $FAIL -ne 0 ]]; then
  printf '\033[31mЕсть провалы. Коммитить нельзя.\033[0m\n'
  exit 1
fi
printf '\033[32mВсе проверки зелёные. Можно коммитить.\033[0m\n'
