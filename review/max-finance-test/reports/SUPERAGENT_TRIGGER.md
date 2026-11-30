# Как запустить независимую проверку Superagent

Superagent работает: WSL-дистрибутив `Ubuntu-Superagent`, панель
`http://127.0.0.1:3082`, источник GitHub включён. PR #38 создан; актуальная
вершина и вердикты — в обновлениях в конце файла (сейчас `9344a91`).

## Почему проверка не запустилась сама

Проверены фактические настройки и код источника GitHub, а не предположения:

1. В политике разрешены два аккаунта:
   `{"github":{"allowed":[{"id":"naspirator"},{"id":"max535max"}]}}`.
2. Включён только поток Issues:
   `observeIssues: true`, `observePulls: false`, `observeComments: false`.
   Значит, комментарии к Issue/PR **не** создают триггер; новый Issue — создаёт.
3. Поток Issues стартовал `2026-11-27T16:08:34Z`, а Issue #39 создан
   `16:07:56Z` — то есть **до** старта потока и уже не считается новым.
4. `src/sources/github.ts:227` пропускает элементы, автор которых совпадает с
   логином агента (`if sameName(item.user.login, login) continue`), а
   `github-trigger.ts:63` ставит для self-authored `human=false`.

Итог: ни комментарий, ни Issue #39 (создан агентом `max535max`) проверку не
запустят. Нужен **новый Issue от аккаунта `naspirator`**.

## Что нужно сделать человеку

Открыть новый Issue: https://github.com/naspirator/max-superagent-lab/issues/new

Формат ниже — тот же, что в сработавших триггерах #34 (PR #31) и #37 (PR #36):
там отзыв появлялся именно после такого Issue от `naspirator`.

**Заголовок:**

```text
MAX Review: PR #38 @cad6262757b5
```

**Текст:**

```text
@max535max You are MAX Reviewer, an independent reviewer. Do not modify files, push, approve or merge.
Review pull request #38 at commit cad6262757b507a88bb031080e882b3958822c3b (last code commit; everything after it is reports/CI only - verify with: git log --name-only cad6262..origin/review/max-finance-test-20261127) in naspirator/max-superagent-lab against main.

Original task:
Модернизировать действующий проект MAX FINANCE (Telegram-бот распознавания
рукописных финансовых отчётов шиномонтажа с записью в Google Таблицы): найти
проект, фотобазу и сервер; сделать полную резервную копию; реализовать
изолированный режим «MAX FINANCE TEST» в том же боте с полным ручным
редактированием, линией распознавания, словарём сотрудников и базой
подтверждённых примеров; провести тестирование, независимую проверку Superagent
и независимую приёмку ChatGPT, не внедряя изменения в PROD без явного
согласования владельца.

Where to look:
- Reports: review/max-finance-test/reports/ — MAX_FINANCE_TEST_REPORT.md,
  FINAL_STATUS.md, REVIEW_RESPONSE.md, REQUIREMENTS_TRACEABILITY.md, ci-run.txt
- Code: review/max-finance-test/staging/ (bot.py, maxfinance_test/*)
- Tests: review/max-finance-test/staging/tests + tests_baseline
- Deploy: review/max-finance-test/staging/deploy/ (install-test-mode.sh, rollback-production.sh, backup-production.sh)
- Diff: gh pr diff 38 --repo naspirator/max-superagent-lab (85 files, ~12.8k lines; most volume is the report files)

Actions:
- Read the diff and the code. Check: mode isolation (separate TEST sheet, separate
  SQLite, no PROD sync/polling), manual editing (signs, split/merge, order, undo),
  recognition line (minus sign, struck rows, bbox), employee dictionary, confirmed
  examples/holdout, backup/restore, fail-closed behaviour.
- Check that tests actually cover the claims. If useful:
  cd review/max-finance-test/staging && python -m pip install -r requirements.txt && python -m pytest tests tests_baseline
- Post exactly one comment on PR #38:
  gh pr comment 38 --repo naspirator/max-superagent-lab --body "..."
- Verdict format: first line VERDICT: APPROVE | REVISE | BLOCKED, then only new
  BLOCKER/MAJOR findings with file and line. Do not publish review and do not
  change the PR.
```

