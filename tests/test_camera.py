import subprocess

import pytest

from app import camera
from app.config import AppConfig, CameraConfig


def _cfg(**cam):
    cfg = AppConfig()
    cfg.camera = CameraConfig(**cam)
    return cfg


def test_mask_url_hides_password():
    assert camera.mask_url("rtsp://user:geheim@192.168.1.2:554/ch0") == "rtsp://user:***@192.168.1.2:554/ch0"


def test_configured_checks_source():
    assert camera.configured(AppConfig()) is False
    assert camera.configured(_cfg(source="snapshot", snapshot_url="http://x/image.jpg")) is True
    assert camera.configured(_cfg(source="rtsp", rtsp_url="rtsp://x/ch0")) is True


def test_inject_credentials_only_if_missing():
    url = camera._inject_credentials("rtsp://host:554/ch0", "thingino", "p@ss")
    assert url == "rtsp://thingino:p%40ss@host:554/ch0"
    same = camera._inject_credentials("rtsp://u:p@host/ch0", "x", "y")
    assert same == "rtsp://u:p@host/ch0"


def test_snapshot_via_file_url(tmp_path):
    from tests.conftest import make_image_file

    img = make_image_file(tmp_path / "snap.jpg", size=(32, 24))
    cfg = _cfg(source="snapshot", snapshot_url=img.as_uri())
    data = camera.grab_raw(cfg)
    assert data == img.read_bytes()


def test_snapshot_missing_url():
    with pytest.raises(camera.CameraError, match="Snapshot-URL"):
        camera.grab_raw(_cfg(source="snapshot"))


def test_snapshot_unreachable():
    cfg = _cfg(source="snapshot", snapshot_url="file:///nonexistent/bild.jpg", timeout_seconds=3)
    with pytest.raises(camera.CameraError, match="Snapshot-URL"):
        camera.grab_raw(cfg)


def test_snapshot_invalid_image(tmp_path):
    f = tmp_path / "kein.jpg"
    f.write_text("kein bild")
    cfg = _cfg(source="snapshot", snapshot_url=f.as_uri())
    with pytest.raises(camera.CameraError, match="kein lesbares Bild"):
        camera.grab_raw(cfg)


def test_rtsp_empty_url():
    with pytest.raises(camera.CameraError, match="RTSP-URL"):
        camera.grab_raw(_cfg(source="rtsp"))


def test_rtsp_success_and_credentials(monkeypatch, tmp_path):
    from tests.conftest import make_image_file

    img = make_image_file(tmp_path / "snap.jpg", size=(32, 24))
    seen = {}

    def fake_run(cmd, **kwargs):
        seen["cmd"] = cmd
        seen["timeout"] = kwargs.get("timeout")
        return subprocess.CompletedProcess(cmd, 0, stdout=img.read_bytes(), stderr=b"")

    monkeypatch.setattr(camera.subprocess, "run", fake_run)
    cfg = _cfg(source="rtsp", rtsp_url="rtsp://host:554/ch0", username="thingino", password="geheim")
    data = camera.grab_raw(cfg)
    assert data == img.read_bytes()
    assert "rtsp://thingino:geheim@host:554/ch0" in seen["cmd"]
    assert seen["cmd"][seen["cmd"].index("-rtsp_transport") + 1] == "tcp"
    assert seen["timeout"] == 20


def test_rtsp_failure_message_is_sanitized(monkeypatch):
    def fake_run(cmd, **kwargs):
        return subprocess.CompletedProcess(
            cmd, 1, stdout=b"", stderr=b"rtsp://thingino:geheim@host: Connection refused"
        )

    monkeypatch.setattr(camera.subprocess, "run", fake_run)
    cfg = _cfg(source="rtsp", rtsp_url="rtsp://thingino:geheim@host/ch0")
    with pytest.raises(camera.CameraError) as info:
        camera.grab_raw(cfg)
    msg = str(info.value)
    assert "Connection refused" in msg
    assert "geheim" not in msg


def test_rtsp_timeout(monkeypatch):
    def fake_run(cmd, **kwargs):
        raise subprocess.TimeoutExpired(cmd, 3)

    monkeypatch.setattr(camera.subprocess, "run", fake_run)
    cfg = _cfg(source="rtsp", rtsp_url="rtsp://host/ch0", timeout_seconds=3)
    with pytest.raises(camera.CameraError, match="Zeitlimit"):
        camera.grab_raw(cfg)


def test_rtsp_ffmpeg_missing(monkeypatch):
    def fake_run(cmd, **kwargs):
        raise FileNotFoundError("ffmpeg")

    monkeypatch.setattr(camera.subprocess, "run", fake_run)
    cfg = _cfg(source="rtsp", rtsp_url="rtsp://host/ch0")
    with pytest.raises(camera.CameraError, match="ffmpeg ist nicht installiert"):
        camera.grab_raw(cfg)
