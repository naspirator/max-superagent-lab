#!/bin/sh
# Локальная проверка deploy/backup-production.sh и deploy/rollback-production.sh.
# Запускать в Linux/POSIX-окружении: sh deploy/tests/simulate-recovery.sh
# PROD не затрагивается: все пути (проект, служба, transfer) — во временном
# каталоге, sv и proot-distro подменены заглушками.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
BACKUP="$HERE/backup-production.sh"
ROLLBACK="$HERE/rollback-production.sh"
BASE=$(mktemp -d)
trap 'chmod -R u+w "$BASE" 2>/dev/null || true; rm -rf "$BASE"' EXIT
export LC_ALL=C.UTF-8

REAL_PYTHON=$(command -v python3)
BIN="$BASE/bin"
SHIM="$BASE/shim"
ROOT="$BASE/root"
PROJ="$ROOT/max-finance-stage"
SVC="$BASE/service/max-finance"
SVSTATE="$BASE/sv-state"
SVLOG="$BASE/sv.log"
mkdir -p "$BIN" "$SHIM" "$ROOT" "$SVC" "$SVSTATE"

fail() {
    echo "FAIL: $*"
    exit 1
}

cat > "$BIN/proot-distro" <<'STUB'
#!/bin/sh
if [ "$1" = "login" ]; then
    shift
    [ "${1:-}" = "ubuntu" ] && shift
    [ "${1:-}" = "--" ] && shift
fi
echo "proot $*" >> "${PROOT_LOG:-/dev/null}"
exec "$@"
STUB
chmod +x "$BIN/proot-distro"

# sv с состоянием: down/up реально меняют состояние, restart меняет PID.
# SV_DOWN_RC и SV_IGNORE_DOWN моделируют службу, которую нельзя остановить.
cat > "$BIN/sv" <<'STUB'
#!/bin/sh
echo "sv $*" >> "${SV_LOG:-/dev/null}"
state=$(cat "$SV_STATE/state" 2>/dev/null || echo run)
pid=$(cat "$SV_STATE/pid" 2>/dev/null || echo 100)
case "$1" in
    status)
        if [ "${SV_STATUS_FAIL:-0}" = "1" ]; then
            echo "sv: unable to connect to service" >&2
            exit 2
        fi
        if [ "${SV_STATUS_EMPTY:-0}" = "1" ]; then
            exit 0
        fi
        if [ "$state" = "run" ]; then
            echo "run: $2: (pid $pid) 3s"
        else
            echo "down: $2: 1s, normally up"
        fi
        ;;
    down)
        if [ "${SV_DOWN_RC:-0}" != "0" ]; then exit "${SV_DOWN_RC}"; fi
        if [ "${SV_IGNORE_DOWN:-0}" = "1" ]; then exit 0; fi
        echo down > "$SV_STATE/state"
        ;;
    up|restart)
        echo run > "$SV_STATE/state"
        echo $((pid + 1)) > "$SV_STATE/pid"
        ;;
esac
STUB
chmod +x "$BIN/sv"

# mkdir, который может имитировать нехватку места именно под каталог проверки:
# так проверяется, что непроверенный архив не остаётся на диске.
cat > "$BIN/mkdir" <<'STUB'
#!/bin/sh
if [ "${BREAK_VERIFY_MKDIR:-0}" = "1" ]; then
    for arg in "$@"; do
        case "$arg" in
            */verify) echo "mkdir: cannot create directory '$arg': No space left on device" >&2; exit 1 ;;
        esac
    done
fi
exec /bin/mkdir "$@"
STUB
chmod +x "$BIN/mkdir"

cat > "$BIN/sleep" <<'STUB'
#!/bin/sh
exit 0
STUB
chmod +x "$BIN/sleep"

# Обёртка python3 с sitecustomize, который ломает чтение ТОЛЬКО базы,
# извлечённой из архива: так проверяется, что проверяется именно она.
cat > "$BIN/python3" <<STUB
#!/bin/sh
PYTHONPATH="$SHIM" exec "$REAL_PYTHON" "\$@"
STUB
chmod +x "$BIN/python3"

cat > "$SHIM/sitecustomize.py" <<'PY'
import os
import sqlite3

_orig = sqlite3.connect