Новый Issue будет создан после старта потока Issues, поэтому Superagent его
увидит и создаст тикет.

## Альтернатива: включить комментарии

В панели Superagent можно включить `observeComments` (и/или `observePulls`) в
настройках источника GitHub, после чего комментарий человека в существующем
Issue/PR тоже станет триггером. Это изменение конфигурации Superagent, а не
PROD-бота MAX FINANCE.

## Что произойдёт дальше

1. Superagent увидит human-триггер и возьмёт Issue/PR в работу.
2. Проверит код, тесты и отчёты, при возможности прогонит набор.
3. Оставит отзыв в PR/Issue или вернёт результат в свою панель.

## Чего делать нельзя

- комментировать от `max535max` и ждать human-триггера — он будет пропущен;
- ждать триггер от комментария в Issue #39 при выключенном `observeComments`;
- выдавать собственную проверку за Superagent-ревью;
- вносить изменения в PROD до APPROVE и согласования владельца.

## Обновление после девятого цикла (27.11.2026, 23:45 MSK)

- Приёмка ChatGPT: девятый цикл вернул **APPROVE** без новых замечаний —
  `reports/chatgpt-review-cycle9-verdict.txt`.
- Вершина ветки сейчас `0065eff` (последний code-коммит по-прежнему `cad6262`;
  после него только `.github/workflows/ci.yml`, счётчик тестов в
  `staging/README.md` и отчёты).
- CI на вершине: run 46065132876 — success.
- Superagent-ревью остаётся единственной незакрытой независимой проверкой.

## Обновление после десятого цикла (30.11.2026, 19:10 MSK)

- Superagent-ревью получено: цикл 10 — **REVISE** (`VERDICT: REVISE` в PR #38,
  комментарий от `naspirator`, 30.11.2026 15:40 UTC). Отдельный Issue для этого
  не понадобился.
- Все четыре замечания исправлены: `1650a71` (код, тесты, симуляторы),
  `196b49d` (шаг CI с симулятором восстановления).
- Ветка: `review/max-finance-test-20261127`, HEAD `196b49d`. Всё после него —
  только отчёты.
- CI: run 46455581383 — success, 124 passed, `NEGATIVE_CONTROL=OK`,
  установщик 9/9, восстановление 10/10.

### Что нужно для повторной проверки

Новый Issue от `naspirator` (человек): https://github.com/naspirator/max-superagent-lab/issues/new

**Заголовок:**

```text
MAX Review: PR #38 @196b49d2dea
```

**Текст:**

