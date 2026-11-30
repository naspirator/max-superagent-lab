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
# Команды down/up моделируют runit: down отключает автозапуск (want=down),
# up запускает службу заново. Лог фиксирует, какой код был на месте в момент
# остановки и существует ли реестр holdout в момент запуска.
cat > "$BIN/sv" <<'STUB'
#!/bin/sh
log="${SV_LOG:-/dev/null}"
echo "sv $*" >> "$log"
state_dir="${SV_STATE:?}"
mode="${SV_MODE:-run}"
pid=$(cat "$state_dir/pid" 2>/dev/null || echo 100)
state=$(cat "$state_dir/state" 2>/dev/null || echo run)
set_want() { echo "$1" > "$state_dir/want"; }
case "$1" in
    status)
        marker="${HOLDOUT_MARKER:-/nonexistent}/holdout.txt"
        case "$mode" in
            status_fail)
                echo "sv: unable to connect to service" >&2
                exit 2
                ;;
            down)
                echo "down: $2: 1s, normally up"
                exit 1
                ;;
            holdout_status_empty_once)
                # После импорта состояние один раз не читается: пустой вывод
                # с rc=0 не должен считаться подтверждённой остановкой.
                if [ -f "$marker" ] && [ ! -f "$state_dir/empty_once" ]; then
                    : > "$state_dir/empty_once"
                    exit 0
                fi
                ;;
            holdout_status_fail)
                # sv status недоступен после импорта: остановку подтвердить
                # нельзя, откат файлов без подтверждения запрещён.
                if [ -f "$marker" ]; then
                    echo "sv: unable to connect to service" >&2
                    exit 2
                fi
                ;;
            stray_after_import*)
                # Службу поднял кто-то посторонний во время импорта, не
                # установщик: состояние становится run: с новым PID.
                if [ -f "$marker" ] && [ ! -f "$state_dir/stray" ]; then
                    : > "$state_dir/stray"
                    pid=$((pid + 1))
                    state=run
                    echo run > "$state_dir/state"
                    echo "$pid" > "$state_dir/pid"
                fi
                ;;
        esac
        if [ "$state" = "down" ]; then
            echo "down: $2: 1s, normally up"
            case "$mode" in
                status_down_rc0)
                    # Штатный runit может вернуть rc=0 при успешном чтении
                    # состояния down: — установщик обязан это принять.
                    exit 0
                    ;;
                *) exit 1 ;;
            esac
        fi
        case "$mode" in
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
                echo "run: $2: (pid $pid) 1s"
                ;;
        esac
        ;;
    down)
        if [ "$mode" = "down_fail" ]; then
            echo "sv: cannot stop service" >&2
            exit 1
        fi
        if [ "$mode" = "stray_after_import_stuck" ] \
           && [ -f "${HOLDOUT_MARKER:-/nonexistent}/holdout.txt" ]; then
            # Повторный sv down после постороннего запуска не срабатывает:
            # остановку подтвердить нельзя, откат файлов запрещён.
            echo "sv: cannot stop service" >&2
            exit 1
        fi
        if [ -f "${SV_PROJECT:-/nonexistent}/bot.py" ] \
           && grep -q "NEW BOT" "${SV_PROJECT}/bot.py" 2>/dev/null; then
            echo "down_bot=new" >> "$log"
        else
            echo "down_bot=old" >> "$log"
        fi
        if [ "$mode" = "down_stuck" ]; then
            # down вернул успех, но процесс продолжает работать: установщик
            # обязан это заметить и не менять файлы.
            exit 0
        fi
        set_want down
        echo down > "$state_dir/state"
        ;;
    up)
        if [ "$mode" = "up_fail" ]; then
            echo "sv: cannot start service" >&2
            exit 1
        fi
        if [ -f "${HOLDOUT_MARKER:-/nonexistent}/holdout.txt" ]; then
            echo "holdout_at_start=yes" >> "$log"
        else
            echo "holdout_at_start=no" >> "$log"
        fi
        set_want up
        case "$mode" in
            up_stuck) echo run > "$state_dir/state" ;;
            restart_down) echo down > "$state_dir/state"; echo $((pid + 1)) > "$state_dir/pid" ;;
            crash) echo crash > "$state_dir/state"; echo $((pid + 1)) > "$state_dir/pid" ;;
            post_status_fail) echo post_fail > "$state_dir/state"; echo $((pid + 1)) > "$state_dir/pid" ;;
            post_no_pid) echo no_pid > "$state_dir/state"; echo $((pid + 1)) > "$state_dir/pid" ;;
            *) echo run > "$state_dir/state"; echo $((pid + 1)) > "$state_dir/pid" ;;
        esac
        ;;
    restart)
        if [ -f "${HOLDOUT_MARKER:-/nonexistent}/holdout.txt" ]; then
            echo "holdout_at_restart=yes" >> "$log"
        else
            echo "holdout_at_restart=no" >> "$log"
        fi
        set_want up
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
import os
import pathlib
import time