def connect(database, *args, **kwargs):
    if os.environ.get("BREAK_ARCHIVE_DB") == "1" and isinstance(database, str):
        if "/verify/" in database:
            raise sqlite3.DatabaseError("simulated corruption in archived copy")
    return _orig(database, *args, **kwargs)


sqlite3.connect = connect
PY

reset_sv() {
    rm -rf "$SVSTATE"
    mkdir -p "$SVSTATE"
    echo run > "$SVSTATE/state"
    echo 100 > "$SVSTATE/pid"
    : > "$SVLOG"
}

make_db() {
    "$REAL_PYTHON" - "$1" "$2" <<'PY'
import sqlite3
import sys

db = sqlite3.connect(sys.argv[1])
db.execute("CREATE TABLE daily_reports(id INTEGER PRIMARY KEY, payload TEXT)")
for i in range(int(sys.argv[2])):
    db.execute("INSERT INTO daily_reports(payload) VALUES (?)", (f"report-{i}",))
db.commit()
db.close()
PY
}

db_rows() {
    "$REAL_PYTHON" - "$1" <<'PY'
import sqlite3
import sys

db = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
print(db.execute("SELECT COUNT(*) FROM daily_reports").fetchone()[0])
db.close()
PY
}

make_project() {
    marker="$1"
    rows="$2"
    rm -rf "$PROJ"
    mkdir -p "$PROJ/maxfinance_test"
    printf 'BOT-%s\n' "$marker" > "$PROJ/bot.py"
    for f in finance_v3.py ocr_v3.py reports.py sheets_v3.py; do
        printf '# %s %s\n' "$marker" "$f" > "$PROJ/$f"
    done
    printf 'KEY=%s\n' "$marker" > "$PROJ/.env"
    printf 'VALUE="%s"\n' "$marker" > "$PROJ/maxfinance_test/__init__.py"
    make_db "$PROJ/finance.db" "$rows"
}

run_backup() {
    TARGET="$1" PROJECT="$PROJ" PATH="$BIN:$PATH" sh "$BACKUP"
}

run_rollback() {
    archive="$1"
    transfer="$2"
    shift 2
    env PROJECT="$PROJ" TRANSFER="$transfer" PATH="$BIN:$PATH" SV_LOG="$SVLOG" \
        SV_BIN="$BIN/sv" SV_STATE="$SVSTATE" SERVICE_DIR="$SVC" SERVICE=max-finance \
        "$@" sh "$ROLLBACK" "$archive"
}

backup_archive() {
    ls "$1"/max-finance-prod-*.tar.gz 2>/dev/null | head -n 1
}

echo "=== R1. Резервная копия: состав архива и база внутри архива ==="
make_project old 3
reset_sv
T1="$BASE/transfer-1"
mkdir -p "$T1"
OUT=$(run_backup "$T1" 2>&1) || { echo "$OUT"; fail "резервная копия завершилась ошибкой"; }
echo "$OUT" | grep -q "BACKUP_OK" || { echo "$OUT"; fail "нет BACKUP_OK"; }
echo "$OUT" | grep -q "ARCHIVE_DB_INTEGRITY ok REPORTS 3" || { echo "$OUT"; fail "нет проверки базы из архива"; }
ARCHIVE=$(backup_archive "$T1")
[ -n "$ARCHIVE" ] || fail "архив не создан"
[ -f "$ARCHIVE.sha256" ] || fail "нет SHA-256 архива"
LIST=$(tar tzf "$ARCHIVE")
for f in bot.py finance_v3.py ocr_v3.py reports.py sheets_v3.py finance.db .env; do
    printf '%s\n' "$LIST" | grep -qx "max-finance-stage/$f" || fail "в архиве нет $f"
done
[ "$(printf '%s\n' "$LIST" | grep -cx 'max-finance-stage/finance.db')" = "1" ] \
    || fail "finance.db в архиве не один раз"
mkdir -p "$BASE/extract1"
tar xzf "$ARCHIVE" -C "$BASE/extract1" max-finance-stage/finance.db
[ "$(db_rows "$BASE/extract1/max-finance-stage/finance.db")" = "3" ] \
    || fail "в архиве не та база"
echo "PASS: архив полный, база внутри архива целая (3 отчёта)"

