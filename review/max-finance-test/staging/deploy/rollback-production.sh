#!/data/data/com.termux/files/usr/bin/sh
# Откат действующего проекта к полной резервной копии.
# Запускать в Termux (не внутри proot), из дома:
#   APPLY=1 sh ~/rollback-production.sh /path/to/max-finance-prod-....tar.gz
# Без APPLY=1 скрипт только проверяет архив и печатает план.
#
# Порядок намеренно fail closed:
#   1. архив проверяется до любых изменений: gzip -t, SHA-256, состав файлов,
#      целостность базы внутри архива, наличие базы при RESTORE_DB=1;
#   2. служба останавливается, и остановка подтверждается явным состоянием
#      down: у успешно выполненного sv status;
#   3. если остановка не подтверждена, файлы не трогаются вообще;
#   4. при ошибке восстановления служба остаётся остановленной: это
#      безопаснее, чем база, восстановленная под работающим ботом.
#
# Коды выхода: 2 — входные данные/предусловия, 3 — архив не прошёл проверку,
# 4 — не удалось остановить службу (ничего не изменено), 5 — сбой
# восстановления (служба остановлена), 6 — служба не поднялась после отката.
set -eu

ARCHIVE="${1:-}"
PROJECT="${PROJECT:-/root/max-finance-stage}"
SERVICE="${SERVICE:-max-finance}"
PREFIX_DIR="${PREFIX:-/data/data/com.termux/files/usr}"
SV_BIN="${SV_BIN:-$PREFIX_DIR/bin/sv}"
SERVICE_DIR="${SERVICE_DIR:-$PREFIX_DIR/var/service/$SERVICE}"
TRANSFER="${TRANSFER:-/data/data/com.termux/files/home/max-server/transfer}"
APPLY="${APPLY:-0}"
RESTORE_DB="${RESTORE_DB:-0}"
CODE_FILES="bot.py finance_v3.py ocr_v3.py reports.py sheets_v3.py"
NAME=$(basename "$PROJECT")
PARENT=$(dirname "$PROJECT")

[ -n "$ARCHIVE" ] || { echo "Укажи архив"; exit 2; }
[ -f "$ARCHIVE" ] || { echo "Архив не найден: $ARCHIVE"; exit 2; }
[ -x "$SV_BIN" ] || { echo "Нет sv: $SV_BIN"; exit 2; }
[ -d "$SERVICE_DIR" ] || { echo "Нет службы: $SERVICE_DIR"; exit 2; }

echo "=== Проверка архива ==="
gzip -t "$ARCHIVE" || { echo "ОШИБКА: архив повреждён (gzip -t): $ARCHIVE"; exit 3; }
if [ -f "$ARCHIVE.sha256" ]; then
    (cd "$(dirname "$ARCHIVE")" && sha256sum -c "$(basename "$ARCHIVE").sha256") \
        || { echo "ОШИБКА: SHA-256 архива не совпадает"; exit 3; }
else
    echo "ВНИМАНИЕ: нет $ARCHIVE.sha256, совпадение SHA-256 не проверено"
fi
LIST=$(tar tzf "$ARCHIVE") || { echo "ОШИБКА: не читается оглавление архива"; exit 3; }
for f in $CODE_FILES; do
    printf '%s\n' "$LIST" | grep -qx "$NAME/$f" \
        || { echo "ОШИБКА: в архиве нет $NAME/$f — это не полная копия проекта"; exit 3; }
done
HAVE_DB=0
if printf '%s\n' "$LIST" | grep -qx "$NAME/finance.db"; then
    HAVE_DB=1
fi
# Предусловие восстановления базы проверяется ДО остановки службы и до
# замены кода: иначе неполный архив обнаруживался бы уже после отката кода,
# когда служба остановлена, а файлы заменены.
if [ "$RESTORE_DB" = "1" ] && [ "$HAVE_DB" != "1" ]; then
    echo "ОШИБКА: RESTORE_DB=1, но в архиве нет $NAME/finance.db. Восстановление не начато."
    exit 3
fi

echo "=== Проверка проекта внутри Ubuntu ==="
# Путь проекта существует внутри proot, а не в Termux: проверять его надо там.
proot-distro login ubuntu -- test -f "$PROJECT/bot.py" \
    || { echo "Нет проекта $PROJECT внутри Ubuntu"; exit 2; }

if [ "$HAVE_DB" = "1" ]; then
    echo "=== Проверка базы внутри архива ==="
    if ! proot-distro login ubuntu -- sh -s "$ARCHIVE" "$NAME" <<'INNER_DB'
set -eu
archive="$1"
name="$2"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar xzf "$archive" -C "$work" "$name/finance.db"
python3 - "$work/$name/finance.db" <<'PY'
import sqlite3
import sys

db = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
try:
    integrity = db.execute("PRAGMA integrity_check").fetchone()[0]
    count = db.execute("SELECT COUNT(*) FROM daily_reports").fetchone()[0]
finally:
    db.close()
print("ARCHIVE_DB_INTEGRITY", integrity, "REPORTS", count)
raise SystemExit(0 if integrity == "ok" else 3)
PY
INNER_DB
    then
        echo "ОШИБКА: база в архиве не прошла integrity_check (или нет python3). Восстановление не начато."
        exit 3
    fi
fi