```text
@max535max You are MAX Reviewer, an independent reviewer. Do not modify files, push, approve or merge.
Review pull request #38 at commit 196b49d2dea2a16264118fefc674ef8a15289d85 (last commit with code or CI; everything after it is reports only - verify with: git log --name-only 196b49d..origin/review/max-finance-test-20261127) in naspirator/max-superagent-lab against main.

Previous verdict (cycle 10) was REVISE with 1 BLOCKER and 3 MAJOR. They were fixed in 1650a71. Check exactly these four, and try to break the new logic:

1. BLOCKER deploy/rollback-production.sh - the project path is now checked inside
   Ubuntu (proot-distro login), not in Termux; the archive is verified (gzip -t,
   SHA-256, all five code files, PRAGMA integrity_check of the DB extracted from
   the archive) before anything changes; sv down must succeed AND be confirmed by
   sv status, otherwise no files are touched; any restore failure leaves the
   service stopped (exit codes 2/3/4/5/6); stale finance.db-wal/-shm are removed
   after a DB restore and the restored DB is rechecked.
2. MAJOR deploy/install-test-mode.sh - sv restart errors abort with code rollback;
   the install only reports INSTALLED when the PID actually changed, so a silent
   no-op restart is detected.
3. MAJOR holdout leak - schema 2 adds table holdout(photo_sha,image,note,
   imported_at); record_confirmed forces split="holdout" for a SHA-256 registered
   in the registry even if the caller asks for train; the owner sees it in the
   confirmation message; tools/import_holdout.py imports the registry from the
   photo-base manifest.json.
4. MAJOR deploy/backup-production.sh - the DB is snapshotted through the sqlite3
   backup API (consistent while the bot writes), finance.db/-wal/-shm are excluded
   from tar and the snapshot is added once; integrity_check and the report count
   are checked on the DB extracted FROM THE CREATED ARCHIVE; the archive and its
   .sha256 are deleted if any check fails.

Regression evidence (try to falsify it):
- tests/test_holdout.py (4 tests), tests/test_flow.py::test_confirm_of_holdout_photo_is_saved_as_holdout
- deploy/tests/simulate-install.sh scenarios 8 (restart error) and 9 (restart "ok", old PID stays)
- deploy/tests/simulate-recovery.sh R1-R10; R2 is the negative control proving the DB inside the archive is what gets checked
- CI run 46455581383 on 196b49d: 124 passed, NEGATIVE_CONTROL=OK, installer 9/9, recovery 10/10
- reports/REVIEW_RESPONSE.md, section "Десятый цикл"

Original task:
Модернизировать действующий проект MAX FINANCE (Telegram-бот распознавания
рукописных финансовых отчётов шиномонтажа с записью в Google Таблицы): найти
проект, фотобазу и сервер; сделать полную резервную копию; реализовать
изолированный режим «MAX FINANCE TEST» в том же боте с полным ручным
редактированием, линией распознавания, словарём сотрудников и базой
подтверждённых примеров; провести тестирование, независимую проверку Superagent
и независимую приёмку ChatGPT, не внедряя изменения в PROD без явного
согласования владельца.

Where to look:
- Fixes: git diff cad6262..196b49d -- review/max-finance-test/staging
- Reports: review/max-finance-test/reports/ (REVIEW_RESPONSE.md, FINAL_STATUS.md,
  ci-run.txt, REQUIREMENTS_TRACEABILITY.md)
- Code: review/max-finance-test/staging/ (bot.py, maxfinance_test/*)
- Deploy: review/max-finance-test/staging/deploy/ (install-test-mode.sh,
  rollback-production.sh, backup-production.sh, tests/simulate-*.sh)

Actions:
- Check that each finding is fixed in the code itself, not only described in reports.
- If useful: cd review/max-finance-test/staging && python -m pip install -r requirements.txt && python -m pytest tests tests_baseline && sh deploy/tests/simulate-install.sh && sh deploy/tests/simulate-recovery.sh
- Post exactly one comment on PR #38:
  gh pr comment 38 --repo naspirator/max-superagent-lab --body "..."
- Verdict format: first line VERDICT: APPROVE | REVISE | BLOCKED, then only new
  BLOCKER/MAJOR findings with file and line. Do not publish review and do not
  change the PR.
```

## Обновление после одиннадцатого цикла (30.11.2026, 20:05 MSK)

