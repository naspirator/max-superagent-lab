#!/bin/sh
# Локальная проверка логики deploy/install-test-mode.sh без телефона.
# Запускать в Linux/POSIX-окружении: sh deploy/tests/simulate-install.sh
# PROD не затрагивается: все пути находятся во временном каталоге.
set -eu

INSTALLER="$(cd "$(dirname "$0")/.." && pwd)/install-test-mode.sh"
BASE=$(mktemp -d)
trap 'rm -rf "$BASE"' EXIT
export LC_ALL=C.UTF-8

BIN="$BASE/bin"
HOME_DIR="$BASE/home"
ROOT="$BASE/root"
PROJ="$ROOT/max-finance-stage"
SRC="$BASE/source"
SVC="$BASE/service/max-finance"
STATE="$BASE/sv-state"
mkdir -p "$BIN" "$HOME_DIR/max-server/transfer" "$ROOT" "$SRC" "$SVC" "$STATE"

cat > "$BIN/proot-distro" <<'STUB'
#!/bin/sh
if [ "$1" = "login" ]; then
    shift
    [ "${1:-}" = "ubuntu" ] && shift
    [ "${1:-}" = "--" ] && shift
fi
exec "$@"
STUB
chmod +x "$BIN/proot-distro"

# sv с состоянием: PID меняется только при реальном перезапуске. Режимы
# SV_MODE позволяют проверить, что установщик не верит одному лишь «run:».
cat > "$BIN/sv" <<'STUB'
#!/bin/sh
echo "sv $*" >> "${SV_LOG:-/dev/null}"
state_dir="${SV_STATE:?}"
mode="${SV_MODE:-run}"
pid=$(cat "$state_dir/pid" 2>/dev/null || echo 100)
case "$1" in
    status)
        if [ "$mode" = "crash" ]; then
            n=$(( $(cat "$state_dir/crash" 2>/dev/null || echo 0) + 1 ))
            echo "$n" > "$state_dir/crash"
            echo "run: $2: (pid $((100 + n))) 1s"
        elif [ "$mode" = "down" ]; then
            echo "down: $2: 1s, normally up"
        else
            echo "run: $2: (pid $pid) 1s"
        fi
        ;;
    restart)
        case "$mode" in
            restart_fail) echo "restart failed" >&2; exit 1 ;;
            restart_stuck) echo "restart noop" ;;
            *) echo $((pid + 1)) > "$state_dir/pid" ;;
        esac
        ;;
esac
STUB
chmod +x "$BIN/sv"

make_project() {
    target="${1:-$PROJ}"
    rm -rf "$target"
    mkdir -p "$target/.venv/bin" "$target/maxfinance_test"
    printf '#!/bin/sh\nexec python3 "$@"\n' > "$target/.venv/bin/python"
    chmod +x "$target/.venv/bin/python"
    printf 'print("OLD BOT")\n' > "$target/bot.py"
    printf 'VALUE = "old"\n' > "$target/maxfinance_test/__init__.py"
    printf 'WORK-DB\n' > "$target/finance.db"
}

make_source() {
    rm -rf "$SRC"
    mkdir -p "$SRC/maxfinance_test"
    printf 'print("NEW BOT")\n' > "$SRC/bot.py"
    printf 'VALUE = "new"\nprint("import ok")\n' > "$SRC/maxfinance_test/__init__.py"
}

reset_sv() {
    rm -rf "$STATE"
    mkdir -p "$STATE"
    echo 100 > "$STATE/pid"
    rm -f "$BASE/sv.log"
}

run_installer() {
    target="${1:-$PROJ}"
    svmode="${2:-run}"
    HOME="$HOME_DIR" SOURCE="$SRC" PROJECT="$target" SV_MODE="$svmode" \
    SV_BIN="$BIN/sv" SERVICE_DIR="$SVC" SERVICE=max-finance PATH="$BIN:$PATH" \
    SV_STATE="$STATE" SV_LOG="$BASE/sv.log" \
    sh "$INSTALLER"
}

assert_file_contains() {
    grep -q "$2" "$1" || { echo "FAIL: $1 does not contain $2"; exit 1; }
}

assert_no_installed() {
    if echo "$1" | grep -q "INSTALLED"; then
        echo "FAIL: установщик сообщил INSTALLED, хотя код не запущен"; echo "$1"; exit 1
    fi
}

