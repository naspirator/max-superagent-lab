#!/bin/sh
# Локальная проверка логики deploy/install-test-mode.sh без телефона.
# Запускать в Linux/POSIX-окружении: sh deploy/tests/simulate-install.sh
# PROD не затрагивается: все пути находятся во временном каталоге.
set -eu

INSTALLER="$(cd "$(dirname "$0")/.." && pwd)/install-test-mode.sh"
BASE=$(mktemp -d)
trap 'rm -rf "$BASE"' EXIT
export LC_ALL=C.UTF-8
# Установщик запускается с временным HOME, поэтому user-site исходного
# пользователя (где в проверочном окружении лежит python-dotenv) передаётся
# явно: настоящий venv бота содержит пакет сам, здесь его заменяет python3.
USER_SITE=$(python3 -c 'import site; print(site.getusersitepackages())')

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
# SV_MODE позволяют проверить, что установщик не верит одному лишь «run:»,
# умеет отличать недоступный status и падение службы после перезапуска.
cat > "$BIN/sv" <<'STUB'
#!/bin/sh
echo "sv $*" >> "${SV_LOG:-/dev/null}"
state_dir="${SV_STATE:?}"
mode="${SV_MODE:-run}"
pid=$(cat "$state_dir/pid" 2>/dev/null || echo 100)
state=$(cat "$state_dir/state" 2>/dev/null || echo run)
case "$1" in
    status)
        case "$mode" in
            status_fail)
                echo "sv: unable to connect to service" >&2
                exit 2
                ;;
            down)
                echo "down: $2: 1s, normally up"
                exit 1
                ;;
            crash)
                if [ "$state" = "crash" ]; then
                    n=$(( $(cat "$state_dir/crash" 2>/dev/null || echo 0) + 1 ))
                    echo "$n" > "$state_dir/crash"
                    echo "run: $2: (pid $((100 + n))) 1s"
                else
                    echo "run: $2: (pid $pid) 1s"
                fi
                ;;
            post_status_fail)
                if [ "$state" = "post_fail" ]; then
                    echo "sv: unable to connect to service" >&2
                    exit 2
                fi
                echo "run: $2: (pid $pid) 1s"
                ;;
            post_no_pid)
                if [ "$state" = "no_pid" ]; then
                    echo "run: $2: 1s"
                else
                    echo "run: $2: (pid $pid) 1s"
                fi
                ;;
            *)
                if [ "$state" = "down" ]; then
                    echo "down: $2: 1s, normally up"
                    exit 1
                fi
                echo "run: $2: (pid $pid) 1s"
                ;;
        esac
        ;;
    restart)
        if [ -f "${HOLDOUT_MARKER:-/nonexistent}/holdout.txt" ]; then
            echo "holdout_at_restart=yes" >> "${SV_LOG:-/dev/null}"
        else
            echo "holdout_at_restart=no" >> "${SV_LOG:-/dev/null}"
        fi
        case "$mode" in
            restart_fail) echo "restart failed" >&2; exit 1 ;;
            restart_stuck) echo "restart noop" ;;
            restart_down) echo down > "$state_dir/state" ;;
            crash) echo crash > "$state_dir/state" ;;
            post_status_fail) echo post_fail > "$state_dir/state"; echo $((pid + 1)) > "$state_dir/pid" ;;
            post_no_pid) echo no_pid > "$state_dir/state"; echo $((pid + 1)) > "$state_dir/pid" ;;
            *) echo run > "$state_dir/state"; echo $((pid + 1)) > "$state_dir/pid" ;;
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