- Superagent-ревью получено: цикл 11 — **REVISE** (`VERDICT: REVISE` в PR #38).
- Все четыре замечания исправлены: `037aadf` (код, тесты, симуляторы).
- Ветка: `review/max-finance-test-20261127`, HEAD `037aadf`. Всё после него —
  только отчёты и README (docs).
- CI: run 46467126813 — success, 126 passed, `NEGATIVE_CONTROL=OK`,
  установщик 13/13, восстановление 14/14 (`reports/ci-run.txt`).

### Что нужно для повторной проверки

Новый Issue от `naspirator` (человек): https://github.com/naspirator/max-superagent-lab/issues/new

**Заголовок:**

```text
MAX Review: PR #38 @037aadf134c
```

**Текст:**

```text
@max535max You are MAX Reviewer, an independent reviewer. Do not modify files, push, approve or merge.
Review pull request #38 at commit 037aadf134cc2235f43ef3333f681554b5e94cf6 (last commit with code or tests; everything after it is reports and README only - verify with: git log --name-only 037aadf..origin/review/max-finance-test-20261127) in naspirator/max-superagent-lab against main.

Previous verdict (cycle 11) was REVISE with 1 BLOCKER and 3 MAJOR. They were fixed in 037aadf. Check exactly these four, and try to break the new logic:

1. BLOCKER deploy/rollback-production.sh - stopping the service now requires a
   successful sv status (exit 0 or 1) whose output starts with "down:". Empty
   output, connection errors and fail:/timeout: mean "not confirmed": no file is
   touched, sv up is called back and the script exits 4. RESTORE_DB=1 without
   finance.db in the archive is rejected (exit 3) before sv down and before any
   code replacement.
2. MAJOR deploy/install-test-mode.sh - the initial service state is read before
   the snapshot and before any file swap: run:, exit 0 and a parsed PID0 are
   required, otherwise exit 2 with no changes. The state is re-checked against
   PID0 right before sv restart. The installer also requires
   $SOURCE/manifest.json and imports the holdout registry after restart and
   before INSTALLED; an empty registry or a failed import rolls the code back.
3. MAJOR holdout leak - import_holdout demotes already saved examples of the
   same SHA-256 from train to holdout (audit demoted=N); initialize() raises
   IsolationError when schema_version>=2 and the holdout table is missing: data
   loss, not a v1 migration, the table is not recreated and schema_migrated is
   not written.
4. MAJOR deploy/backup-production.sh - DONE is set only before BACKUP_OK; any
   other exit (including set -e) deletes the final archive and its .sha256; the
   verify directory creation is checked with fail 3, so an unverified copy does
   not stay on disk.

Regression evidence (try to falsify it):
- tests/test_holdout.py (6 tests), including
  test_late_holdout_import_demotes_saved_train_example and
  test_lost_holdout_table_in_schema_2_is_damage_not_migration
- deploy/tests/simulate-install.sh scenarios 2, 3, 11, 12, 13 (13 scenarios total)
- deploy/tests/simulate-recovery.sh R11-R14 (14 scenarios total); R13 proves the
  missing DB is detected before sv down
- CI run 46467126813 on 037aadf: 126 passed, NEGATIVE_CONTROL=OK, installer
  13/13, recovery 14/14
- reports/REVIEW_RESPONSE.md, section "Цикл 11"

Original task:
Модернизировать действующий проект MAX FINANCE (Telegram-бот распознавания
рукописных финансовых отчётов шиномонтажа с записью в Google Таблицы): найти
проект, фотобазу и сервер; сделать полную резервную копию; реализовать
изолированный режим «MAX FINANCE TEST» в том же боте с полным ручным
редактированием, линией распознавания, словарём сотрудников и базой
подтверждённых примеров; провести тестирование, независимую проверку Superagent
и независимую приёмку ChatGPT, не внедряя изменения в PROD без явного
согласования владельца.

Where to look:
- Fixes: git diff b5f9533..037aadf -- review/max-finance-test/staging
- Reports: review/max-finance-test/reports/ (REVIEW_RESPONSE.md, FINAL_STATUS.md,
  ci-run.txt, REQUIREMENTS_TRACEABILITY.md)
- Code: review/max-finance-test/staging/ (bot.py, maxfinance_test/*)
- Deploy: review/max-finance-test/staging/deploy/ (install-test-mode.sh,
  rollback-production.sh, backup-production.sh, tests/simulate-*.sh)

Actions:
- Check that each finding is fixed in the code itself, not only described in reports.
- If useful: cd review/max-finance-test/staging && python -m pip install -r requirements.txt && python -m pytest tests tests_baseline && sh deploy/tests/simulate-install.sh && sh deploy/tests/simulate-recovery.sh
- Post exactly one comment on PR #38:
  gh pr comment 38 --repo naspirator/max-superagent-lab --body "..."
- Verdict format: first line VERDICT: APPROVE | REVISE | BLOCKED, then only new
  BLOCKER/MAJOR findings with file and line. Do not publish review and do not
  change the PR.
```


## Обновление после двенадцатого цикла (30.11.2026, 22:05 MSK)

- Superagent-ревью получено: цикл 12 — **REVISE** (`VERDICT: REVISE` в PR #38,
  три MAJOR). Предыдущий BLOCKER отката и замечание о непроверенной копии
  закрыты.
- Все три замечания исправлены: `fbba635` (код, тесты, симуляторы).
- Ветка: `review/max-finance-test-20261127`, HEAD `fbba635`. Всё после него —
  только отчёты.
- CI: run 46489417724 — success, 128 passed, `NEGATIVE_CONTROL=OK`,
  установщик 16/16, восстановление 14/14.

### Что нужно для повторной проверки

Новый Issue от `naspirator` (человек): https://github.com/naspirator/max-superagent-lab/issues/new

**Заголовок:**

```text
MAX Review: PR #38 @fbba635b284
```

**Текст:**

```text
@max535max You are MAX Reviewer, an independent reviewer. Do not modify files, push, approve or merge.
Review pull request #38 at commit fbba635b28426737cd29dced80d541386b75e6be (last commit with code or tests; everything after it is reports only - verify with: git log --name-only fbba635..origin/review/max-finance-test-20261127) in naspirator/max-superagent-lab against main.

Previous verdict (cycle 12) was REVISE with 3 MAJOR. They were fixed in fbba635. Check exactly these three, and try to break the new logic:

1. MAJOR deploy/install-test-mode.sh + bot.py + maxfinance_test/integration.py -
   the holdout registry is imported and verified BEFORE sv restart, so the new
   bot cannot accept updates before the registry exists. The store root is
   resolved by maxfinance_test.integration.test_store_root after
   load_dotenv(project/.env) - the same function bot.py uses - so
   FINANCE_TEST_DIR from the bot's .env is honoured. Verification requires
   every holdout SHA-256 from the manifest to be present in the holdout table
   and absent from train; otherwise the code is rolled back.
2. MAJOR maxfinance_test/store.py - record_confirmed checks the registry and
   inserts the example in one BEGIN IMMEDIATE transaction; import_holdout also
   uses an explicit BEGIN IMMEDIATE transaction with rollback. few_shot
   excludes registered holdout SHAs in the query itself
   (NOT IN (SELECT photo_sha FROM holdout)), so a train-labelled row cannot
   leak into the hint even if written by an older process.
3. MAJOR deploy/install-test-mode.sh - every sv status measurement now requires
   rc=0, output starting with "run:" and a valid pid; the first check after
   restart also requires pid != PID0, the second pid == PID1. The pre-restart
   check compares run/rc/pid with PID0.

Regression evidence (try to falsify it):
- tests/test_holdout.py (8 tests), including
  test_confirmation_blocks_until_holdout_import_commits and
  test_few_shot_excludes_registered_holdout_even_with_train_label; both fail on
  store.py from fbba635^ (locally verified)
- deploy/tests/simulate-install.sh scenarios 1, 3, 7, 13, 14, 15, 16 (16 total);
  scenario 1 proves holdout_at_restart=yes, scenario 16 proves FINANCE_TEST_DIR
  from the bot's .env
- deploy/tests/simulate-recovery.sh (14 scenarios, unchanged)
- CI run 46489417724 on fbba635: 128 passed, NEGATIVE_CONTROL=OK, installer
  16/16, recovery 14/14
- reports/REVIEW_RESPONSE.md, section "Цикл 12"

Original task:
Модернизировать действующий проект MAX FINANCE (Telegram-бот распознавания
рукописных финансовых отчётов шиномонтажа с записью в Google Таблицы): найти
проект, фотобазу и сервер; сделать полную резервную копию; реализовать
изолированный режим «MAX FINANCE TEST» в том же боте с полным ручным
редактированием, линией распознавания, словарём сотрудников и базой
подтверждённых примеров; провести тестирование, независимую проверку Superagent
и независимую приёмку ChatGPT, не внедряя изменения в PROD без явного
согласования владельца.

Where to look:
- Fixes: git diff 9061f9e..fbba635 -- review/max-finance-test/staging
- Reports: review/max-finance-test/reports/ (REVIEW_RESPONSE.md, FINAL_STATUS.md,
  ci-run.txt, REQUIREMENTS_TRACEABILITY.md)
- Code: review/max-finance-test/staging/ (bot.py, maxfinance_test/*)
- Deploy: review/max-finance-test/staging/deploy/ (install-test-mode.sh,
  rollback-production.sh, backup-production.sh, tests/simulate-*.sh)

Actions:
- Check that each finding is fixed in the code itself, not only described in reports.
- If useful: cd review/max-finance-test/staging && python -m pip install -r requirements.txt && python -m pytest tests tests_baseline && sh deploy/tests/simulate-install.sh && sh deploy/tests/simulate-recovery.sh
- Post exactly one comment on PR #38:
  gh pr comment 38 --repo naspirator/max-superagent-lab --body "..."
- Verdict format: first line VERDICT: APPROVE | REVISE | BLOCKED, then only new
  BLOCKER/MAJOR findings with file and line. Do not publish review and do not
  change the PR.
```

## Обновление после тринадцатого цикла (30.11.2026, 22:45 MSK)

- Superagent-ревью получено: цикл 13 — **REVISE** (`VERDICT: REVISE` в PR #38,
  один MAJOR: автозапуск runit в окне между заменой файлов и импортом
  реестра). Остальные замечания закрыты.
- MAJOR исправлен: `0cf75c0` — подтверждённая остановка службы до замены
  файлов, запуск только после импорта реестра; новые сценарии 17-19
  установщика.
- Ветка: `review/max-finance-test-20261127`, HEAD `0cf75c0`. Всё после него —
  только отчёты.
- CI: run 46496077604 — success, 128 passed, `NEGATIVE_CONTROL=OK`,
  установщик 19/19, восстановление 14/14.

### Что нужно для повторной проверки

Новый Issue от `naspirator` (человек): https://github.com/naspirator/max-superagent-lab/issues/new

**Заголовок:**

```text
MAX Review: PR #38 @0cf75c06801
```

**Текст:**

```text
@max535max You are MAX Reviewer, an independent reviewer. Do not modify files, push, approve or merge.
Review pull request #38 at commit 0cf75c06801806c7c8c66e1236150643394f448d (last commit with code or tests; everything after it is reports only - verify with: git log --name-only 0cf75c0..origin/review/max-finance-test-20261127) in naspirator/max-superagent-lab against main.

Previous verdict (cycle 13) was REVISE with 1 MAJOR. It was fixed in 0cf75c0. Check exactly this finding, and try to break the new logic:

1. MAJOR deploy/install-test-mode.sh - the service is stopped (sv down) and the
   stop is verified by state (output starts with "down:", rc=1) BEFORE any file
   is replaced, so runit cannot auto-start the new code in the window between
   the swap and the holdout import. After the registry import the installer
   re-checks that the service is still stopped, then runs sv up only when the
   registry covers every manifest SHA-256. A stray start is stopped and rolls
   back; a failed/ unconfirmed stop aborts with rc=2 and does not touch files.
   The rollback brings the restored code up via sv up and sv restart.

Regression evidence (try to falsify it):
- deploy/tests/simulate-install.sh scenario 17 - runit emulator starts the
  service as soon as the new bot.py appears without the holdout registry, if the
  service was not stopped; the import is artificially slowed (HOLDOUT_SLEEP_MS)
  to keep the window wide. On installer fbba635 the scenario fails with
  auto_start_before_registry=yes; on 0cf75c0 it passes with down_bot=old and
  holdout_at_start=yes
- scenario 18 - sv down returns an error: rc=2, no files changed, no start
- scenario 19 - sv down returns 0 but the service keeps running: rc=2, no files
  changed
- deploy/tests/simulate-recovery.sh (14 scenarios, unchanged)
- CI run 46496077604 on 0cf75c0: 128 passed, NEGATIVE_CONTROL=OK, installer 19/19,
  recovery 14/14
- reports/REVIEW_RESPONSE.md, section "Цикл 13"

Original task:
Модернизировать действующий проект MAX FINANCE (Telegram-бот распознавания
рукописных финансовых отчётов шиномонтажа с записью в Google Таблицы): найти
проект, фотобазу и сервер; сделать полную резервную копию; реализовать
изолированный режим «MAX FINANCE TEST» в том же боте с полным ручным
редактированием, линией распознавания, словарём сотрудников и базой
подтверждённых примеров; провести тестирование, независимую проверку Superagent
и независимую приёмку ChatGPT, не внедряя изменения в PROD без явного
согласования владельца.

Where to look:
- Fixes: git diff fbba635..0cf75c0 -- review/max-finance-test/staging
- Reports: review/max-finance-test/reports/ (REVIEW_RESPONSE.md, FINAL_STATUS.md,
  ci-run.txt, REQUIREMENTS_TRACEABILITY.md)
- Code: review/max-finance-test/staging/ (bot.py, maxfinance_test/*)
- Deploy: review/max-finance-test/staging/deploy/ (install-test-mode.sh,
  rollback-production.sh, backup-production.sh, tests/simulate-*.sh)

Actions:
- Check that the finding is fixed in the code itself, not only described in reports.
- If useful: cd review/max-finance-test/staging && python -m pip install -r requirements.txt && python -m pytest tests tests_baseline && sh deploy/tests/simulate-install.sh && sh deploy/tests/simulate-recovery.sh
- Post exactly one comment on PR #38:
  gh pr comment 38 --repo naspirator/max-superagent-lab --body "..."
- Verdict format: first line VERDICT: APPROVE | REVISE | BLOCKED, then only new
  BLOCKER/MAJOR findings with file and line. Do not publish review and do not
  change the PR.
```

## Обновление после четырнадцатого цикла (30.11.2026, 23:55 MSK)

- Superagent-ревью получено: цикл 14 — **REVISE** (`VERDICT: REVISE` в PR #38,
  два MAJOR: остановка принималась только при rc=1, хотя runit может вернуть
  rc=0 при `down:`; повторная проверка после импорта не была fail-closed).
- Исправлено в `9344a91`: единый предикат подтверждённой остановки `down:`
  на обоих этапах; при неподтверждённой остановке файлы не откатываются
  (rc=5); добавлены сценарии 20–24 установщика.
- Ветка: `review/max-finance-test-20261127`, HEAD `9344a91`. Всё после него —
  отчёты и README.
- CI: run 46507952898 — success, 128 passed, `NEGATIVE_CONTROL=OK`,
  установщик 24/24, восстановление 14/14.

### Что нужно для повторной проверки

Новый Issue от `naspirator` (человек): https://github.com/naspirator/max-superagent-lab/issues/new

**Заголовок:**

```text
MAX Review: PR #38 @9344a91ffa5
```

**Текст:**

```text
@max535max You are MAX Reviewer, an independent reviewer. Do not modify files, push, approve or merge.
Review pull request #38 at commit 9344a91ffa511bad53bc61584024df5dfd060e3a (last commit with code or tests; everything after it is reports and the README - verify with: git log --name-only 9344a91..origin/review/max-finance-test-20261127) in naspirator/max-superagent-lab against main.

The latest verdict was REVISE with 2 MAJOR. They were fixed in 9344a91. Check exactly these findings, and try to break the new logic:

1. MAJOR deploy/install-test-mode.sh - the stop confirmation now uses one
   predicate: the state word from sv status must be down:. The exit code is not
   used for the verdict: runit may return rc=0 while successfully reading the
   down: state, and the installer accepts that. sv down with a non-zero exit code
   does not abort immediately; the state is checked in a 10x1s loop. A failed or
   unconfirmed stop aborts with rc=2 before any file is replaced.
2. MAJOR deploy/install-test-mode.sh - after the holdout import the same down:
   predicate is required. An empty sv status output, fail:/warning:/unable to and
   a stop that cannot be confirmed no longer pass the check. In those cases the
   installer tries to stop the service and confirm the state; if confirmed, it
   rolls the code back (rc=4); if not confirmed, it does NOT restore files over a
   possibly running service and aborts with rc=5, leaving the installed code in
   place (the holdout registry is already imported at that point).

Regression evidence (try to falsify it):
- scenario 20 - sv status returns rc=0 with down:; the install completes with
  INSTALLED, down_bot=old and holdout_at_start=yes
- scenario 21 - empty sv status output after the import is not accepted as a
  stop; the installer retries, confirms down:, rolls the code back (rc=4)
- scenario 22 - sv status fails after the import; the stop cannot be confirmed:
  rc=5, files are NOT restored, no INSTALLED
- scenario 23 - service is started by someone during the import and a repeated
  sv down does not work: rc=5, files are NOT restored, no INSTALLED
- scenario 24 - service is started during the import but the repeated sv down
  confirms down:: rollback (rc=4), bot.py is old again
- deploy/tests/simulate-recovery.sh (14 scenarios, unchanged)
- CI run 46507952898 on 9344a91: 128 passed, NEGATIVE_CONTROL=OK, installer
  24/24, recovery 14/14
- reports/REVIEW_RESPONSE.md, section "Цикл 14"

Original task:
Модернизировать действующий проект MAX FINANCE (Telegram-бот распознавания
рукописных финансовых отчётов шиномонтажа с записью в Google Таблицы): найти
проект, фотобазу и сервер; сделать полную резервную копию; реализовать
изолированный режим «MAX FINANCE TEST» в том же боте с полным ручным
редактированием, линией распознавания, словарём сотрудников и базой
подтверждённых примеров; провести тестирование, независимую проверку Superagent
и независимую приёмку ChatGPT, не внедряя изменения в PROD без явного
согласования владельца.

Where to look:
- Fixes: git diff 0cf75c0..9344a91 -- review/max-finance-test/staging
- Reports: review/max-finance-test/reports/ (REVIEW_RESPONSE.md, FINAL_STATUS.md,
  ci-run.txt, REQUIREMENTS_TRACEABILITY.md)
- Code: review/max-finance-test/staging/ (bot.py, maxfinance_test/*)
- Deploy: review/max-finance-test/staging/deploy/ (install-test-mode.sh,
  rollback-production.sh, backup-production.sh, tests/simulate-*.sh)

Actions:
- Check that the finding is fixed in the code itself, not only described in reports.
- If useful: cd review/max-finance-test/staging && python -m pip install -r requirements.txt && python -m pytest tests tests_baseline && sh deploy/tests/simulate-install.sh && sh deploy/tests/simulate-recovery.sh
- Post exactly one comment on PR #38:
  gh pr comment 38 --repo naspirator/max-superagent-lab --body "..."
- Verdict format: first line VERDICT: APPROVE | REVISE | BLOCKED, then only new
  BLOCKER/MAJOR findings with file and line. Do not publish review and do not
  change the PR.
```

### Ответ на возможные вопросы

- Почему rc не используется для остановки: runit может вернуть 0 при
  успешном чтении состояния `down:`; вердикт выносится по слову состояния,
  а `fail:`/`warning:`/`unable to` переводят состояние в error.
- Почему при неподтверждённой остановке нет отката: восстановление файлов
  поверх возможно работающей службы запрещено; реестр holdout к этому моменту
  уже импортирован, поэтому новый код не может принять данные без защиты.
- Все 24 сценария установщика и 14 сценариев восстановления проходят локально
  и в CI; сценарий 20 воспроизводит именно контрпример с rc=0.
