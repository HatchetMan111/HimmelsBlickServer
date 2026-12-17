import asyncio
import time

from app import storage, worker as worker_mod
from app.config import AppConfig
from tests.conftest import make_image_file


def _setup(data_dir, monkeypatch, tmp_path, **sched):
    snap = make_image_file(tmp_path / "snap.jpg", size=(40, 30), color=(15, 20, 30))
    cfg = AppConfig()
    cfg.camera.source = "snapshot"
    cfg.camera.snapshot_url = snap.as_uri()
    cfg.schedule.only_night = True
    cfg.schedule.interval_seconds = 5
    for k, v in sched.items():
        setattr(cfg.schedule, k, v)
    storage.save_config(cfg)
    return cfg


def test_tick_captures_only_in_interval_and_at_night(data_dir, monkeypatch, tmp_path):
    cfg = _setup(data_dir, monkeypatch, tmp_path)
    w = worker_mod.Worker()
    night = {"elev": -20.0}
    monkeypatch.setattr(worker_mod.sun, "solar_elevation", lambda *a, **k: night["elev"])

    async def scenario():
        await w._tick()
        await asyncio.sleep(0.05)
        n1 = len(storage.list_frames(storage.night_key(__import__("datetime").datetime.now().astimezone())))
        assert n1 == 1
        # sofortiger zweiter Tick: Intervall noch nicht um
        await w._tick()
        await asyncio.sleep(0.05)
        assert len(storage.list_frames(storage.night_key(__import__("datetime").datetime.now().astimezone()))) == 1
        # Intervall abgelaufen → neues Bild
        w._last_attempt = time.time() - cfg.schedule.interval_seconds - 1
        await w._tick()
        await asyncio.sleep(0.05)
        assert len(storage.list_frames(storage.night_key(__import__("datetime").datetime.now().astimezone()))) == 2
        # Tag: keine Aufnahme
        night["elev"] = 20.0
        w._last_attempt = time.time() - 100
        await w._tick()
        await asyncio.sleep(0.05)
        assert len(storage.list_frames(storage.night_key(__import__("datetime").datetime.now().astimezone()))) == 2

    asyncio.run(scenario())


def test_tick_auto_generates_on_night_to_day(data_dir, monkeypatch, tmp_path):
    _setup(data_dir, monkeypatch, tmp_path)
    w = worker_mod.Worker()
    night = {"elev": -20.0}
    monkeypatch.setattr(worker_mod.sun, "solar_elevation", lambda *a, **k: night["elev"])

    async def scenario():
        await w._tick()
        await asyncio.sleep(0.05)
        # Nacht → Tag: automatische Auswertung wird gestartet
        night["elev"] = 20.0
        await w._tick()
        for _ in range(200):
            jobs = [j for j in w.generating.values() if j.get("state") == "done"]
            if jobs:
                break
            await asyncio.sleep(0.05)
        assert any(j["state"] == "done" for j in w.generating.values()), w.generating
        night_key = list(w.generating.keys())[0]
        info = storage.night_info(night_key)
        assert info["keogram"] and info["startrails"] and info["timelapse"]

    asyncio.run(scenario())


def test_status_reports_night_and_next_capture(data_dir, monkeypatch, tmp_path):
    _setup(data_dir, monkeypatch, tmp_path)
    w = worker_mod.Worker()
    monkeypatch.setattr(worker_mod.sun, "solar_elevation", lambda *a, **k: -15.0)
    st = w.status()
    assert st["is_night"] is True
    assert st["capture_allowed"] is True
    assert st["camera_configured"] is True
    assert st["next_capture_at"] is not None

    monkeypatch.setattr(worker_mod.sun, "solar_elevation", lambda *a, **k: 25.0)
    monkeypatch.setattr(worker_mod.sun, "next_below_threshold", lambda *a, **k: None)
    st = w.status()
    assert st["is_night"] is False
    assert st["capture_allowed"] is False
    assert st["next_capture_at"] is None


def test_auto_generate_pending_on_morning_restart(data_dir, monkeypatch, tmp_path):
    _setup(data_dir, monkeypatch, tmp_path)
    from datetime import datetime, timedelta

    now = datetime.now().astimezone()
    night = storage.night_key(now)
    fdir = storage.frames_dir(night)
    old = (now - timedelta(hours=2)).strftime("%Y%m%d-%H%M%S")
    make_image_file(fdir / f"{old}.jpg")

    w = worker_mod.Worker()

    async def scenario():
        # Sonne auf, Vormittag (hour < 12 im Test nur gegeben, wenn Test vormittags läuft)
        # → wir rufen die Bedingung direkt über _needs_generation/start_generation ab.
        assert w._needs_generation(night) is True
        job = w.start_generation(night)
        assert job["state"] == "running"
        for _ in range(200):
            if w.generating[night]["state"] in ("done", "error"):
                break
            await asyncio.sleep(0.05)
        assert w.generating[night]["state"] == "done"

    asyncio.run(scenario())