class ModeStore:
    def __init__(self, root):
        self.root = pathlib.Path(root)
        self.root.mkdir(parents=True, exist_ok=True)

    def initialize(self):
        (self.root / "installed").write_text("1")

    def import_holdout(self, records, source=""):
        # Искусственная задержка делает окно между заменой кода и импортом
        # реестра широким: этого достаточно, чтобы эмулятор runit успел
        # автоматически поднять службу, если она не была остановлена.
        delay = os.environ.get("HOLDOUT_SLEEP_MS")
        if delay:
            time.sleep(int(delay) / 1000.0)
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
    echo up > "$STATE/want"
    rm -f "$STATE/crash" "$STATE/watched" "$STATE/stop_watch"
    rm -f "$BASE/sv.log"
}

run_installer() {
    target="${1:-$PROJ}"
    svmode="${2:-run}"
    manifest="${3:-$SRC/manifest.json}"
    HOME="$HOME_DIR" SOURCE="$SRC" PROJECT="$target" SV_MODE="$svmode" \
    MANIFEST="$manifest" SV_BIN="$BIN/sv" SERVICE_DIR="$SVC" SERVICE=max-finance PATH="$BIN:$PATH" \
    SV_STATE="$STATE" SV_LOG="$BASE/sv.log" SV_PROJECT="$target" \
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
grep -q "holdout_at_start=yes" "$BASE/sv.log" || {
    echo "FAIL: служба запущена не после импорта реестра holdout"; cat "$BASE/sv.log"; exit 1
}
if grep -q "holdout_at_start=no" "$BASE/sv.log"; then
    echo "FAIL: запуск до импорта реестра"; cat "$BASE/sv.log"; exit 1
fi
grep -q "down_bot=old" "$BASE/sv.log" || {
    echo "FAIL: служба не была остановлена до замены кода"; cat "$BASE/sv.log"; exit 1
}
echo "PASS: служба остановлена до замены, реестр holdout импортирован до запуска, БД не тронута"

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

echo "=== 9. sv up вернул ошибку — откат, INSTALLED не печатается ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" up_fail 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "sv up вернул ошибку" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/finance.db" "WORK-DB"
echo "PASS: ошибка запуска ведёт к откату (rc=$RC)"

echo "=== 10. sv up «успешен», но работает прежний процесс — откат ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" up_stuck 2>&1)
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
grep -q "holdout_at_start=yes" "$BASE/sv.log" || { echo "FAIL: импорт не до запуска"; exit 1; }
echo "PASS: хранилище взято из .env бота, импорт до запуска"

echo "=== 17. Автозапуск runit в окне между заменой кода и импортом holdout ==="
# Контрпример из ревью: служба заменяется работающей, старый процесс падает
# сразу после замены bot.py, и runit автоматически поднимает НОВЫЙ код до
# импорта реестра. Эмулятор runit делает это немедленно, как только видит
# новый bot.py, если служба не была остановлена через sv down.
# HOLDOUT_SLEEP_MS расширяет окно импорта, чтобы событие было детерминированным.
make_project
make_source
reset_sv
export HOLDOUT_SLEEP_MS=1500
cat > "$BASE/watch.sh" <<'WATCH'
#!/bin/sh
state="$1"; proj="$2"; marker="$3"; log="$4"
while [ ! -f "$state/stop_watch" ]; do
    if [ "$(cat "$state/want" 2>/dev/null)" = "up" ] \
       && [ -f "$proj/bot.py" ] \
       && grep -q "NEW BOT" "$proj/bot.py" 2>/dev/null \
       && [ ! -f "$marker/holdout.txt" ] \
       && [ ! -f "$state/watched" ]; then
        : > "$state/watched"
        echo "auto_start_before_registry=yes" >> "$log"
        echo run > "$state/state"
        echo $(( $(cat "$state/pid") + 1 )) > "$state/pid"
    fi
    sleep 0.05
done
WATCH
chmod +x "$BASE/watch.sh"
sh "$BASE/watch.sh" "$STATE" "$PROJ" "$PROJ/test-mode" "$BASE/sv.log" &
WATCH_PID=$!
OUT=$(OWNER_APPROVED=1 run_installer 2>&1 || true)
touch "$STATE/stop_watch"
wait "$WATCH_PID" 2>/dev/null || true
unset HOLDOUT_SLEEP_MS
if grep -q "auto_start_before_registry=yes" "$BASE/sv.log"; then
    echo "FAIL: runit поднял новый код до импорта реестра holdout"; cat "$BASE/sv.log"; exit 1
fi
grep -q "down_bot=old" "$BASE/sv.log" || {
    echo "FAIL: код заменён при работающей службе"; cat "$BASE/sv.log"; exit 1
}
echo "$OUT" | grep -q "INSTALLED" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "NEW BOT"
[ -f "$PROJ/test-mode/holdout.txt" ] || { echo "FAIL: реестр не импортирован"; exit 1; }
echo "PASS: служба остановлена до замены, в окне импорта новый код не запускался"

