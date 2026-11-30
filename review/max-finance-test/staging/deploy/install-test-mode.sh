#!/data/data/com.termux/files/usr/bin/sh
# Установка тестового режима в действующий бот.
#
# Запуск из Termux, не из proot:
#   OWNER_APPROVED=1 sh ~/install-test-mode.sh
#
# Пакет кладётся в Termux home: ~/max-finance-test-deploy
# (изнутри Ubuntu тот же путь виден как
#  /data/data/com.termux/files/home/max-finance-test-deploy).
#
# Обязательные входные данные при OWNER_APPROVED=1:
#   $SOURCE/manifest.json — манифест фотобазы с записями split=holdout.
# Без него установка не начинается: иначе фото отложенной выборки могло бы
# стать обучающим примером.
#
# Порядок: снимок → остановка службы → замена файлов → импорт реестра
# holdout → запуск. Служба останавливается ДО замены файлов: runit
# перезапускает процесс сразу после его завершения, поэтому падение старого
# процесса в окне замены автоматически подняло бы новый код до импорта
# реестра. sv down отключает автозапуск, и в этом окне службу может поднять
# только установщик — после проверки реестра. Реестр импортируется ДО
# запуска: новый код не должен принимать подтверждения, пока отложенная
# выборка не защищена. Хранилище берётся из .env бота (FINANCE_TEST_DIR)
# через ту же функцию, что и в bot.py.
#
# Без OWNER_APPROVED=1 скрипт только проверяет пакет и ничего не меняет.
# Установка выполняется только после явного согласования владельца.
set -eu

OWNER_APPROVED="${OWNER_APPROVED:-0}"
SOURCE="${SOURCE:-$HOME/max-finance-test-deploy}"
PROJECT="${PROJECT:-/root/max-finance-stage}"
SERVICE="${SERVICE:-max-finance}"
PREFIX_DIR="${PREFIX:-/data/data/com.termux/files/usr}"
SV_BIN="${SV_BIN:-$PREFIX_DIR/bin/sv}"
SERVICE_DIR="${SERVICE_DIR:-$PREFIX_DIR/var/service/$SERVICE}"
PYTHON="$PROJECT/.venv/bin/python"
MANIFEST="${MANIFEST:-$SOURCE/manifest.json}"

[ -d "$SOURCE/maxfinance_test" ] || { echo "Нет пакета: $SOURCE"; exit 2; }
[ -f "$SOURCE/bot.py" ] || { echo "Нет bot.py в пакете"; exit 2; }
[ -x "$SV_BIN" ] || { echo "Нет sv: $SV_BIN"; exit 2; }
[ -d "$SERVICE_DIR" ] || { echo "Нет службы: $SERVICE_DIR"; exit 2; }
proot-distro login ubuntu -- test -x "$PYTHON" || { echo "Нет python проекта: $PYTHON"; exit 2; }

# Проверка синтаксиса и импорта выполняется тем же интерпретатором и в том
# же окружении, в котором работает бот. Ничего не копирует.
check_package() {
    src="$1"
    proot-distro login ubuntu -- sh -s "$src" "$PYTHON" <<'INNER_CHECK'
set -eu
src="$1"
python="$2"
"$python" -m py_compile "$src/bot.py"
for f in "$src"/maxfinance_test/*.py; do "$python" -m py_compile "$f"; done
cd "$src"
"$python" -c 'import maxfinance_test; print("TEST_PACKAGE_OK")'
INNER_CHECK
}

echo "=== Проверка пакета ==="
if ! check_package "$SOURCE"; then
    echo "ОШИБКА: пакет не компилируется или не импортируется. Установка не начата."
    exit 2
fi
echo "PACKAGE_COMPILE_OK"

if [ "$OWNER_APPROVED" != "1" ]; then
    echo "DRY_RUN: пакет проверен. Установка не выполнена; нужно явное OWNER_APPROVED=1."
    exit 0
fi

if [ ! -f "$MANIFEST" ]; then
    echo "ОШИБКА: нет манифеста фотобазы $MANIFEST (нужен файл с записями split=holdout)."
    echo "Установка не начата: без реестра holdout отложенная выборка попадала бы в обучение."
    exit 2
fi

# Единое чтение состояния службы. Доверять можно только комбинации:
# rc=0, вывод начинается с run: и PID извлечён. Любой другой результат —
# «состояние не подтверждено», а не «вероятно, работает».
read_status() {
    label="$1"
    if STATUS_TEXT=$("$SV_BIN" status "$SERVICE_DIR" 2>&1); then
        STATUS_RC=0
    else
        STATUS_RC=$?
    fi
    echo "$STATUS_TEXT"
    STATUS_PID=$(printf '%s\n' "$STATUS_TEXT" | sed -n 's/.*(pid \([0-9][0-9]*\)).*/\1/p' | head -n 1)
    case "$STATUS_TEXT" in
        run:*) STATUS_RUN=1 ;;
        *) STATUS_RUN=0 ;;
    esac
}