if [ "$APPLY" != "1" ]; then
    echo "DRY_RUN: архив проверен, изменения не начаты."
    echo "Для применения: APPLY=1 sh $0 $ARCHIVE"
    echo "Служба $SERVICE будет остановлена; база восстанавливается только при RESTORE_DB=1 (сейчас RESTORE_DB=$RESTORE_DB, база в архиве: $HAVE_DB)."
    exit 0
fi

echo "=== Остановка службы $SERVICE ==="
if ! "$SV_BIN" down "$SERVICE_DIR"; then
    echo "ОШИБКА: sv down не смог остановить $SERVICE. Файлы не изменены."
    exit 4
fi
# sv down возвращает успех и тогда, когда процесс игнорирует TERM, а sv status
# может не ответить вовсе. Поэтому остановка подтверждается только явным
# состоянием down: у успешно выполненного status. Пустой ответ, ошибка связи,
# fail:/timeout:/warning: и любое другое состояние означают «не подтверждено»,
# а не «остановлено». Пока остановка не подтверждена, файлы не трогаются.
STOPPED=0
STATUS=""
RC=0
i=0
while [ "$i" -lt 15 ]; do
    if STATUS=$("$SV_BIN" status "$SERVICE_DIR" 2>&1); then
        RC=0
    else
        RC=$?
    fi
    case "$STATUS" in
        down:*)
            if [ "$RC" -eq 0 ] || [ "$RC" -eq 1 ]; then
                STOPPED=1
                break
            fi
            ;;
    esac
    i=$((i + 1))
    sleep 2
done
if [ "$STOPPED" != "1" ]; then
    echo "ОШИБКА: остановка $SERVICE не подтверждена (sv status rc=$RC): ${STATUS:-<пустой ответ>}"
    echo "Восстанавливать базу под работающим ботом нельзя. Файлы не изменены."
    "$SV_BIN" up "$SERVICE_DIR" >/dev/null 2>&1 || true
    exit 4
fi
echo "$STATUS"

STAMP=$(date +%Y%m%d-%H%M%S)
PRE="$TRANSFER/pre-rollback-$STAMP.tar.gz"
mkdir -p "$TRANSFER"
echo "=== Снимок текущего состояния: $PRE ==="
if ! proot-distro login ubuntu -- tar czf "$PRE" -C "$PARENT" "$NAME"; then
    echo "ОШИБКА: не удалось создать снимок текущего состояния. Файлы не изменены."
    echo "Служба остаётся остановленной: подними её вручную после проверки лога."
    exit 5
fi
(cd "$(dirname "$PRE")" && sha256sum "$(basename "$PRE")") > "$PRE.sha256" \
    || { echo "ОШИБКА: не записан SHA-256 снимка $PRE"; exit 5; }

echo "=== Восстановление кода из архива ==="
if ! proot-distro login ubuntu -- tar xzf "$ARCHIVE" -C "$PARENT" \
    "$NAME/bot.py" \
    "$NAME/finance_v3.py" \
    "$NAME/ocr_v3.py" \
    "$NAME/reports.py" \
    "$NAME/sheets_v3.py"
then
    echo "ОШИБКА: код не восстановлен. Служба остаётся остановленной."
    echo "Снимок до отката: $PRE"
    exit 5
fi

if [ "$RESTORE_DB" = "1" ]; then
    echo "=== Восстановление базы из архива (текущая сохранена в $PRE) ==="
    if ! proot-distro login ubuntu -- tar xzf "$ARCHIVE" -C "$PARENT" "$NAME/finance.db"; then
        echo "ОШИБКА: база не восстановлена. Код откачен, служба остановлена."
        echo "Снимок до отката: $PRE"
        exit 5
    fi
    # Старые -wal/-shm от прежней базы нельзя оставлять рядом с восстановленным
    # файлом: SQLite применил бы к нему чужие страницы журнала.
    if ! proot-distro login ubuntu -- sh -s "$PROJECT" <<'INNER_RESTORED'
set -eu
project="$1"
rm -f "$project/finance.db-wal" "$project/finance.db-shm"
python3 - "$project/finance.db" <<'PY'
import sqlite3
import sys

db = sqlite3.connect(sys.argv[1])
try:
    integrity = db.execute("PRAGMA integrity_check").fetchone()[0]
    count = db.execute("SELECT COUNT(*) FROM daily_reports").fetchone()[0]
finally:
    db.close()
print("RESTORED_DB_INTEGRITY", integrity, "REPORTS", count)
raise SystemExit(0 if integrity == "ok" else 3)
PY
INNER_RESTORED
    then
        echo "ОШИБКА: восстановленная база не прошла integrity_check. Служба остановлена, вмешайся вручную."
        echo "Снимок до отката: $PRE"
        exit 5
    fi
fi

echo "=== Запуск службы ==="
if ! "$SV_BIN" up "$SERVICE_DIR"; then
    echo "ОШИБКА: sv up не смог запустить $SERVICE. Код и база откачены, служба остановлена."
    exit 6
fi
sleep 5
STATUS=$("$SV_BIN" status "$SERVICE_DIR" 2>&1 || true)
echo "$STATUS"
case "$STATUS" in
    run:*)
        echo "ROLLBACK_APPLIED $ARCHIVE"
        ;;
    *)
        echo "ОШИБКА: $SERVICE не работает после отката: $STATUS"
        echo "Снимок до отката: $PRE"
        exit 6
        ;;
esac
