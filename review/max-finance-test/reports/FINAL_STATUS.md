# MAX FINANCE TEST — текущий статус

Дата: 30.11.2026, 19:10 MSK.

## Готово

- Найден действующий бот `@ShinomontazhFinance_bot` на Samsung S20 FE /
  Termux / proot Ubuntu; служба `max-finance` работает (PID 20786).
- Сделана полная резервная копия проекта, `.env`, ключей и `finance.db`
  (32,6 МБ, телефон + Windows). Проверены SHA-256 и восстановление.
- В отдельном staging реализован режим `MAX FINANCE TEST` в том же боте:
  отдельная SQLite, отдельные фото, без записи в рабочую Google-таблицу.
- Полное ручное редактирование: сумма, каждое слагаемое, знак, сотрудник,
  буква, категория, источник, add/delete/split/merge/order/date/line/rerun/undo.
- Линия по SHA фото, словарь П/Р/R/В/V/Т/Д/Л/ДИМ, база подтверждённых
  примеров, backup/restore.
- Fail-closed изоляция TEST: при потере, повреждении или неполной схеме
  тестовой БД блокируются команды, фото и свободный текст.
- **117 тестов нового режима + 7 baseline, 0 failures**, плюс пройденный
  отрицательный контроль регрессионного теста.
  `reports/tests-at-head.txt`, `reports/tests-round5-win.txt`.
- Независимый прогон в чистом окружении CI (196b49d): 124 passed,
  отрицательный контроль OK, установщик 9/9, восстановление 10/10 —
  `reports/ci-run.txt`.
- Независимая приёмка ChatGPT Desktop: девять циклов; девятый — **APPROVE**
  (код `cad6262`). Транскрипты и вердикты: `reports/chatgpt-review-*.txt`.
- Независимая проверка Superagent: цикл 10 — **REVISE** (1 BLOCKER, 3 MAJOR);
  все замечания исправлены, нужен повторный вердикт.

## Вердикты по циклам

1. Цикл 1 — 8 BLOCKER, 19 MAJOR.
2. Цикл 2 — B01, B03, B04 и др.
3. Цикл 3 — OCR −500→+500, B01 при отсутствии файла БД, ошибка установщика;
   MAJOR: сброс «Я сверил фото», подтверждение старой сводкой, restore/verify.
4. Цикл 4 (HEAD 5fd4eab) — B01: потеря БД вместе с маркером возвращала
   пользователя в WORK.
5. Цикл 5 (HEAD c536711) — B01: пустой (0 байт) файл `test_finance.db`
   считался живой базой; MAJOR: `restore()` не переносил `installed`.
6. Цикл 6 (HEAD ccee903) — B01: неполная схема БД (таблица `settings`
   потеряна, `meta` жива) возвращала в WORK; MAJOR: новые тесты вызывали
   обработчики напрямую, минуя диспетчер aiogram.
7. Цикл 7 (HEAD 423ec13) — новых BLOCKER нет. MAJOR: регрессионный тест на
   потерю `settings` стартовал с уже восстановленной базы и проходил на любой
   реализации `_has_schema()`.
8. Цикл 8 (HEAD f5f28f1) — **BLOCKED** технически: в среде проверки нет
   `aiogram` и сети для повторного прогона; новых BLOCKER/MAJOR нет,
   замечание седьмого цикла закрыто.
9. Цикл 9 (HEAD 95a74cf) — **APPROVE**, новых замечаний нет. Предмет проверки:
   независимый прогон CI (`reports/ci-run.txt`) как замена повторному запуску
   в среде ChatGPT.
10. Цикл 10 (HEAD 196b49d) — **REVISE** Superagent: BLOCKER — откат PROD под
    работающим ботом; MAJOR — ложный `INSTALLED`, holdout мог попасть в
    обучающие примеры, проверялась исходная база вместо базы из архива. Все
    четыре исправлены, добавлены тесты и симулятор восстановления.

## Исправлено после цикла 7 (раунд 5)

1. `tests/test_dispatch_isolation.py`: сценарий шестого цикла начинается со
   **здоровой** базы (`recovered=False`), затем включается TEST, удаляются
   таблица `settings` и маркер `active/1`; предусловие проверяет полноту схемы
   до повреждения.
2. Мета-тест `test_old_schema_check_would_let_user_back_into_work`: с
   `_has_schema()` из `ccee903` тот же сценарий обязан вернуть пользователя в
   WORK (`recovered=False`, все три обновления доставлены). Это доказывает, что
   регрессионный тест не пустой.
3. `tools/verify_regression_catches_settings_bug.py` — тот же контроль вне
   pytest: `OLD_IMPLEMENTATION=FAIL`, `CURRENT_IMPLEMENTATION=PASS`,
   `NEGATIVE_CONTROL=OK`.
4. `tools/make_changes_manifest.py`: манифест больше не включает
   `.pytest_cache` и внутренние скрипты раундов.

Итог: **117 + 7 baseline, 0 failures**; независимый прогон CI — **124 passed**
(117 + 7), `NEGATIVE_CONTROL=OK`, установщик 9/9, восстановление 10/10 —
`reports/ci-run.txt`. Девятый цикл ChatGPT — **APPROVE** (код `cad6262`),
десятый цикл Superagent — **REVISE**, замечания исправлены.

## Исправлено ранее (раунды 1–4)

