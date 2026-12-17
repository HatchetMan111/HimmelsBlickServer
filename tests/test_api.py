import io
import time

from PIL import Image

from app import storage
from app.config import AppConfig
from tests.conftest import make_image_file


def _write_config(client, snapshot_path, **overrides):
    from app.config import AppConfig

    cfg = AppConfig().model_dump()
    cfg["camera"].update(
        {
            "source": "snapshot",
            "snapshot_url": snapshot_path.as_uri(),
            "timeout_seconds": 5,
        }
    )
    for section, values in overrides.items():
        cfg[section].update(values)
    r = client.put("/api/config", json=cfg)
    assert r.status_code == 200, r.text
    return r.json()


def test_health_and_status(client):
    r = client.get("/health")
    assert r.status_code == 200
    assert r.json()["status"] == "ok"
    assert r.json()["app"] == "himmelsblick"

    s = client.get("/api/status")
    assert s.status_code == 200
    body = s.json()
    assert isinstance(body["is_night"], bool)
    assert -90 <= body["sun_elevation"] <= 90
    assert body["camera_configured"] is False
    assert body["latest_frame"] is False
    assert "disk" in body


def test_config_get_put_and_validation(client):
    cfg = client.get("/api/config").json()
    assert cfg["camera"]["source"] == "rtsp"

    cfg["site_name"] = "Testwiese"
    cfg["transform"]["crop"] = {"x": 0.1, "y": 0.1, "w": 0.5, "h": 0.5}
    cfg["transform"]["rotate"] = 90
    r = client.put("/api/config", json=cfg)
    assert r.status_code == 200
    assert client.get("/api/config").json()["site_name"] == "Testwiese"

    bad = dict(cfg)
    bad["transform"] = {"rotate": 0, "flip_h": False, "flip_v": False, "crop": {"x": 0.8, "y": 0, "w": 0.5, "h": 1}}
    r = client.put("/api/config", json=bad)
    assert r.status_code == 422


def test_camera_test_and_preview(client, tmp_path):
    snap = make_image_file(tmp_path / "snap.jpg", size=(80, 60), color=(30, 40, 50))
    _write_config(client, snap)

    r = client.post("/api/camera/test", json={})
    assert r.status_code == 200
    assert r.headers["content-type"] == "image/jpeg"
    with Image.open(io.BytesIO(r.content)) as im:
        assert im.size == (80, 60)

    cfg = client.get("/api/config").json()
    cfg["transform"]["crop"] = {"x": 0.0, "y": 0.0, "w": 0.5, "h": 0.5}
    r = client.post("/api/preview?stage=final", json={"config": cfg})
    assert r.status_code == 200
    with Image.open(io.BytesIO(r.content)) as im:
        assert im.size == (40, 30)

    r = client.post("/api/preview?stage=transform", json={"config": cfg})
    assert r.status_code == 200
    with Image.open(io.BytesIO(r.content)) as im:
        assert im.size == (80, 60)

    r = client.post("/api/preview?stage=quatsch", json={"config": cfg})
    assert r.status_code == 422


def test_camera_test_error(client, tmp_path):
    _write_config(client, tmp_path / "fehlt.jpg")
    r = client.post("/api/camera/test", json={})
    assert r.status_code == 502
    assert "Snapshot-URL" in r.json()["detail"]

    r = client.post("/api/capture")
    assert r.status_code == 502
    assert client.get("/api/status").json()["last_capture_ok"] is False


def test_capture_latest_and_status(client, tmp_path):
    snap = make_image_file(tmp_path / "snap.jpg", size=(80, 60), color=(10, 20, 30))
    _write_config(client, snap, transform={"rotate": 0, "flip_h": False, "flip_v": False, "crop": {"x": 0, "y": 0, "w": 1, "h": 1}})

    r = client.post("/api/capture")
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["ok"] is True
    night = body["night"]
    assert storage.list_frames(night) and storage.list_frames(night)[0].name == body["frame"]

    r = client.get("/api/latest.jpg")
    assert r.status_code == 200
    assert r.headers["content-type"] == "image/jpeg"
    with Image.open(io.BytesIO(r.content)) as im:
        assert im.size == (80, 60)

    s = client.get("/api/status").json()
    assert s["last_capture_ok"] is True
    assert s["last_capture_at"] == body["captured_at"]
    assert s["latest_frame"] is True
    assert s["frames_current_night"] >= 1


def test_nights_generation_and_delete(client, tmp_path):
    snap = make_image_file(tmp_path / "snap.jpg", size=(64, 48), color=(20, 20, 20))
    _write_config(client, snap)
    for _ in range(3):
        assert client.post("/api/capture").status_code == 200

    nights = client.get("/api/nights").json()
    assert len(nights) == 1
    night = nights[0]["night"]
    assert nights[0]["frames"] == 3
    assert nights[0]["keogram"] is False

    r = client.post(f"/api/nights/{night}/generate")
    assert r.status_code == 200, r.text
    assert r.json()["job"]["state"] == "running"

    deadline = time.time() + 30
    info = None
    while time.time() < deadline:
        info = client.get(f"/api/nights/{night}").json()
        job = info.get("job") or {}
        if job.get("state") in ("done", "error"):
            break
        time.sleep(0.1)
    assert info is not None and info["job"]["state"] == "done", info
    assert info["keogram"] and info["startrails"] and info["timelapse"]
    assert info["generated_at"]

    k = client.get(f"/api/nights/{night}/keogram.jpg")
    assert k.status_code == 200 and k.headers["content-type"] == "image/jpeg"
    with Image.open(io.BytesIO(k.content)) as im:
        assert im.size == (3, 48)  # 3 Bilder → 3 Spalten
    s = client.get(f"/api/nights/{night}/startrails.jpg")
    assert s.status_code == 200
    t = client.get(f"/api/nights/{night}/timelapse.mp4")
    assert t.status_code == 200 and t.headers["content-type"] == "video/mp4"
    assert len(t.content) > 500

    assert client.get("/api/nights/2026-12-99").status_code == 400
    assert client.post("/api/nights/2026-01-01/generate").status_code == 404

    d = client.delete(f"/api/nights/{night}")
    assert d.status_code == 200
    assert not storage.frames_dir(night).exists()
    assert client.get(f"/api/nights/{night}").status_code == 404
    assert client.get(f"/api/nights/{night}/keogram.jpg").status_code == 404


def test_delete_unknown_night(client):
    assert client.delete("/api/nights/2026-01-02").status_code == 404