echo "=== Исходное состояние службы $SERVICE ==="
# PID до установки — доказательство того, что после sv restart работает
# ДРУГОЙ процесс. Если состояние службы определить нельзя, установка не
# начинается: иначе старый процесс можно принять за новый.
read_status initial
if [ "$STATUS_RUN" -ne 1 ]; then
    echo "ОШИБКА: служба $SERVICE не работает (sv status rc=$STATUS_RC). Установка не начата."
    echo "Нужен работающий бот: иначе нельзя доказать, что после перезапуска запущен новый код."
    exit 2
fi
if [ "$STATUS_RC" -ne 0 ]; then
    echo "ОШИБКА: sv status вернул ошибку (rc=$STATUS_RC). Установка не начата."
    exit 2
fi
if [ -z "$STATUS_PID" ]; then
    echo "ОШИБКА: не удалось определить PID службы $SERVICE из sv status. Установка не начата."
    exit 2
fi
PID0=$STATUS_PID
echo "PID0=$PID0"

STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_DIR="$HOME/max-server/transfer"
PRE="$BACKUP_DIR/pre-install-$STAMP.tar.gz"
mkdir -p "$BACKUP_DIR"

echo "=== Снимок кода до установки: $PRE ==="
# Снимок только заменяемых файлов. База, .venv и остальные рабочие данные
# не копируются и не откатываются: откат базы без отдельного подтверждения
# запрещён (docs/ROLLBACK.md).
if ! proot-distro login ubuntu -- sh -s "$PROJECT" "$PRE" <<'INNER_SNAP'
set -eu
project="$1"
pre="$2"
cd "$project"
if [ -e maxfinance_test ]; then
    tar czf "$pre" bot.py maxfinance_test
else
    tar czf "$pre" bot.py
fi
INNER_SNAP
then
    rm -f "$PRE" "$PRE.sha256"
    echo "ОШИБКА: не удалось создать снимок кода. Установка не начата."
    exit 2
fi
sha256sum "$PRE" > "$PRE.sha256"
if ! sha256sum -c "$PRE.sha256" >/dev/null; then
    rm -f "$PRE" "$PRE.sha256"
    echo "ОШИБКА: SHA-256 снимка не совпадает. Установка не начата."
    exit 2
fi
proot-distro login ubuntu -- tar tzf "$PRE" >/dev/null

echo "=== Остановка службы $SERVICE перед заменой кода ==="
# Остановка ДО замены файлов. Пока файлы заменяются, старый процесс ещё
# работает под наблюдением runit; его падение в этом окне автоматически
# подняло бы уже заменённый bot.py — до импорта реестра holdout. sv down
# отключает автозапуск, поэтому в окне между заменой и импортом службу может
# поднять только установщик, и только после проверки реестра. Остановка
# обязана быть подтверждена состоянием, а не кодом возврата.
if ! "$SV_BIN" down "$SERVICE_DIR"; then
    echo "ОШИБКА: sv down вернул ошибку. Файлы не изменены."
    exit 2
fi
STOP_TRIES=0
STOP_CONFIRMED=0
while [ "$STOP_TRIES" -lt 10 ]; do
    STOP_TRIES=$((STOP_TRIES + 1))
    read_status stopping
    if [ "$STATUS_RC" -eq 1 ] && [ "$STATUS_RUN" -eq 0 ]; then
        case "$STATUS_TEXT" in
            down:*) STOP_CONFIRMED=1; break ;;
        esac
    fi
    sleep 1