# Пакет с минимальным, но настоящим maxfinance_test.store: проверяется не
# только импорт, но и обязательный импорт реестра holdout после установки.
make_source() {
    rm -rf "$SRC"
    mkdir -p "$SRC/maxfinance_test"
    printf 'print("NEW BOT")\n' > "$SRC/bot.py"
    cat > "$SRC/maxfinance_test/__init__.py" <<'PY'
VALUE = "new"
from .store import ModeStore
PY
    cat > "$SRC/maxfinance_test/store.py" <<'PY'
import pathlib


class ModeStore:
    def __init__(self, root):
        self.root = pathlib.Path(root)
        self.root.mkdir(parents=True, exist_ok=True)

    def initialize(self):
        (self.root / "installed").write_text("1")

    def import_holdout(self, records, source=""):
        shas = [r["sha256"] for r in records if r.get("split") == "holdout"]
        (self.root / "holdout.txt").write_text("\n".join(shas))
        return len(shas)

    def holdout_photos(self):
        path = self.root / "holdout.txt"
        if not path.is_file():
            return []
        return [{"photo_sha": item} for item in path.read_text().split()]

    def examples(self, split=None):
        return []
PY
    cat > "$SRC/maxfinance_test/integration.py" <<'PY'
import os
import pathlib


def test_store_root(base):
    return pathlib.Path(os.environ.get("FINANCE_TEST_DIR", str(pathlib.Path(base) / "test-mode"))).resolve()
PY
    cat > "$SRC/manifest.json" <<'JSON'
{"records": [{"image": "20261126_210217.jpg", "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "split": "holdout"}]}
JSON
}

reset_sv() {
    rm -rf "$STATE"
    mkdir -p "$STATE"
    echo 100 > "$STATE/pid"
    echo run > "$STATE/state"
    rm -f "$STATE/crash"
    rm -f "$BASE/sv.log"
}

run_installer() {
    target="${1:-$PROJ}"
    svmode="${2:-run}"
    manifest="${3:-$SRC/manifest.json}"
    HOME="$HOME_DIR" SOURCE="$SRC" PROJECT="$target" SV_MODE="$svmode" \
    MANIFEST="$manifest" SV_BIN="$BIN/sv" SERVICE_DIR="$SVC" SERVICE=max-finance PATH="$BIN:$PATH" \
    SV_STATE="$STATE" SV_LOG="$BASE/sv.log" \
    HOLDOUT_MARKER="${HOLDOUT_MARKER:-$target/test-mode}" PYTHONPATH="$USER_SITE" \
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

echo "=== 1. Успешная установка и обязательный импорт holdout ==="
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
echo "$OUT" | grep -q "HOLDOUT_IMPORT added 1 registry 1" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/test-mode/holdout.txt" "aaaaaaaa"
echo "$OUT" | grep -q "root $PROJ/test-mode" || { echo "$OUT"; exit 1; }
grep -q "holdout_at_restart=yes" "$BASE/sv.log" || {
    echo "FAIL: реестр holdout импортирован не до перезапуска"; cat "$BASE/sv.log"; exit 1
}
echo "PASS: установка заменила код, БД не тронута, реестр holdout импортирован до перезапуска"

echo "=== 2. Служба не работает до установки — установка не начата ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" down 2>&1)
RC=$?
set -e
[ "$RC" -eq 2 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "не работает" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
if grep -q "sv restart" "$BASE/sv.log"; then echo "FAIL: установка меняла файлы при неработающей службе"; exit 1; fi
echo "PASS: неработающая служба не даёт доказать запуск нового кода (rc=$RC)"

echo "=== 3. Служба упала после перезапуска — откат только кода, БД цела ==="
make_project
make_source
reset_sv
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" restart_down 2>&1 || true)
echo "$OUT" | grep -q "ОТКАТ" || { echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/maxfinance_test/__init__.py" 'VALUE = "old"'
assert_file_contains "$PROJ/finance.db" "WORK-DB"
echo "PASS: при сбое службы восстановлен код, БД не откатывалась"

echo "=== 4. Без OWNER_APPROVED — dry-run без изменений ==="
make_project
make_source
reset_sv
OUT=$(run_installer 2>&1)
echo "$OUT" | grep -q "DRY_RUN" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/maxfinance_test/__init__.py" 'VALUE = "old"'
echo "PASS: dry-run ничего не изменил"

echo "=== 5. Пакет не импортируется — до замены файлов ==="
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

echo "=== 6. PROJECT override: снимок и откат по целевому каталогу ==="
make_project "$ROOT/other-project"
make_project "$ROOT/max-finance-stage"
printf 'DECOY BOT\n' > "$ROOT/max-finance-stage/bot.py"
make_source
reset_sv
OUT=$(OWNER_APPROVED=1 run_installer "$ROOT/other-project" restart_down 2>&1 || true)
echo "$OUT" | grep -q "ОТКАТ" || { echo "$OUT"; exit 1; }
assert_file_contains "$ROOT/other-project/bot.py" "OLD BOT"
assert_file_contains "$ROOT/max-finance-stage/bot.py" "DECOY BOT"
echo "PASS: откат затронул PROJECT, посторонний каталог не тронут"

echo "=== 7. Crash-loop службы — откат ==="
make_project
make_source
reset_sv
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" crash 2>&1 || true)
assert_no_installed "$OUT"
echo "$OUT" | grep -q "crash-loop" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
echo "PASS: смена PID обнаружена, выполнен откат"

echo "=== 8. Нет sv — установка не начата ==="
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

echo "=== 9. sv restart вернул ошибку — откат, INSTALLED не печатается ==="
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

echo "=== 10. sv restart «успешен», но работает прежний процесс — откат ==="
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

echo "=== 11. sv status недоступен до установки — установка не начата ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" status_fail 2>&1)
RC=$?
set -e
[ "$RC" -eq 2 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "не работает" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
if grep -q "sv restart" "$BASE/sv.log"; then echo "FAIL: установка начата без достоверного PID0"; exit 1; fi
echo "PASS: неизвестное исходное состояние блокирует установку (rc=$RC)"

echo "=== 12. Нет манифеста фотобазы — установка не начата ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" run "$BASE/no-such-manifest.json" 2>&1)
RC=$?
set -e
[ "$RC" -eq 2 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "нет манифеста фотобазы" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
echo "PASS: без реестра holdout установка не начинается (rc=$RC)"

echo "=== 13. Манифест без holdout — откат после неудачного импорта ==="
make_project
make_source
reset_sv
printf '{"records": []}\n' > "$BASE/manifest-empty.json"
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" run "$BASE/manifest-empty.json" 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "ОТКАТ" || { echo "$OUT"; exit 1; }
echo "$OUT" | grep -q "реестр отложенной выборки не импортирован" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
echo "PASS: пустой реестр holdout откатывает установку (rc=$RC)"

echo "=== 14. sv status с ошибкой после перезапуска — откат ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" post_status_fail 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "не подтвердила запуск" || { echo "$OUT"; exit 1; }
echo "$OUT" | grep -q "rc=2" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/finance.db" "WORK-DB"
echo "PASS: rc!=0 после перезапуска не принимается за успех (rc=$RC)"

echo "=== 15. sv status без PID после перезапуска — откат ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" post_no_pid 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "не подтвердила запуск" || { echo "$OUT"; exit 1; }
echo "$OUT" | grep -q "pid=неизвестно" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
echo "PASS: вывод run: без PID не считается запуском (rc=$RC)"

echo "=== 16. FINANCE_TEST_DIR из .env бота определяет хранилище ==="
make_project
make_source
reset_sv
printf 'FINANCE_TEST_DIR=%s/custom-store\n' "$BASE" > "$PROJ/.env"
export HOLDOUT_MARKER="$BASE/custom-store"
OUT=$(OWNER_APPROVED=1 run_installer 2>&1) || { echo "$OUT"; exit 1; }
unset HOLDOUT_MARKER
echo "$OUT" | grep -q "root $BASE/custom-store" || { echo "$OUT"; exit 1; }
[ -f "$BASE/custom-store/holdout.txt" ] || { echo "FAIL: реестр не в хранилище из .env"; exit 1; }
if [ -f "$PROJ/test-mode/holdout.txt" ]; then
    echo "FAIL: реестр импортирован в хранилище по умолчанию вместо .env"; exit 1
fi
grep -q "holdout_at_restart=yes" "$BASE/sv.log" || { echo "FAIL: импорт не до перезапуска"; exit 1; }
echo "PASS: хранилище взято из .env бота, импорт до перезапуска"

echo "ALL INSTALLER SIMULATION CHECKS PASSED"
