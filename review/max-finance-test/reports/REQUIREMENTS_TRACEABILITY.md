# Трассировка цели → артефакты → проверки

Код проверен на `9344a91` (`review/max-finance-test-20261127`, PR #38).
Прогоны 27.11.2026 выполнялись на `0fb30c2`; после циклов 10–14 код менялся
(`1650a71`, `196b49d` — исправления цикла 10 и шаг CI; `037aadf` — цикл 11;
`fbba635` — цикл 12; `0cf75c0` — цикл 13; `9344a91` — цикл 14), поэтому
счётчики ниже пересчитаны на `9344a91`.

## 1. Найти проект, фотобазу и сервер

| Артефакт | Где |
|---|---|
| Проект PROD | `/root/max-finance-stage` на телефоне (proot Ubuntu), служба `max-finance` |
| Фотобаза | `testdata/` (19 снимков + манифесты), рабочая папка фото на телефоне |
| Сервер | Samsung S20 FE, Termux + proot Ubuntu, `runsvdir` |

Проверено раундами 1–2; повторно 27.11.2026 23:01 MSK — служба `run: pid 20786`,
8,4 суток аптайма, `finance.db` 37 отчётов.

## 2. Полная резервная копия

| Код | Проверки |
|---|---|
| `deploy/backup-production.sh` (проект + `.env` + согласованный снимок `finance.db`, sha256, проверка базы ИЗ АРХИВА) | `tests/test_store.py` (17 passed): `test_backup_includes_input_photos`, `test_backup_restore_and_tamper_detection`, `test_backup_restore_keeps_mode_markers`, `test_restore_rewrites_photo_path_in_undo_history`, `test_verify_backup_requires_photo_from_database`; `deploy/tests/simulate-recovery.sh` R1–R2 (состав архива, отрицательный контроль базы из архива) |

Копия 32,6 МБ на телефоне и на Windows, SHA-256 и восстановление проверены:
`reports/backup-verification.json`.

## 3. Изолированный режим «MAX FINANCE TEST» в том же боте

| Код | Проверки |
|---|---|
| `bot.py:13` `import maxfinance_test`; `bot.py:232` перехват фото; `bot.py:598-604` подключение router или заглушки `UnavailableTestMode` | `tests/test_isolation.py` — 7 passed: `test_test_sheet_cannot_equal_prod_sheet`, `test_test_db_cannot_be_prod_db`, `test_test_package_has_no_google_or_prod_sync_calls` и др. |
| Отдельная SQLite и фото, fail-closed при потере/повреждении/неполной схеме | `tests/test_dispatch_isolation.py` — 4 passed (через диспетчер aiogram); `tests/test_cycle3_regressions.py` — 15 passed |

## 4. Полное ручное редактирование

| Код | Проверки |
|---|---|
| `maxfinance_test/model.py`, `maxfinance_test/ui.py` | `tests/test_model.py` — 30 passed: `test_every_item_is_editable_and_signs_change`, `test_split_and_merge`, `test_delete_add_move_undo`, `test_manual_category_total_does_not_change_employee_amounts`, `test_negative_single_amount_remains_negative_by_default`, `test_negative_term_with_plus_sign_is_preserved_as_minus` |
| Клавиатуры и тексты | `tests/test_ui.py` — 11 passed: `test_items_text_and_keyboard_cover_every_action`, `test_item_keyboard_exposes_every_edit`, `test_terms_and_signs_keyboard` |
| Сценарии подтверждения | `tests/test_flow.py` — 7 passed |

## 5. Линия распознавания

| Код | Проверки |
|---|---|
| `maxfinance_test/line.py`, `maxfinance_test/ocr.py` | `tests/test_ocr.py` — 13 passed: `test_minus_sign_is_applied`, `test_struck_line_is_kept_but_requires_confirmation`, `test_no_invented_itog`, `test_bbox_normalized_and_out_of_range_dropped` |
| Привязка линии к SHA-256 фото | `tests/test_flow.py`: `test_line_persists_for_same_photo`; инструмент `tools/check_line.py` |

## 6. Словарь сотрудников

| Код | Проверки |
|---|---|
| `maxfinance_test/aliases.py` | `tests/test_aliases.py` — 8 passed: `test_confirmed_dictionary`, `test_unknown_is_not_guessed`, `test_ambiguous_prefix_not_merged`, `test_add_employee_preserves_history`, `test_latin_homoglyph_is_normalized_not_merged` |
| Добавление/переименование/деактивация в базе | `tests/test_store.py`: `test_seed_preserves_all_staff_and_adds_missing`, `test_conflicting_alias_is_not_silently_merged`, `test_removed_alias_is_not_restored_on_restart`; `tests/test_cycle3_regressions.py`: `test_add_employee_after_deactivating_max_id` |

## 7. База подтверждённых примеров

| Код | Проверки |
|---|---|
| `maxfinance_test/store.py` (эталоны, holdout, ошибки) | `tests/test_store.py`: `test_confirmed_example_requires_valid_report`, `test_duplicate_confirmation_is_rejected`, `test_holdout_never_used_for_few_shot`, `test_error_types_recorded`, `test_export_examples` |
| Реестр holdout по SHA-256: `holdout(photo_sha,...)`, принудительный `split="holdout"` | `tests/test_holdout.py` (8 passed): `test_holdout_photo_never_becomes_training_example`, `test_holdout_import_is_idempotent_and_skips_train`, `test_holdout_import_rejects_broken_sha`, `test_holdout_table_is_added_to_existing_database`, `test_late_holdout_import_demotes_saved_train_example`, `test_lost_holdout_table_in_schema_2_is_damage_not_migration`, `test_few_shot_excludes_registered_holdout_even_with_train_label`, `test_confirmation_blocks_until_holdout_import_commits`; `tests/test_flow.py::test_confirm_of_holdout_photo_is_saved_as_holdout`; импорт — `tools/import_holdout.py` (на реальном манифесте: 5 записей) |

## 8. Тестирование

| Прогон | Результат |
|---|---|
| Полный набор в чистом клоне | 121 + 7 baseline (128), `exit=0` |
| По файлам (для матрицы) | model 30, ui 11, flow 8, ocr 13, aliases 8, store 17, holdout 8, isolation 7, dispatch 4, cycle3 15, baseline 7 — все exit=0 |
| Отрицательный контроль | `OLD_IMPLEMENTATION=FAIL`, `CURRENT_IMPLEMENTATION=PASS`, `NEGATIVE_CONTROL=OK` |
| Симуляторы развёртывания | установщик 24/24, восстановление 14/14 (`deploy/tests/`) |
| Независимый прогон в CI | run 46507952898 (head `9344a91`) — success: 128 passed, отрицательный контроль OK, установщик 24/24, восстановление 14/14 |

## 9. Независимая проверка Superagent — **REVISE, исправлено, нужен новый вердикт**

Цикл 10 (30.11.2026): `VERDICT: REVISE` в PR #38 — 1 BLOCKER (откат PROD под
работающим ботом) и 3 MAJOR (ложный `INSTALLED`, holdout в обучающих примерах,
проверка исходной базы вместо базы из архива). Исправления — `1650a71`,
шаг CI — `196b49d`.