echo "=== 1. Успешная установка ==="
make_project
make_source
reset_sv
OUT=$(OWNER_APPROVED=1 run_installer 2>&1) || { echo "$OUT"; exit 1; }
echo "$OUT" | grep -q TEST_PACKAGE_SWAPPED || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "NEW BOT"
assert_file_contains "$PROJ/maxfinance_test/__init__.py" 'VALUE = "new"'
assert_file_contains "$PROJ/finance.db" "WORK-DB"
[ -d "$HOME_DIR/max-server/transfer" ] || exit 1
ls "$HOME_DIR"/max-server/transfer/pre-install-*.tar.gz >/dev/null
echo "$OUT" | grep -q "INSTALLED" || exit 1
echo "PASS: установка заменила код, БД не тронута"

echo "=== 2. Служба не поднялась — откат только кода, БД цела ==="
make_project
make_source
reset_sv
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" down 2>&1 || true)
echo "$OUT" | grep -q "ОТКАТ" || { echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/maxfinance_test/__init__.py" 'VALUE = "old"'
assert_file_contains "$PROJ/finance.db" "WORK-DB"
echo "PASS: при сбое службы восстановлен код, БД не откатывалась"

echo "=== 3. Без OWNER_APPROVED — dry-run без изменений ==="
make_project
make_source
reset_sv
OUT=$(run_installer 2>&1)
echo "$OUT" | grep -q "DRY_RUN" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/maxfinance_test/__init__.py" 'VALUE = "old"'
echo "PASS: dry-run ничего не изменил"

echo "=== 4. Пакет не импортируется — до замены файлов ==="
make_project
make_source
reset_sv
printf 'raise ImportError("broken package")\n' > "$SRC/maxfinance_test/__init__.py"
set +e
OUT=$(OWNER_APPROVED=1 run_installer 2>&1)
RC=$?
set -e
[ "$RC" -eq 2 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/maxfinance_test/__init__.py" 'VALUE = "old"'
echo "PASS: битый пакет отклонён до замены (rc=$RC)"

echo "=== 5. PROJECT override: снимок и откат по целевому каталогу ==="
make_project "$ROOT/other-project"
make_project "$ROOT/max-finance-stage"
printf 'DECOY BOT\n' > "$ROOT/max-finance-stage/bot.py"
make_source
reset_sv
OUT=$(OWNER_APPROVED=1 run_installer "$ROOT/other-project" down 2>&1 || true)
echo "$OUT" | grep -q "ОТКАТ" || { echo "$OUT"; exit 1; }
assert_file_contains "$ROOT/other-project/bot.py" "OLD BOT"
assert_file_contains "$ROOT/max-finance-stage/bot.py" "DECOY BOT"
echo "PASS: откат затронул PROJECT, посторонний каталог не тронут"

echo "=== 6. Crash-loop службы — откат ==="
make_project
make_source
reset_sv
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" crash 2>&1 || true)
assert_no_installed "$OUT"
echo "$OUT" | grep -q "crash-loop" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
echo "PASS: смена PID обнаружена, выполнен откат"

echo "=== 7. Нет sv — установка не начата ==="
make_project
make_source
reset_sv
set +e
OUT=$(HOME="$HOME_DIR" SOURCE="$SRC" PROJECT="$PROJ" SV_BIN=/nonexistent \
      SERVICE_DIR="$SVC" SERVICE=max-finance PATH="$BIN:$PATH" \
      OWNER_APPROVED=1 sh "$INSTALLER" 2>&1)
RC=$?
set -e
[ "$RC" -eq 2 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
echo "PASS: отсутствие sv отклонено до изменений"

echo "=== 8. sv restart вернул ошибку — откат, INSTALLED не печатается ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" restart_fail 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "sv restart вернул ошибку" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/finance.db" "WORK-DB"
echo "PASS: ошибка restart ведёт к откату (rc=$RC)"

echo "=== 9. sv restart «успешен», но работает прежний процесс — откат ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" restart_stuck 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "прежним процессом" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/finance.db" "WORK-DB"
echo "PASS: незаменившийся PID обнаружен, выполнен откат (rc=$RC)"

echo "ALL INSTALLER SIMULATION CHECKS PASSED"
