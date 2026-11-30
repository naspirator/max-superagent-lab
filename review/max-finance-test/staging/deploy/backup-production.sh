#!/data/data/com.termux/files/usr/bin/sh
# Полная резервная копия действующего проекта. Запускать внутри proot Ubuntu:
#   proot-distro login ubuntu -- sh /root/backup-production.sh
#
# База попадает в архив не копированием живого файла, а через sqlite3 backup
# API: снимок согласован, даже если бот пишет в этот момент. Целостность
# проверяется у базы ИЗ АРХИВА, а не у исходного файла: иначе архив может быть
# непригоден, хотя проверка «прошла».
#
# Коды выхода: 2 — не выполнены предусловия, 3 — архив или база не прошли
# проверку. Пока архив не проверен целиком, готовым он не считается: при
# любом сбое (включая нехватку места под временный каталог проверки) файл
# архива и его SHA-256 удаляются, чтобы недоделанную копию нельзя было
# принять за готовую.
set -eu

STAMP=$(date +%Y%m%d-%H%M%S)
TARGET="${TARGET:-/data/data/com.termux/files/home/max-server/transfer}"
PROJECT="${PROJECT:-/root/max-finance-stage}"
NAME=$(basename "$PROJECT")
PARENT=$(dirname "$PROJECT")
OUT="$TARGET/max-finance-prod-$STAMP.tar.gz"
CODE_FILES="bot.py finance_v3.py ocr_v3.py reports.py sheets_v3.py"

[ -f "$PROJECT/bot.py" ] || { echo "Нет проекта: $PROJECT"; exit 2; }
[ -f "$PROJECT/finance.db" ] || { echo "Нет базы: $PROJECT/finance.db"; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "Нет python3"; exit 2; }
mkdir -p "$TARGET"

WORK=$(mktemp -d "$TARGET/.work-$STAMP.XXXXXX")
PART="$WORK/backup.tar"
# DONE=1 выставляется только перед BACKUP_OK. Любой другой выход, включая
# аварийный из-за set -e, удаляет итоговый архив: непроверенная копия не
# должна оставаться на диске рядом с проверенными.
DONE=0
cleanup() {
    status=$?
    rm -rf "$WORK" "$OUT.part" || true
    if [ "$DONE" != "1" ]; then
        rm -f "$OUT" "$OUT.sha256" || true
    fi
    exit "$status"
}
trap cleanup EXIT

fail() {
    code="$1"
    shift
    echo "ОШИБКА: $*"
    echo "Резервная копия не создана (недоделанный архив удалён)."
    rm -f "$OUT" "$OUT.sha256" "$OUT.part"
    exit "$code"
}

echo "=== Согласованный снимок базы ==="
python3 - "$PROJECT/finance.db" "$WORK/finance.db" "$WORK/check.txt" <<'PY' || fail 3 "не удалось снять согласованную копию базы"
import sqlite3
import sys

source_path, snapshot_path, report_path = sys.argv[1], sys.argv[2], sys.argv[3]
source = sqlite3.connect(f"file:{source_path}?mode=ro", uri=True)
try:
    snapshot = sqlite3.connect(snapshot_path)
    try:
        source.backup(snapshot)
    finally:
        snapshot.close()
finally:
    source.close()

check = sqlite3.connect(f"file:{snapshot_path}?mode=ro", uri=True)
try:
    integrity = check.execute("PRAGMA integrity_check").fetchone()[0]
    reports = check.execute("SELECT COUNT(*) FROM daily_reports").fetchone()[0]
finally:
    check.close()
with open(report_path, "w", encoding="utf-8") as handle:
    handle.write(f"{integrity} {reports}\n")
print("SNAPSHOT_DB_INTEGRITY", integrity, "REPORTS", reports)
raise SystemExit(0 if integrity == "ok" else 3)
PY

echo "=== Сборка архива: $OUT ==="
tar cf "$PART" -C "$PARENT" \
    --exclude="$NAME/finance.db" \
    --exclude="$NAME/finance.db-wal" \
    --exclude="$NAME/finance.db-shm" \
    "$NAME" \
    || fail 3 "tar не собрал архив из $PARENT/$NAME"
mkdir -p "$WORK/add/$NAME" \
    || fail 3 "не удалось подготовить каталог для снимка базы"
cp "$WORK/finance.db" "$WORK/add/$NAME/finance.db" \
    || fail 3 "не удалось подготовить снимок базы для архива"
tar rf "$PART" -C "$WORK/add" "$NAME/finance.db" \
    || fail 3 "не удалось добавить снимок базы в архив"
gzip -c "$PART" > "$OUT.part" || fail 3 "не удалось сжать архив"
mv "$OUT.part" "$OUT" || fail 3 "не удалось записать $OUT"
(cd "$TARGET" && sha256sum "$(basename "$OUT")") > "$OUT.sha256" \
    || fail 3 "не удалось записать SHA-256 архива"
(cd "$TARGET" && sha256sum -c "$(basename "$OUT").sha256" >/dev/null 2>&1) \
    || fail 3 "SHA-256 архива не совпадает"

echo "=== Проверка архива ==="
gzip -t "$OUT" || fail 3 "архив повреждён (gzip -t)"
LIST=$(tar tzf "$OUT") || fail 3 "не читается оглавление архива"
for f in $CODE_FILES; do
    printf '%s\n' "$LIST" | grep -qx "$NAME/$f" \
        || fail 3 "в архиве нет $NAME/$f — копия неполная"
done
COUNT_DB=$(printf '%s\n' "$LIST" | grep -cx "$NAME/finance.db" || true)
[ "$COUNT_DB" = "1" ] \
    || fail 3 "в архиве $COUNT_DB записей $NAME/finance.db вместо одной"

echo "=== Проверка базы из архива ==="
# Каталог проверки создаётся ДО проверки базы. Его сбой (например, кончилось
# место) не должен оставлять итоговый архив непроверенным: fail() удаляет его.
mkdir -p "$WORK/verify" || fail 3 "не удалось создать каталог проверки $WORK/verify"
tar xzf "$OUT" -C "$WORK/verify" "$NAME/finance.db" \
    || fail 3 "база не извлекается из архива"
python3 - "$WORK/verify/$NAME/finance.db" "$WORK/check.txt" <<'PY' || fail 3 "база из архива не прошла integrity_check"
import sqlite3
import sys

db_path, report_path = sys.argv[1], sys.argv[2]
db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
try:
    integrity = db.execute("PRAGMA integrity_check").fetchone()[0]
    reports = db.execute("SELECT COUNT(*) FROM daily_reports").fetchone()[0]
finally:
    db.close()
expected = open(report_path, encoding="utf-8").read().split()
print("ARCHIVE_DB_INTEGRITY", integrity, "REPORTS", reports)
if integrity != "ok":
    raise SystemExit(3)
if int(expected[1]) != reports:
    raise SystemExit(3)
PY

DONE=1
echo "BACKUP_OK $OUT"