echo "=== R2. Отрицательный контроль: проверяется база из архива, а не источник ==="
T2="$BASE/transfer-2"
mkdir -p "$T2"
set +e
OUT=$(BREAK_ARCHIVE_DB=1 run_backup "$T2" 2>&1)
RC=$?
set -e
[ "$RC" -eq 3 ] || { echo "$OUT"; fail "ожидался rc=3, получен $RC"; }
echo "$OUT" | grep -q "SNAPSHOT_DB_INTEGRITY ok" \
    || { echo "$OUT"; fail "снимок исходной базы должен быть в порядке"; }
echo "$OUT" | grep -q "база из архива не прошла" \
    || { echo "$OUT"; fail "нет сообщения о базе из архива"; }
[ -z "$(backup_archive "$T2")" ] || fail "недоделанный архив не удалён"
echo "PASS: сломанная копия в архиве обнаружена, архив удалён (rc=$RC)"

echo "=== R3. Откат: повреждённый gzip не принимается ==="
make_project new 1
reset_sv
printf 'not a gzip' > "$BASE/broken.tar.gz"
set +e
OUT=$(run_rollback "$BASE/broken.tar.gz" "$BASE/transfer-3" APPLY=1 2>&1)
RC=$?
set -e
[ "$RC" -eq 3 ] || { echo "$OUT"; fail "ожидался rc=3, получен $RC"; }
grep -q "BOT-new" "$PROJ/bot.py" || fail "код изменён при плохом архиве"
echo "PASS: повреждённый архив отклонён до изменений (rc=$RC)"

echo "=== R4. Откат: неполный архив (нет finance_v3.py) не принимается ==="
mkdir -p "$BASE/root-bad/max-finance-stage"
printf 'BOT-old\n' > "$BASE/root-bad/max-finance-stage/bot.py"
cp "$PROJ/finance.db" "$BASE/root-bad/max-finance-stage/finance.db"
tar czf "$BASE/incomplete.tar.gz" -C "$BASE/root-bad" max-finance-stage
reset_sv
set +e
OUT=$(run_rollback "$BASE/incomplete.tar.gz" "$BASE/transfer-4" APPLY=1 2>&1)
RC=$?
set -e
[ "$RC" -eq 3 ] || { echo "$OUT"; fail "ожидался rc=3, получен $RC"; }
echo "$OUT" | grep -q "в архиве нет max-finance-stage/finance_v3.py" || { echo "$OUT"; fail "нет сообщения о неполном архиве"; }
grep -q "BOT-new" "$PROJ/bot.py" || fail "код изменён при неполном архиве"
echo "PASS: неполный архив отклонён до изменений (rc=$RC)"

echo "=== R5. Откат: битая база в архиве — служба не останавливается ==="
make_project new 1
mkdir -p "$BASE/root-corrupt/max-finance-stage"
for f in bot.py finance_v3.py ocr_v3.py reports.py sheets_v3.py; do
    printf 'BOT-old\n' > "$BASE/root-corrupt/max-finance-stage/$f"
done
printf 'this is not a sqlite database\n' > "$BASE/root-corrupt/max-finance-stage/finance.db"
tar czf "$BASE/corrupt-db.tar.gz" -C "$BASE/root-corrupt" max-finance-stage
reset_sv
set +e
OUT=$(run_rollback "$BASE/corrupt-db.tar.gz" "$BASE/transfer-5" APPLY=1 RESTORE_DB=1 2>&1)
RC=$?
set -e
[ "$RC" -eq 3 ] || { echo "$OUT"; fail "ожидался rc=3, получен $RC"; }
echo "$OUT" | grep -q "база в архиве не прошла" || { echo "$OUT"; fail "нет сообщения о базе в архиве"; }
if grep -q "sv down" "$SVLOG"; then fail "служба остановлена до проверки базы"; fi
grep -q "BOT-new" "$PROJ/bot.py" || fail "код изменён при битой базе"
echo "PASS: битая база отклонена до остановки службы (rc=$RC)"

