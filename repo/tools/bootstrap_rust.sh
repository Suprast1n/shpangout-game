#!/usr/bin/env bash
# Bootstrap тулчейна Rust в песочнице/CI-контейнере.
# Идемпотентен: если cargo уже есть — ничего не делает.
#
# ВАЖНО для агентов: тулчейн ставится в /tmp (ВНЕ репозитория), поэтому после
# перезапуска песочницы скрипт нужно выполнить заново. Артефакты сборки
# (target/) в снимок рабочего каталога не попадают — это ожидаемо.
#
# Использование:  bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"
set -euo pipefail

CARGO_HOME="${CARGO_HOME:-/tmp/.cargo}"
RUSTUP_HOME="${RUSTUP_HOME:-/tmp/.rustup}"
export CARGO_HOME RUSTUP_HOME

emit_env() {
  echo "export CARGO_HOME=$CARGO_HOME"
  echo "export RUSTUP_HOME=$RUSTUP_HOME"
  echo "export PATH=$CARGO_HOME/bin:\$PATH"
  # 1 ГБ RAM в CI-контейнере: собираем одним джобом и без отладочных символов.
  echo "export CARGO_BUILD_JOBS=1"
}

if [[ "${1:-}" == "--env" ]]; then emit_env; exit 0; fi

if [[ -x "$CARGO_HOME/bin/cargo" ]]; then
  echo "cargo уже установлен: $($CARGO_HOME/bin/cargo --version)"
  emit_env
  exit 0
fi

# Линкер: нужен cc. В песочнице его может не быть.
if ! command -v cc >/dev/null 2>&1; then
  echo ">> ставлю gcc (нужен как линкер для rustc)"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq >/dev/null
  apt-get install -y -qq gcc libc6-dev >/dev/null
fi

# curl/wget в песочнице нет — качаем rustup-init через python3.
echo ">> скачиваю rustup-init"
python3 - <<'PY'
import urllib.request, os, stat
url = "https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init"
data = urllib.request.urlopen(url).read()
open("/tmp/rustup-init", "wb").write(data)
os.chmod("/tmp/rustup-init", 0o755)
PY

echo ">> ставлю stable (profile minimal)"
/tmp/rustup-init -y --profile minimal --default-toolchain stable --no-modify-path >/tmp/rustup.log 2>&1 || {
  tail -20 /tmp/rustup.log; exit 1;
}
"$CARGO_HOME/bin/rustc" --version
"$CARGO_HOME/bin/cargo" --version
emit_env
