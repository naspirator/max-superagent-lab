"""Реестр отложенной выборки: фото holdout не становится обучающим примером."""
import hashlib
import sqlite3
from decimal import Decimal
from pathlib import Path

import pytest

from maxfinance_test.model import Item, Report
from maxfinance_test.store import SCHEMA_VERSION, IsolationError, ModeStore


def make_prod(path: Path) -> None:
    connection = sqlite3.connect(path)
    connection.executescript(
        "CREATE TABLE staff_v3(id INTEGER PRIMARY KEY,name TEXT,active INTEGER);"
        "CREATE TABLE staff_alias_v3(alias TEXT PRIMARY KEY,staff_id INTEGER);"
    )
    staff = [(1, "ПЕТ", 1), (2, "РОС", 1)]
    connection.executemany("INSERT INTO staff_v3 VALUES (?,?,?)", staff)
    connection.executemany(
        "INSERT INTO staff_alias_v3 VALUES (?,?)", [(n, i) for i, n, _ in staff]
    )
    connection.commit()
    connection.close()


@pytest.fixture
def store(tmp_path):
    prod = tmp_path / "prod" / "finance.db"
    prod.parent.mkdir()
    make_prod(prod)
    result = ModeStore(tmp_path / "test", prod_db=prod)
    result.initialize()
    return result


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def holdout_record(name: str, data: bytes) -> dict:
    return {"image": name, "sha256": sha(data), "split": "holdout"}


def report_with_photo(path: Path) -> Report:
    return Report(
        report_date="2026-11-27",
        photo_path=str(path),
        photo_reviewed=True,
        items=[Item([Decimal("1000")], category="nal")],
        version=1,
    )


def test_holdout_photo_never_becomes_training_example(store, tmp_path):
    photo = b"holdout-photo"
    store.import_holdout([holdout_record("20261126_210217.jpg", photo)])
    path = store.input_dir / "photo.jpg"
    path.write_bytes(photo)
    example_id = store.record_confirmed(report_with_photo(path), None, photo, 1, "train")
    assert example_id == 1
    assert store.examples("train") == []
    assert store.few_shot() == []
    examples = store.examples("holdout")
    assert len(examples) == 1
    assert examples[0]["photo_sha"] == sha(photo)
    assert store.stats()["train"] == 0
    assert store.stats()["holdout"] == 1


def test_holdout_import_is_idempotent_and_skips_train(store):
    records = [
        {"image": "a.jpg", "sha256": sha(b"a"), "split": "train"},
        holdout_record("b.jpg", b"b"),
    ]
    assert store.import_holdout(records, source="manifest.json") == 1
    assert store.import_holdout(records) == 0
    assert [item["image"] for item in store.holdout_photos()] == ["b.jpg"]
    assert store.is_holdout(sha(b"b"))
    assert not store.is_holdout(sha(b"a"))
    assert not store.is_holdout("")


def test_holdout_import_rejects_broken_sha(store):
    with pytest.raises(ValueError):
        store.import_holdout([{"image": "c.jpg", "sha256": "not-a-hash", "split": "holdout"}])
    assert store.holdout_photos() == []


def test_holdout_table_is_added_to_existing_database(tmp_path):
    prod = tmp_path / "prod" / "finance.db"
    prod.parent.mkdir()
    make_prod(prod)
    root = tmp_path / "test"
    first = ModeStore(root, prod_db=prod)
    first.initialize()
    with first.connect() as db, db:
        db.execute("DROP TABLE holdout")
        db.execute("UPDATE meta SET value='1' WHERE key='schema_version'")
    again = ModeStore(root, prod_db=prod)
    again.initialize()
    assert again.recovered is False
    with again.connect() as db:
        row = db.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='holdout'"
        ).fetchone()
        assert row is not None
        assert db.execute(
            "SELECT value FROM meta WHERE key='schema_version'"
        ).fetchone()[0] == str(SCHEMA_VERSION)
        assert db.execute(
            "SELECT COUNT(*) FROM audit WHERE action='schema_migrated'"
        ).fetchone()[0] == 1
    # Старая схема: реестр создан, остальные данные на месте.
    assert again.staff()
    assert again.import_holdout([holdout_record("d.jpg", b"d")]) == 1
    assert again.is_holdout(sha(b"d"))

