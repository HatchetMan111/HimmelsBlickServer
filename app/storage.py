"""Dateispeicher unter ``HIMMELSBLICK_DATA`` (Default /var/lib/himmelsblick).

Layout::

    config.json
    latest.jpg
    frames/<YYYY-MM-DD>/<YYYYMMDD-HHMMSS>.jpg      aufbereitete Einzelbilder
    nights/<YYYY-MM-DD>/keogram.jpg                Auswertung je Nacht
    nights/<YYYY-MM-DD>/startrails.jpg
    nights/<YYYY-MM-DD>/timelapse.mp4
    nights/<YYYY-MM-DD>/meta.json

Der Nacht-Schlüssel ist das lokale Datum des Abends: Aufnahmen vor 12 Uhr
gehören zur Nacht des Vortags (eine Nachtschicht läuft über Mitternacht).
"""

from __future__ import annotations

import json
import logging
import os
import re
import shutil
from datetime import date, datetime, timedelta
from pathlib import Path

from .config import AppConfig

log = logging.getLogger("himmelsblick.storage")

DATA_ENV = "HIMMELSBLICK_DATA"
DEFAULT_DATA_DIR = "/var/lib/himmelsblick"
NIGHT_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
FRAME_TIME_RE = re.compile(r"(\d{8})-(\d{6})")


def data_dir() -> Path:
    return Path(os.environ.get(DATA_ENV, DEFAULT_DATA_DIR))


def ensure_dirs() -> None:
    root = data_dir()
    (root / "frames").mkdir(parents=True, exist_ok=True)
    (root / "nights").mkdir(parents=True, exist_ok=True)


def config_path() -> Path:
    return data_dir() / "config.json"


def latest_path() -> Path:
    return data_dir() / "latest.jpg"


def load_config() -> AppConfig:
    path = config_path()
    if not path.exists():
        cfg = AppConfig()
        save_config(cfg)
        return cfg
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
        return AppConfig.model_validate(raw)
    except Exception as exc:  # kaputte Datei: beiseitelegen und Defaults nutzen
        backup = path.with_name(path.name + ".kaputt")
        try:
            shutil.copy2(path, backup)
        except OSError:
            pass
        log.warning("config.json unlesbar (%s) – gesichert nach %s, nutze Defaults.", exc, backup)
        cfg = AppConfig()
        save_config(cfg)
        return cfg


def save_config(cfg: AppConfig) -> None:
    path = config_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(cfg.model_dump_json(indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def night_key(when: datetime) -> str:
    local = when.astimezone() if when.tzinfo else when
    d = local.date()
    if local.hour < 12:
        d -= timedelta(days=1)
    return d.isoformat()


def valid_night(night: str) -> bool:
    if not isinstance(night, str) or not NIGHT_RE.match(night):
        return False
    try:
        date.fromisoformat(night)
    except ValueError:
        return False
    return True


def frames_dir(night: str) -> Path:
    return data_dir() / "frames" / night


def nights_dir(night: str) -> Path:
    return data_dir() / "nights" / night


def list_frames(night: str) -> list[Path]:
    d = frames_dir(night)
    if not d.is_dir():
        return []
    return sorted(p for p in d.iterdir() if p.is_file() and p.suffix.lower() == ".jpg")


def parse_frame_time(path: Path) -> datetime | None:
    m = FRAME_TIME_RE.search(path.stem)
    if not m:
        return None
    try:
        naive = datetime.strptime(m.group(1) + m.group(2), "%Y%m%d%H%M%S")
    except ValueError:
        return None
    return naive.astimezone()


def next_frame_path(night: str, when: datetime) -> Path:
    d = frames_dir(night)
    d.mkdir(parents=True, exist_ok=True)
    base = when.strftime("%Y%m%d-%H%M%S")
    candidate = d / f"{base}.jpg"
    n = 2
    while candidate.exists():
        candidate = d / f"{base}-{n}.jpg"
        n += 1
    return candidate


def list_night_keys() -> list[str]:
    keys: set[str] = set()
    for sub in ("frames", "nights"):
        root = data_dir() / sub
        if not root.is_dir():
            continue
        for child in root.iterdir():
            if child.is_dir() and valid_night(child.name):
                keys.add(child.name)
    return sorted(keys)


def read_meta(night: str) -> dict:
    path = nights_dir(night) / "meta.json"
    if not path.is_file():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def write_meta(night: str, meta: dict) -> None:
    d = nights_dir(night)
    d.mkdir(parents=True, exist_ok=True)
    path = d / "meta.json"
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def night_info(night: str) -> dict:
    frames = list_frames(night)
    first = parse_frame_time(frames[0]) if frames else None
    last = parse_frame_time(frames[-1]) if frames else None
    ndir = nights_dir(night)
    if not first and frames:
        first = datetime.fromtimestamp(frames[0].stat().st_mtime).astimezone()
    if not last and frames:
        last = datetime.fromtimestamp(frames[-1].stat().st_mtime).astimezone()
    meta = read_meta(night)
    tl = ndir / "timelapse.mp4"
    return {
        "night": night,
        "frames": len(frames),
        "first": first.isoformat(timespec="seconds") if first else None,
        "last": last.isoformat(timespec="seconds") if last else None,
        "keogram": (ndir / "keogram.jpg").is_file(),
        "startrails": (ndir / "startrails.jpg").is_file(),
        "timelapse": tl.is_file() and tl.stat().st_size > 0,
        "generated_at": meta.get("generated_at"),
        "error": meta.get("error"),
    }


def delete_night(night: str) -> None:
    for d in (frames_dir(night), nights_dir(night)):
        if d.is_dir():
            shutil.rmtree(d)


def cleanup_old_nights(retention_days: int, now: datetime) -> list[str]:
    """Nächte löschen, die älter als ``retention_days`` sind (0 = nie löschen)."""
    if retention_days <= 0:
        return []
    local = now.astimezone() if now.tzinfo else now
    cutoff = (local.date() - timedelta(days=retention_days)).isoformat()
    removed: list[str] = []
    for night in list_night_keys():
        if night < cutoff:
            delete_night(night)
            removed.append(night)
    return removed


def disk_usage() -> dict:
    root = data_dir()
    root.mkdir(parents=True, exist_ok=True)
    usage = shutil.disk_usage(root)
    used_pct = round(usage.used / usage.total * 100.0, 1) if usage.total else 0.0
    return {
        "total_bytes": usage.total,
        "used_bytes": usage.used,
        "free_bytes": usage.free,
        "used_pct": used_pct,
    }


def storage_size_bytes() -> int:
    """Belegter Platz von frames/ + nights/ (für die Statusanzeige)."""
    total = 0
    for sub in ("frames", "nights"):
        root = data_dir() / sub
        if not root.is_dir():
            continue
        for p in root.rglob("*"):
            if p.is_file():
                try:
                    total += p.stat().st_size
                except OSError:
                    pass
    return total