done
if [ "$STOP_CONFIRMED" -ne 1 ]; then
    echo "ОШИБКА: служба $SERVICE не подтвердила остановку (run=$STATUS_RUN, rc=$STATUS_RC). Установка не начата, файлы не изменены."
    exit 2
fi
echo "SERVICE_STOPPED pid=$PID0"

rollback() {
    echo "=== ОТКАТ: восстанавливаю bot.py и maxfinance_test из $PRE ==="
    if ! sha256sum -c "$PRE.sha256" >/dev/null 2>&1; then
        echo "ОШИБКА: SHA-256 снимка не совпадает, автоматический откат невозможен: $PRE"
        return 0
    fi
    if ! proot-distro login ubuntu -- sh -s "$PROJECT" "$PRE" <<'INNER_ROLLBACK'
set -eu
project="$1"
pre="$2"
cd "$project"
rm -rf maxfinance_test
tar xzf "$pre" -C "$project"
INNER_ROLLBACK
    then
        echo "ОШИБКА: не удалось восстановить код из снимка: $PRE"
        return 0
    fi
    # Останавливаем и поднимаем службу через up: если она была остановлена
    # перед заменой файлов, up запускает восстановленный старый код. restart
    # нужен, когда откат происходит уже после запуска нового кода.
    if ! "$SV_BIN" up "$SERVICE_DIR"; then
        echo "ОШИБКА: служба $SERVICE не поднята после отката кода. Проверь вручную: $SV_BIN status $SERVICE_DIR"
    fi
    if ! "$SV_BIN" restart "$SERVICE_DIR"; then
        echo "ОШИБКА: служба $SERVICE не перезапущена после отката кода. Проверь вручную: $SV_BIN up $SERVICE_DIR"
    fi
    sleep 6
    "$SV_BIN" status "$SERVICE_DIR" || true
}

echo "=== Установка файлов ==="
if ! proot-distro login ubuntu -- sh -s "$SOURCE" "$PROJECT" "$STAMP" <<'INNER_INSTALL'
set -eu
src="$1"
project="$2"
stamp="$3"
python="$project/.venv/bin/python"
incoming="$project/.incoming-$stamp"
old="$project/.previous-$stamp"
cleanup() { rm -rf "$incoming"; }
trap cleanup EXIT

rm -rf "$incoming" "$old"
mkdir -p "$incoming"
cp -a "$src/bot.py" "$incoming/bot.py"
cp -a "$src/maxfinance_test" "$incoming/maxfinance_test"
rm -rf "$incoming/maxfinance_test/__pycache__"
# Проверяем новый пакет ДО замены рабочих файлов.
cd "$incoming"
"$python" -c 'import maxfinance_test; print("TEST_PACKAGE_OK")'

cd "$project"
if [ -e "$project/maxfinance_test" ]; then
    mv "$project/maxfinance_test" "$old"
fi
mv "$incoming/maxfinance_test" "$project/maxfinance_test"
cp "$incoming/bot.py" "$project/.bot.py.new"
mv "$project/.bot.py.new" "$project/bot.py"
rm -rf "$old"
rm -rf "$project/maxfinance_test/__pycache__"
echo "TEST_PACKAGE_SWAPPED"
INNER_INSTALL
then
    echo "ОШИБКА установки файлов. Рабочий код восстанавливается из снимка."
    rollback
    exit 3
fi

echo "=== Импорт реестра отложенной выборки ==="
# Импорт выполняется ДО перезапуска: новый код не должен начать принимать
# подтверждения, пока реестр не импортирован. Хранилище вычисляет та же
# функция maxfinance_test.integration.test_store_root, что и в bot.py, после
# загрузки .env бота. Проверяется не факт вызова, а покрытие реестра: каждый
# SHA-256 из манифеста присутствует в holdout и отсутствует в train.
if ! proot-distro login ubuntu -- sh -s "$PROJECT" "$MANIFEST" "$PYTHON" <<'INNER_HOLDOUT'
set -eu
project="$1"
manifest="$2"
python="$3"
[ -f "$manifest" ] || { echo "Нет манифеста фотобазы: $manifest"; exit 2; }
cd "$project"
"$python" - "$project" "$manifest" <<'PY'
import json
import sys
from pathlib import Path

project = Path(sys.argv[1]).resolve()
manifest = Path(sys.argv[2])
sys.path.insert(0, str(project))