echo "=== 18. sv down вернул ошибку — файлы не изменены ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" down_fail 2>&1)
RC=$?
set -e
[ "$RC" -eq 2 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "не подтвердила остановку" || { echo "$OUT"; exit 1; }
echo "$OUT" | grep -q "sv down rc=1" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
if grep -q "holdout_at_start" "$BASE/sv.log"; then
    echo "FAIL: была попытка запуска службы"; cat "$BASE/sv.log"; exit 1
fi
echo "PASS: неудачная остановка блокирует установку до изменений (rc=$RC)"

echo "=== 19. Остановка не подтверждена — установка не начата ==="
# sv down вернул 0, но служба продолжает работать. Установщик обязан
# опираться на подтверждённое состояние, а не на код возврата.
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" down_stuck 2>&1)
RC=$?
set -e
[ "$RC" -eq 2 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "не подтвердила остановку" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/maxfinance_test/__init__.py" 'VALUE = "old"'
if grep -q "holdout_at_start" "$BASE/sv.log"; then
    echo "FAIL: служба запускалась"; cat "$BASE/sv.log"; exit 1
fi
echo "PASS: неподтверждённая остановка блокирует установку (rc=$RC)"

echo "=== 20. sv status с rc=0 при down: — остановка принимается ==="
# Контрпример из ревью: штатный runit может вернуть rc=0 при успешном чтении
# состояния down:. Установщик не должен отклонять такую остановку и оставлять
# рабочий бот выключенным.
make_project
make_source
reset_sv
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" status_down_rc0 2>&1) || { echo "$OUT"; exit 1; }
echo "$OUT" | grep -q "SERVICE_STOPPED" || { echo "$OUT"; exit 1; }
echo "$OUT" | grep -q "INSTALLED" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "NEW BOT"
grep -q "down_bot=old" "$BASE/sv.log" || {
    echo "FAIL: код заменён при работающей службе"; cat "$BASE/sv.log"; exit 1
}
grep -q "holdout_at_start=yes" "$BASE/sv.log" || {
    echo "FAIL: служба запущена не после импорта реестра"; cat "$BASE/sv.log"; exit 1
}
echo "PASS: rc=0 при состоянии down: не блокирует установку"

echo "=== 21. Пустой sv status после импорта — не остановка, безопасный откат ==="
# Пустой вывод с rc=0 не подтверждает down:. Установщик обязан остановить
# службу, подтвердить down: заново и только затем откатить код.
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" holdout_status_empty_once 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "после импорта не подтверждена" || { echo "$OUT"; exit 1; }
echo "$OUT" | grep -q "Остановка подтверждена после импорта" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/maxfinance_test/__init__.py" 'VALUE = "old"'
echo "PASS: пустой ответ sv status не принят за остановку, код откатан после подтверждения (rc=$RC)"

echo "=== 22. Ошибка sv status после импорта — откат запрещён (fail closed) ==="
# fail:/недоступность sv после импорта: остановку подтвердить нельзя, поэтому
# файлы не откатываются, а установка прерывается без INSTALLED.
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" holdout_status_fail 2>&1)
RC=$?
set -e
[ "$RC" -eq 5 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "не остановлена и её состояние не подтверждено" || { echo "$OUT"; exit 1; }
echo "$OUT" | grep -q "Файлы НЕ откатываются" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "NEW BOT"
if grep -q "sv restart" "$BASE/sv.log"; then
    echo "FAIL: откат запущен без подтверждённой остановки"; cat "$BASE/sv.log"; exit 1
fi
echo "PASS: неподтверждённая остановка блокирует откат файлов (rc=$RC)"

echo "=== 23. Посторонний запуск после импорта, остановить нельзя — fail closed ==="
# Кто-то поднял службу во время импорта, повторный sv down не срабатывает.
# Восстановление файлов на работающей службе запрещено: остаётся новый код,
# установка прерывается без INSTALLED.
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" stray_after_import_stuck 2>&1)
RC=$?
set -e
[ "$RC" -eq 5 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "Файлы НЕ откатываются" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "NEW BOT"
if grep -q "sv restart" "$BASE/sv.log"; then
    echo "FAIL: откат запущен на неподтверждённо остановленной службе"; cat "$BASE/sv.log"; exit 1
fi
echo "PASS: посторонний запуск без подтверждённой остановки не откатывает код (rc=$RC)"

echo "=== 24. Посторонний запуск после импорта, остановка подтверждена — откат ==="
make_project
make_source
reset_sv
set +e
OUT=$(OWNER_APPROVED=1 run_installer "$PROJ" stray_after_import 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "unexpected rc=$RC"; echo "$OUT"; exit 1; }
assert_no_installed "$OUT"
echo "$OUT" | grep -q "Остановка подтверждена после импорта" || { echo "$OUT"; exit 1; }
assert_file_contains "$PROJ/bot.py" "OLD BOT"
assert_file_contains "$PROJ/maxfinance_test/__init__.py" 'VALUE = "old"'
echo "PASS: после подтверждённой остановки посторонний запуск ведёт к откату (rc=$RC)"

echo "ALL INSTALLER SIMULATION CHECKS PASSED"
