import json
from datetime import datetime, timedelta
from pathlib import Path

import pytest

from app import storage
from app.config import AppConfig, CropConfig, TransformConfig
from tests.conftest import make_image_file


def test_defaults_valid():
    cfg = AppConfig()
    assert cfg.camera.source == "rtsp"
    assert cfg.schedule.only_night is True
    assert cfg.transform.crop.w == 1.0
    assert cfg.processing.timelapse_fps == 15


def test_crop_outside_rejected():
    with pytest.raises(ValueError):
        CropConfig(x=0.9, w=0.2)
    with pytest.raises(ValueError):
        CropConfig(y=0.8, h=0.3)
    CropConfig(x=0.5, y=0.5, w=0.5, h=0.5)  # Grenzfall genau 1.0 ist erlaubt


def test_invalid_values_rejected():
    with pytest.raises(ValueError):
        TransformConfig(rotate=45)
    with pytest.raises(ValueError):
        AppConfig.model_validate({"schedule": {"interval_seconds": 1}})
    with pytest.raises(ValueError):
        AppConfig.model_validate({"processing": {"keogram_x": 101}})
    with pytest.raises(ValueError):
        AppConfig.model_validate({"unbekannt": 1})


def test_config_roundtrip(data_dir):
    cfg = storage.load_config()
    cfg.site_name = "Hof"
    cfg.camera.snapshot_url = "http://192.168.178.34/image.jpg"
    cfg.transform.crop = CropConfig(x=0.1, y=0.2, w=0.6, h=0.5)
    storage.save_config(cfg)

    loaded = storage.load_config()
    assert loaded.site_name == "Hof"
    assert loaded.camera.snapshot_url == "http://192.168.178.34/image.jpg"
    assert loaded.transform.crop.x == 0.1
    assert loaded.transform.crop.h == 0.5
    raw = json.loads((data_dir / "config.json").read_text())
    assert raw["transform"]["crop"]["w"] == 0.6


def test_corrupt_config_is_backed_up(data_dir):
    (data_dir / "config.json").write_text("{ kaputt")
    cfg = storage.load_config()
    assert cfg.site_name == "HimmelsBlick"
    assert (data_dir / "config.json.kaputt").is_file()


def test_night_key_before_and_after_noon():
    morning = datetime(2026, 12, 17, 3, 30).astimezone()
    noon = datetime(2026, 12, 17, 13, 0).astimezone()
    evening = datetime(2026, 12, 17, 23, 59).astimezone()
    assert storage.night_key(morning) == "2026-12-16"
    assert storage.night_key(noon) == "2026-12-17"
    assert storage.night_key(evening) == "2026-12-17"


def test_valid_night():
    assert storage.valid_night("2026-12-17")
    assert not storage.valid_night("2026-13-40")
    assert not storage.valid_night("../etc")
    assert not storage.valid_night("20261217")


def test_night_info_and_frames(data_dir):
    night = "2026-12-16"
    fdir = storage.frames_dir(night)
    make_image_file(fdir / "20261216-230000.jpg", pixels={})
    make_image_file(fdir / "20261217-010000.jpg", pixels={})

    info = storage.night_info(night)
    assert info["night"] == night
    assert info["frames"] == 2
    assert info["first"].startswith("2026-12-16T23:00:00")
    assert info["last"].startswith("2026-12-17T01:00:00")
    assert info["keogram"] is False and info["startrails"] is False and info["timelapse"] is False

    (storage.nights_dir(night)).mkdir(parents=True, exist_ok=True)
    make_image_file(storage.nights_dir(night) / "keogram.jpg")
    make_image_file(storage.nights_dir(night) / "startrails.jpg")
    (storage.nights_dir(night) / "timelapse.mp4").write_bytes(b"0123456789")
    info = storage.night_info(night)
    assert info["keogram"] and info["startrails"] and info["timelapse"]


def test_next_frame_path_unique(data_dir):
    night = "2026-12-16"
    when = datetime(2026, 12, 16, 23, 0, 0).astimezone()
    p1 = storage.next_frame_path(night, when)
    p1.write_bytes(b"x")
    p2 = storage.next_frame_path(night, when)
    assert p1 != p2
    assert p2.name.endswith("-2.jpg")


def test_cleanup_old_nights(data_dir):
    for night in ("2026-12-01", "2026-12-10", "2026-12-17"):
        make_image_file(storage.frames_dir(night) / f"{night.replace('-', '')}-230000.jpg")
        (storage.nights_dir(night)).mkdir(parents=True, exist_ok=True)
        (storage.nights_dir(night) / "keogram.jpg").write_bytes(b"x")

    now = datetime(2026, 12, 17, 13, 0).astimezone()
    removed = storage.cleanup_old_nights(7, now)
    assert removed == ["2026-12-01"]
    assert not storage.frames_dir("2026-12-01").exists()
    assert storage.frames_dir("2026-12-10").exists()
    assert storage.cleanup_old_nights(0, now) == []