# .env загружается так же, как в bot.py: без override, до чтения переменных.
try:
    from dotenv import load_dotenv
except ImportError:
    print("HOLDOUT_NO_DOTENV")
    raise SystemExit(2)
load_dotenv(project / ".env")

from maxfinance_test.integration import test_store_root
from maxfinance_test.store import ModeStore

records = json.loads(manifest.read_text(encoding="utf-8")).get("records", [])
wanted = sorted({
    str(record.get("sha256") or "").strip().lower()
    for record in records
    if isinstance(record, dict) and str(record.get("split") or "").strip().lower() == "holdout"
})
if not wanted:
    print("HOLDOUT_MANIFEST_EMPTY")
    raise SystemExit(2)

store = ModeStore(test_store_root(project))
store.initialize()
added = store.import_holdout(records, source=manifest.name)
registry = {item["photo_sha"] for item in store.holdout_photos()}
train = {item["photo_sha"] for item in store.examples("train")}
missing = [sha for sha in wanted if sha not in registry]
leaks = [sha for sha in wanted if sha in train]
print("HOLDOUT_IMPORT added", added, "registry", len(registry), "root", store.root)
if missing:
    print("HOLDOUT_MISSING", len(missing))
    raise SystemExit(2)
if leaks:
    print("HOLDOUT_TRAIN_LEAK", len(leaks))
    raise SystemExit(2)
PY
INNER_HOLDOUT
then
    echo "ОШИБКА: реестр отложенной выборки не импортирован или не покрывает манифест. Выполняю откат кода."
    rollback
    exit 4
fi

echo "=== Проверка, что служба всё ещё остановлена ==="
# Пока шёл импорт, службу не должен был поднять никто: иначе новый код уже
# принимал бы подтверждения с неполным реестром. Проверка выполняется после
# импорта и до запуска: любое расхождение ведёт к остановке и откату.
read_status still_stopped
if [ "$STATUS_RUN" -ne 0 ]; then
    echo "ОШИБКА: служба $SERVICE запустилась во время установки (pid ${STATUS_PID:-неизвестно}, run=$STATUS_RUN, rc=$STATUS_RC): новый код мог принять данные до импорта реестра. Останавливаю службу и выполняю откат кода."
    "$SV_BIN" down "$SERVICE_DIR" >/dev/null 2>&1 || true
    rollback
    exit 4
fi

echo "=== Запуск службы $SERVICE ==="
# Только после успешного импорта реестра. Новый процесс обязан быть другим:
# прежний PID означает, что запущен старый код (или запуск не произошёл).
if ! "$SV_BIN" up "$SERVICE_DIR"; then
    echo "ОШИБКА: sv up вернул ошибку. Выполняю откат кода."
    rollback
    exit 4
fi
sleep 6
read_status after_start_1
if [ "$STATUS_RC" -ne 0 ] || [ "$STATUS_RUN" -ne 1 ] || [ -z "$STATUS_PID" ]; then
    echo "ОШИБКА: служба $SERVICE не подтвердила запуск (run=$STATUS_RUN, pid=${STATUS_PID:-неизвестно}, rc=$STATUS_RC). Выполняю откат кода."
    rollback
    exit 4
fi
PID1=$STATUS_PID
if [ "$PID1" = "$PID0" ]; then
    echo "ОШИБКА: служба $SERVICE работает прежним процессом (pid $PID1): новый код не запущен. Выполняю откат кода."
    rollback
    exit 4
fi
sleep 4
read_status after_start_2
if [ "$STATUS_RC" -ne 0 ] || [ "$STATUS_RUN" -ne 1 ] || [ -z "$STATUS_PID" ]; then
    echo "ОШИБКА: служба $SERVICE не подтвердила устойчивый запуск (run=$STATUS_RUN, pid=${STATUS_PID:-неизвестно}, rc=$STATUS_RC). Выполняю откат кода."
    rollback
    exit 4
fi
if [ "$PID1" != "$STATUS_PID" ]; then
    echo "ОШИБКА: служба $SERVICE перезапускается (crash-loop). Выполняю откат кода."
    rollback
    exit 4
fi

echo "INSTALLED. Проверь лог: tail -n 100 \$PREFIX/var/log/sv/max-finance/current"