- Установщик: откат только кода (без живой БД), привязка к `$PROJECT`,
  два замера PID вместо одного `sv status`, `$PREFIX/bin/sv`, проверка
  `sha256sum -c`, атомарная замена, откат только кода при сбое. Проверено
  dry-run на телефоне и симуляцией семи сценариев
  (`reports/installer-simulation.txt`).
- `installed` пишется при первой установке; если БД исчезла, пуста или её
  схема неполная — `meta.recovered=1`, рабочие операции блокируются;
  `REQUIRED_TABLES` требует все девять таблиц схемы v1.
- `backup`/`restore` переносят `installed`; при первой установке
  `initialize()` читает `meta.recovered` из существующей БД.
- Интеграционные тесты через настоящий `Dispatcher.feed_update` и `Bot` с
  сессией без сети (`tests/test_dispatch_isolation.py`).
- Регрессии: устаревшая сводка, завершение отчёта после сбоя OCR, обязательное
  фото в `verify_backup`, путь к фото в Undo после `restore`, числовой
  `item_id`, карточка сотрудника, ID после деактивации, знак в ансамбле.

## Что осталось

1. **Повторная проверка Superagent.** Цикл 10 закрыт: REVISE получен
   30.11.2026, все четыре замечания исправлены (`cad6262` → `196b49d`),
   CI на новой вершине — success. Нужен новый вердикт по исправлениям:
   текст Issue — `reports/SUPERAGENT_TRIGGER.md`.
2. **Точность OCR недостаточна для автоматической сдачи:** суммы 82,8%,
   сотрудники 42,1%, категории 75,9%, полностью верных 0/5. Поэтому режим
   рассчитан на ручную проверку каждой позиции — это заявленное поведение,
   а не скрытый дефект.
3. **Живой Telegram не тестировался:** второй polling на действующем токене
   запрещён до согласования владельца.

## PROD

Не изменялся (проверено по SSH на телефон):

- служба `max-finance`: `run`, PID 20786 (uptime 727971 с);
- `/root/max-finance-stage/bot.py`:
  `48FBB5D6852BF5F48741447396739DFC02C9D9F4E5752193061FD74F4DCCC740`;
- `/root/max-finance-stage/finance.db`:
  `438ECC57A92CDBA7541FC1D726F27D0FCBC865429A3872BA788A525D01BF7F06`;
  совпадает с резервной копией;
- `maxfinance_test` и `test-mode` в PROD отсутствуют;
- рабочая БД и Google-таблица не перезаписывались;
- токен и сотрудники не менялись;
- внедрение, merge и отправка владельцу не выполнялись.

Повторная проверка 27.11.2026, 22:47 MSK: служба `run` (pid 20786), оба
SHA-256 совпадают с указанными выше, тестовых артефактов в proot нет.
Отдельно проверены токены: на токене `@ShinomontazhFinance_bot` работает один
процесс; `@Shin_Kas_New_bot` и `@Kas4a_shin_nn_bot` — другие боты
(`max-server/bots/shinomontazh`), второго polling на рабочем токене нет.
В раунде 9 повторно подключиться не удалось: телефон отвечает на ping, но
`sshd` не слушает (Connection refused) — записей в PROD не было, попытка была
только на чтение.

В раунде 10 подключение к телефону не выполнялось: правки касались только
staging и проверялись симуляторами на ПК; скрипты PROD не запускались.
Последние подтверждённые SHA-256 PROD остаются в силе.

## Где смотреть

- Технический отчёт: `reports/MAX_FINANCE_TEST_REPORT.md`
- Ответы на вердикты: `reports/REVIEW_RESPONSE.md`
- Diff и манифест: `reports/changes.diff`
- Трассировка требований: `reports/REQUIREMENTS_TRACEABILITY.md`
- Метрики: `reports/evaluation.json`
- Тесты и отрицательный контроль: `reports/tests-at-head.txt`
- Независимый прогон в CI: `reports/ci-run.txt`
- Проверка установщика: `reports/installer-simulation.txt` (9 сценариев)
- Проверка резервной копии и откката: `reports/recovery-simulation.txt`
  (10 сценариев)
- Вердикты: `reports/chatgpt-review-cycle*.txt` (1–9),
  седьмой — `chatgpt-review-cycle7-verdict.txt`,
  восьмой — `chatgpt-review-cycle8-verdict.txt`,
  девятый (APPROVE) — `chatgpt-review-cycle9-verdict.txt`
- Запуск ревью Superagent: `reports/SUPERAGENT_TRIGGER.md`
- Откат: `staging/docs/ROLLBACK.md`
- PR: https://github.com/naspirator/max-superagent-lab/pull/38
  (ветка `review/max-finance-test-20261127`, HEAD `196b49d`;
  архивный снимок — `review-package-13.tar.gz` на `f5f28f1`)

## Следующий шаг

1. Для снятия последнего блокера — новый Issue от `naspirator` (человек) по
   `reports/SUPERAGENT_TRIGGER.md`; текст для повторной проверки исправлений
   десятого цикла — там же. Вердикт Superagent добавляется в этот же пакет.
2. При двух независимых вердиктах — показать владельцу отчёт с кнопками
   «Принять / Доработать / Полный отчёт / Пауза».
3. Только после явного «Принять» — установка на телефон по
   `deploy/install-test-mode.sh` с `OWNER_APPROVED=1`.
