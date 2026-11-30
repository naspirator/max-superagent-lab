"""Занести отложенную выборку (holdout) из манифеста фотобазы в тестовый режим.

Манифест строит tools/make_manifest.py: у каждой фотографии есть sha256 и split.
Подтверждение примера сверяется с этим реестром, поэтому фото из holdout не
становится обучающим примером и не попадает в few-shot.

Пример запуска из папки staging:
    python tools/import_holdout.py --manifest ../testdata/manifest.json --root data
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from maxfinance_test.store import ModeStore  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description="Импорт holdout-реестра из манифеста фотобазы")
    parser.add_argument("--manifest", required=True, help="путь к manifest.json")
    parser.add_argument("--root", required=True, help="папка тестового хранилища")
    parser.add_argument("--dry-run", action="store_true", help="только показать, что будет импортировано")
    args = parser.parse_args()

    manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
    records = manifest.get("records", [])
    planned = [
        record
        for record in records
        if str(record.get("split") or "").strip().lower() == "holdout"
    ]
    print("HOLDOUT_PLANNED", len(planned))
    if args.dry_run:
        for record in planned:
            print(" ", record.get("sha256"), record.get("image"))
        return 0

    store = ModeStore(args.root)
    store.initialize()
    added = store.import_holdout(records, source=Path(args.manifest).name)
    registered = store.holdout_photos()
    print("HOLDOUT_IMPORT added", added, "registry", len(registered))
    for item in registered:
        print(" ", item["photo_sha"], item["image"])
    if not registered:
        print("ОШИБКА: в манифесте нет записей со split=holdout")
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