echo "=== R6. Откат: sv down вернул ошибку — файлы не тронуты ==="
make_project new 1
reset_sv
set +e
OUT=$(run_rollback "$ARCHIVE" "$BASE/transfer-6" APPLY=1 SV_DOWN_RC=1 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "$OUT"; fail "ожидался rc=4, получен $RC"; }
echo "$OUT" | grep -q "не смог остановить" || { echo "$OUT"; fail "нет сообщения об ошибке остановки"; }
grep -q "BOT-new" "$PROJ/bot.py" || fail "код изменён, хотя служба не остановлена"
[ "$(db_rows "$PROJ/finance.db")" = "1" ] || fail "база изменена, хотя служба не остановлена"
echo "PASS: ошибка остановки службы остановила откат (rc=$RC)"

echo "=== R7. Откат: sv down «успешен», но служба работает — файлы не тронуты ==="
make_project new 1
reset_sv
set +e
OUT=$(run_rollback "$ARCHIVE" "$BASE/transfer-7" APPLY=1 SV_IGNORE_DOWN=1 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "$OUT"; fail "ожидался rc=4, получен $RC"; }
echo "$OUT" | grep -q "не подтверждена" || { echo "$OUT"; fail "нет сообщения о работающей службе"; }
grep -q "BOT-new" "$PROJ/bot.py" || fail "код изменён при работающем боте"
grep -q "sv up" "$SVLOG" || fail "служба не возвращена в рабочее состояние"
echo "PASS: работающая служба блокирует восстановление (rc=$RC)"

echo "=== R8. Откат: dry-run ничего не меняет ==="
make_project new 1
reset_sv
OUT=$(run_rollback "$ARCHIVE" "$BASE/transfer-8" APPLY=0 2>&1) || { echo "$OUT"; fail "dry-run завершился ошибкой"; }
echo "$OUT" | grep -q "DRY_RUN" || { echo "$OUT"; fail "нет DRY_RUN"; }
grep -q "BOT-new" "$PROJ/bot.py" || fail "dry-run изменил код"
if grep -q "sv down" "$SVLOG"; then fail "dry-run остановил службу"; fi
echo "PASS: dry-run только проверяет архив"