Цикл 11 (30.11.2026): снова `VERDICT: REVISE` — 1 BLOCKER (ошибка `sv status`
считалась остановкой службы; отсутствие базы в архиве обнаруживалось после
замены кода) и 3 MAJOR (недостоверный исходный PID установщика, holdout всё
ещё мог попасть в обучение, непроверенная копия оставалась на диске).
Исправления — `037aadf`. Подробно: `reports/REVIEW_RESPONSE.md` (раздел
одиннадцатого цикла). Текст повторного запроса: `reports/SUPERAGENT_TRIGGER.md`.

Цикл 12 (30.11.2026): снова `VERDICT: REVISE` — 3 MAJOR (реестр holdout
импортировался после запуска polling и не учитывал `FINANCE_TEST_DIR` из
`.env`; гонка между подтверждением фото и импортом holdout; неполная проверка
`sv status` после перезапуска). Исправления — `fbba635`. Подробно:
`reports/REVIEW_RESPONSE.md` (раздел двенадцатого цикла).

Цикл 13 (30.11.2026): снова `VERDICT: REVISE` — 1 MAJOR (файлы заменялись при
работающей службе, поэтому автозапуск runit в окне между заменой и импортом
реестра поднимал новый код с пустым holdout). Исправление — `0cf75c0`:
подтверждённая остановка службы до замены, запуск только после импорта;
сценарии 17–19 установщика. Подробно: `reports/REVIEW_RESPONSE.md` (раздел
тринадцатого цикла).

Цикл 14 (30.11.2026): снова `VERDICT: REVISE` — 2 MAJOR (подтверждение
остановки принималось только при rc=1, хотя runit может вернуть rc=0 при
успешном чтении `down:`; повторная проверка после импорта не была
fail-closed — пустой ответ, `fail:` и ошибка связи проходили как
«остановлена», откат файлов начинался без подтверждённой остановки).
Исправление — `9344a91`: единый предикат `down:` на обоих этапах,
fail-closed rc=5 без отката файлов при неподтверждённой остановке;
сценарии 20–24 установщика. Подробно: `reports/REVIEW_RESPONSE.md` (раздел
четырнадцатого цикла).

## 10. Независимая приёмка ChatGPT

Восемь циклов выполнены (вердикты в `reports/chatgpt-review-cycle*.txt`).
Восьмой вернул технический BLOCKED (нет `aiogram` в среде проверки); снятие
подтверждено CI-прогоном и пакетом `review-package-14.tar.gz`. Девятый цикл —
**APPROVE** (`reports/chatgpt-review-cycle9-verdict.txt`). После циклов 10 и 11
новый вердикт ChatGPT не запрашивался — решение владельца.

## 11. PROD не внедрён без согласования

| Механизм | Где |
|---|---|
| Установщик по умолчанию только проверяет пакет | `deploy/install-test-mode.sh` (`OWNER_APPROVED`, 24 сценария симуляции PASS) |
| Откат к резервной копии | `deploy/rollback-production.sh` (DRY_RUN без `APPLY=1`; остановка подтверждается только `down:`; 14 сценариев симуляции PASS) |
| PROD не менялся | `bot.py` `48fbb5d6…`, `finance.db` `438ecc57…` — совпадают с копией; тестовых артефактов нет |

Итог: пункты 1–4, 6, 8, 11 закрыты доказательствами; 5 и 7 — покрыты тестами;
9 — вердикты REVISE циклов 10–14 получены и исправлены, ждёт повторной
проверки; 10 — APPROVE девятого цикла относится к коду `cad6262`; по коду
после циклов 10–14 новый вердикт ChatGPT не запрашивался (решение владельца).