def test_late_holdout_import_demotes_saved_train_example(store):
    """Поздний импорт реестра переводит уже сохранённый train-пример в holdout."""
    photo = b"late-holdout-photo"
    path = store.input_dir / "late.jpg"
    path.write_bytes(photo)
    example_id = store.record_confirmed(report_with_photo(path), None, photo, 1, "train")
    assert [item["split"] for item in store.examples()] == ["train"]

    assert store.import_holdout([holdout_record("late.jpg", photo)], source="late") == 1

    assert store.stats()["train"] == 0
    assert store.stats()["holdout"] == 1
    assert [item["id"] for item in store.examples("holdout")] == [example_id]
    assert store.few_shot() == []
    with store.connect() as db:
        detail = db.execute(
            "SELECT detail FROM audit WHERE action='holdout_imported'"
        ).fetchone()[0]
    assert "demoted=1" in detail


def test_lost_holdout_table_in_schema_2_is_damage_not_migration(tmp_path):
    """Пропажа holdout в схеме 2 — потеря данных, а не миграция v1 -> v2."""
    prod = tmp_path / "prod" / "finance.db"
    prod.parent.mkdir()
    make_prod(prod)
    root = tmp_path / "test"
    first = ModeStore(root, prod_db=prod)
    first.initialize()
    with first.connect() as db, db:
        db.execute("DROP TABLE holdout")

    damaged = ModeStore(root, prod_db=prod)
    with pytest.raises(IsolationError):
        damaged.initialize()

    # Fail closed без побочных эффектов: таблица не создана заново, версия и
    # журнал миграции не переписаны.
    with sqlite3.connect(root / "test_finance.db") as db:
        assert db.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='holdout'"
        ).fetchone() is None
        assert db.execute(
            "SELECT value FROM meta WHERE key='schema_version'"
        ).fetchone()[0] == str(SCHEMA_VERSION)
        assert db.execute(
            "SELECT COUNT(*) FROM audit WHERE action='schema_migrated'"
        ).fetchone()[0] == 0


def test_few_shot_excludes_registered_holdout_even_with_train_label(store):
    """Пример с меткой train, чей SHA есть в реестре, не попадает в подсказку."""
    photo = b"legacy-train-photo"
    store.import_holdout([holdout_record("legacy.jpg", photo)])
    with store.connect() as db, db:
        db.execute(
            "INSERT INTO examples(photo_sha,photo_path,source_file,report_date,original_json,"
            "confirmed_json,error_types,engine_version,split,confirmed_at) "
            "VALUES (?,?,?,?,?,?,?,?,?,'2026-11-27T10:00:00+03:00')",
            (sha(photo), "legacy.jpg", "", "2026-11-27", "{}", "{}", "[]", "test-ocr-1.0", "train"),
        )
    assert len(store.examples("train")) == 1
    assert store.few_shot() == []


def test_confirmation_blocks_until_holdout_import_commits(store):
    """Подтверждение и импорт сериализуются: фото не уходит в train."""
    import threading

    photo = b"race-photo"
    path = store.input_dir / "race.jpg"
    path.write_bytes(photo)
    started = threading.Event()
    release = threading.Event()
    errors = []

    def importer():
        try:
            with store.connect() as db:
                db.isolation_level = None
                db.execute("BEGIN IMMEDIATE")
                db.execute(
                    "INSERT INTO holdout(photo_sha,image,note,imported_at) VALUES (?,?,?,?)",
                    (sha(photo), "race.jpg", "", "2026-11-27T10:00:00+03:00"),
                )
                started.set()
                release.wait(10)
                db.commit()
        except Exception as exc:  # pragma: no cover - диагностика
            errors.append(exc)

    thread = threading.Thread(target=importer)
    thread.start()
    assert started.wait(10)
    timer = threading.Timer(0.3, release.set)
    timer.start()
    try:
        store.record_confirmed(report_with_photo(path), None, photo, 1, "train")
    finally:
        release.set()
        timer.cancel()
        thread.join(10)
    assert not errors
    assert not [item for item in store.examples() if item["split"] == "train"]
    assert [item["split"] for item in store.examples()] == ["holdout"]
    assert store.few_shot() == []
