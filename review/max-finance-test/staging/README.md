# MAX FINANCE TEST — staging

Тестовый режим внутри действующего Telegram-бота MAX FINANCE. Не заменяет
рабочий бот, не создаёт второго бота и не меняет токен. Рабочая база и
Google-таблица не используются.

## Что здесь лежит

- `maxfinance_test/` — новый тестовый режим: модель отчёта, OCR, словарь,
  хранилище, Telegram-интерфейс, база подтверждённых примеров.
- `bot.py` — копия действующего `bot.py` с тремя точками подключения
  (`import`, вызов `handle_photo`, включение router в `main`).
- `finance_v3.py`, `ocr_v3.py`, `reports.py`, `sheets_v3.py` — копии текущих
  рабочих модулей без изменений (для diff и тестов).
- `tests/` — 121 тест нового режима и изоляции.
- `tests_baseline/` — 7 характеризационных тестов действующего кода.
- `tools/` — проверка API, линий, резервной копии, сравнение OCR, макет UI,
  импорт реестра отложенной выборки (`import_holdout.py`).
- `deploy/` — скрипты резервного копирования, установки после согласования и
  отката.

## Запуск тестов

```bash
python -m pip install -r requirements.txt
python -m pytest tests tests_baseline -q
python tools/verify_regression_catches_settings_bug.py
sh deploy/tests/simulate-install.sh
sh deploy/tests/simulate-recovery.sh
```

То же выполняет job `maxfinance-test` в `.github/workflows/ci.yml`:
чистое окружение Ubuntu, зависимости из PyPI.

## Проверка на реальных фото

```powershell
$env:OCR_DEBUG_DIR="E:\MAX-FINANCE-TEST\reports\ocr-raw"
python tools\evaluate.py
```

## Важно

- Не запускать второй polling на действующем токене.
- Установка в `/root/max-finance-stage` — только после явного согласования
  владельца (`OWNER_APPROVED=1`).
- Перед установкой: `sh deploy/tests/simulate-install.sh` (локальная проверка
  логики, PROD не затрагивается). Скрипты резервного копирования и отката
  проверяются так же: `sh deploy/tests/simulate-recovery.sh`.
- Без `OWNER_APPROVED=1` установщик делает только проверку пакета.
- Для установки рядом с пакетом обязателен `manifest.json` фотобазы
  (`SOURCE/manifest.json`). Установщик останавливает службу (`sv down`) до
  замены файлов и подтверждает остановку только состоянием `down:` из
  `sv status` (код возврата не используется: runit может вернуть rc=0 при
  успешном чтении), импортирует реестр отложенной выборки и запускает
  службу (`sv up`) только после проверки покрытия реестра; без манифеста
  или без записей `holdout` установка не начинается (после импорта — откат
  кода). Если после импорта остановка не подтверждена, файлы не
  откатываются: установка прерывается (rc=5), чтобы не восстанавливать код
  поверх возможно работающей службы. Пока служба остановлена, бот не
  принимает обновления: при аварийном прерывании установки она остаётся
  остановленной — это осознанный fail-safe, поднять вручную:
  `sv up $PREFIX/var/service/max-finance` или откатить код
  `sh deploy/rollback-production.sh` с вопросом к владельцу.
- Ручной/поздний импорт реестра: `python tools/import_holdout.py --manifest
  ../testdata/manifest.json --root <папка данных>`. Он не только добавляет
  записи, но и переводит уже сохранённые примеры этих фото из `train`
  в `holdout`. Подтверждение фото из `holdout` сохраняется как `holdout`
  и не попадает в `few_shot`.
- Все секреты остаются в рабочей папке; в staging их нет.