echo "=== R9. Откат: сбой восстановления кода — служба остаётся остановленной ==="
make_project new 1
reset_sv
chmod 555 "$PROJ"
chmod 444 "$PROJ"/*.py
set +e
OUT=$(run_rollback "$ARCHIVE" "$BASE/transfer-9" APPLY=1 2>&1)
RC=$?
set -e
chmod -R u+w "$PROJ"
[ "$RC" -eq 5 ] || { echo "$OUT"; fail "ожидался rc=5, получен $RC"; }
echo "$OUT" | grep -q "код не восстановлен" || { echo "$OUT"; fail "нет сообщения о сбое восстановления"; }
[ "$(cat "$SVSTATE/state")" = "down" ] || fail "служба запущена после сбоя восстановления"
echo "PASS: fail closed при сбое восстановления (rc=$RC)"

echo "=== R10. Откат: успешное применение — код, база и запуск службы ==="
make_project new 1
reset_sv
printf 'stale wal\n' > "$PROJ/finance.db-wal"
OUT=$(run_rollback "$ARCHIVE" "$BASE/transfer-10" APPLY=1 RESTORE_DB=1 2>&1) || { echo "$OUT"; fail "откат завершился ошибкой"; }
echo "$OUT" | grep -q "ROLLBACK_APPLIED" || { echo "$OUT"; fail "нет ROLLBACK_APPLIED"; }
grep -q "BOT-old" "$PROJ/bot.py" || fail "код не откачен"
[ "$(db_rows "$PROJ/finance.db")" = "3" ] || fail "база не откачена"
if [ -e "$PROJ/finance.db-wal" ]; then fail "рядом с восстановленной базой остался старый -wal"; fi
[ "$(cat "$SVSTATE/state")" = "run" ] || fail "служба не запущена после отката"
PRE=$(ls "$BASE/transfer-10"/pre-rollback-*.tar.gz 2>/dev/null | head -n 1)
[ -n "$PRE" ] || fail "нет снимка состояния до отката"
[ -f "$PRE.sha256" ] || fail "нет SHA-256 снимка до отката"
mkdir -p "$BASE/extract10"
tar xzf "$PRE" -C "$BASE/extract10" max-finance-stage/bot.py
grep -q "BOT-new" "$BASE/extract10/max-finance-stage/bot.py" \
    || fail "снимок до отката не содержит прежний код"
echo "PASS: код и база откачены, старый -wal удалён, служба запущена"

echo "=== R11. Откат: sv status не отвечает — остановка не подтверждена ==="
make_project new 1
reset_sv
set +e
OUT=$(run_rollback "$ARCHIVE" "$BASE/transfer-11" APPLY=1 SV_STATUS_FAIL=1 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "$OUT"; fail "ожидался rc=4, получен $RC"; }
echo "$OUT" | grep -q "остановка max-finance не подтверждена" \
    || { echo "$OUT"; fail "нет сообщения о неподтверждённой остановке"; }
grep -q "BOT-new" "$PROJ/bot.py" || fail "код изменён без подтверждённой остановки"
grep -q "sv up" "$SVLOG" || fail "служба не возвращена в рабочее состояние"
echo "PASS: ошибка sv status не считается остановкой (rc=$RC)"

echo "=== R12. Откат: пустой ответ sv status — остановка не подтверждена ==="
make_project new 1
reset_sv
set +e
OUT=$(run_rollback "$ARCHIVE" "$BASE/transfer-12" APPLY=1 SV_STATUS_EMPTY=1 2>&1)
RC=$?
set -e
[ "$RC" -eq 4 ] || { echo "$OUT"; fail "ожидался rc=4, получен $RC"; }
echo "$OUT" | grep -q "пустой ответ" || { echo "$OUT"; fail "нет сообщения о пустом ответе"; }
grep -q "BOT-new" "$PROJ/bot.py" || fail "код изменён без подтверждённой остановки"
echo "PASS: пустой sv status не считается остановкой (rc=$RC)"

echo "=== R13. Откат: RESTORE_DB=1 без базы в архиве — до остановки службы ==="
mkdir -p "$BASE/root-nodb/max-finance-stage"
for f in bot.py finance_v3.py ocr_v3.py reports.py sheets_v3.py; do
    printf 'BOT-old\n' > "$BASE/root-nodb/max-finance-stage/$f"
done
tar czf "$BASE/nodb.tar.gz" -C "$BASE/root-nodb" max-finance-stage
make_project new 1
reset_sv
set +e
OUT=$(run_rollback "$BASE/nodb.tar.gz" "$BASE/transfer-13" APPLY=1 RESTORE_DB=1 2>&1)
RC=$?
set -e
[ "$RC" -eq 3 ] || { echo "$OUT"; fail "ожидался rc=3, получен $RC"; }
echo "$OUT" | grep -q "нет max-finance-stage/finance.db" \
    || { echo "$OUT"; fail "нет сообщения об отсутствии базы"; }
if grep -q "sv down" "$SVLOG"; then fail "служба остановлена до обнаружения отсутствия базы"; fi
grep -q "BOT-new" "$PROJ/bot.py" || fail "код изменён при отсутствии базы в архиве"
echo "PASS: отсутствие базы обнаружено до остановки и замены кода (rc=$RC)"

echo "=== R14. Резервная копия: сбой каталога проверки не оставляет архив ==="
make_project old 2
reset_sv
T14="$BASE/transfer-14"
mkdir -p "$T14"
set +e
OUT=$(TARGET="$T14" PROJECT="$PROJ" PATH="$BIN:$PATH" BREAK_VERIFY_MKDIR=1 sh "$BACKUP" 2>&1)
RC=$?
set -e
[ "$RC" -eq 3 ] || { echo "$OUT"; fail "ожидался rc=3, получен $RC"; }
echo "$OUT" | grep -q "не удалось создать каталог проверки" \
    || { echo "$OUT"; fail "нет сообщения о сбое каталога проверки"; }
[ -z "$(backup_archive "$T14")" ] || fail "непроверенный архив остался на диске"
if ls "$T14"/*.sha256 >/dev/null 2>&1; then fail "SHA-256 непроверенного архива остался"; fi
[ -z "$(ls -A "$T14")" ] || fail "во временном каталоге остались файлы: $(ls -A "$T14")"
echo "PASS: сбой проверки не оставляет ни архива, ни SHA-256 (rc=$RC)"

echo "ALL RECOVERY SIMULATION CHECKS PASSED"
