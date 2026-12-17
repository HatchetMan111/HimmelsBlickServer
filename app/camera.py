"""Kamerazugriff: RTSP-Stream per ffmpeg oder HTTP-Snapshot (z. B. thingino)."""

from __future__ import annotations

import logging
import re
import subprocess
import urllib.error
import urllib.parse
import urllib.request

from . import imaging
from .config import AppConfig

log = logging.getLogger("himmelsblick.camera")

MAX_IMAGE_BYTES = 40 * 1024 * 1024
_CRED_RE = re.compile(r"(://[^:/@\s]+:)([^@\s]+)(@)")


class CameraError(Exception):
    """Kamera nicht konfiguriert oder nicht erreichbar."""


def mask_url(url: str) -> str:
    """Passwort in einer URL durch *** ersetzen (für Logs/Fehlermeldungen)."""
    return _CRED_RE.sub(r"\1***\3", url or "")


def configured(cfg: AppConfig) -> bool:
    cam = cfg.camera
    if cam.source == "rtsp":
        return bool(cam.rtsp_url.strip())
    return bool(cam.snapshot_url.strip())


def _inject_credentials(url: str, username: str, password: str) -> str:
    """Benutzername/Passwort in eine URL einsetzen, falls sie dort noch fehlen."""
    if not username:
        return url
    parts = urllib.parse.urlsplit(url)
    if parts.username is not None:
        return url
    creds = (
        urllib.parse.quote(username, safe="")
        + ":"
        + urllib.parse.quote(password, safe="")
        + "@"
    )
    return urllib.parse.urlunsplit(parts._replace(netloc=creds + parts.netloc))


def _sanitize(text: str, cfg: AppConfig) -> str:
    pw = cfg.camera.password
    if pw:
        text = text.replace(pw, "***")
    text = _CRED_RE.sub(r"\1***\3", text)
    return text


def _fetch_snapshot(cfg: AppConfig) -> bytes:
    cam = cfg.camera
    url = cam.snapshot_url.strip()
    if not url:
        raise CameraError("Keine Snapshot-URL konfiguriert.")
    headers = {"User-Agent": "HimmelsBlick/1.0"}
    if cam.username:
        import base64

        token = base64.b64encode(f"{cam.username}:{cam.password}".encode("utf-8")).decode("ascii")
        headers["Authorization"] = f"Basic {token}"
    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=cam.timeout_seconds) as resp:
            data = resp.read(MAX_IMAGE_BYTES + 1)
    except urllib.error.HTTPError as exc:
        raise CameraError(
            f"Snapshot-URL antwortete mit HTTP {exc.code} {exc.reason} ({mask_url(url)})."
        ) from exc
    except urllib.error.URLError as exc:
        reason = getattr(exc, "reason", exc)
        raise CameraError(
            f"Snapshot-URL nicht erreichbar: {_sanitize(str(reason), cfg)} ({mask_url(url)})."
        ) from exc
    except TimeoutError as exc:
        raise CameraError(
            f"Zeitüberschreitung beim Snapshot-Abruf nach {cam.timeout_seconds} s."
        ) from exc
    except ValueError as exc:
        raise CameraError(f"Ungültige Snapshot-URL: {_sanitize(str(exc), cfg)}") from exc
    if len(data) > MAX_IMAGE_BYTES:
        raise CameraError("Snapshot ist zu groß (über 40 MB).")
    return data


def _fetch_rtsp(cfg: AppConfig) -> bytes:
    cam = cfg.camera
    url = cam.rtsp_url.strip()
    if not url:
        raise CameraError("Keine RTSP-URL konfiguriert.")
    url = _inject_credentials(url, cam.username, cam.password)
    cmd = [
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        "error",
        "-rtsp_transport",
        cam.rtsp_transport,
        "-i",
        url,
        "-frames:v",
        "1",
        "-f",
        "image2pipe",
        "-vcodec",
        "mjpeg",
        "-q:v",
        "2",
        "pipe:1",
    ]
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            timeout=cam.timeout_seconds,
            check=False,
        )
    except FileNotFoundError as exc:
        raise CameraError("ffmpeg ist nicht installiert (im LXC: apt-get install ffmpeg).") from exc
    except subprocess.TimeoutExpired as exc:
        raise CameraError(
            f"RTSP-Abruf hat das Zeitlimit von {cam.timeout_seconds} s überschritten."
        ) from exc
    if proc.returncode != 0 or not proc.stdout:
        err = proc.stderr.decode("utf-8", "replace").strip() if proc.stderr else ""
        lines = [ln for ln in err.splitlines() if ln.strip()]
        tail = " | ".join(lines[-3:]) if lines else f"ffmpeg Exit-Code {proc.returncode}"
        raise CameraError(f"RTSP-Abruf fehlgeschlagen: {_sanitize(tail, cfg)}")
    return proc.stdout


def grab_raw(cfg: AppConfig) -> bytes:
    """Ein Bild von der konfigurierten Quelle holen und validieren."""
    data = _fetch_rtsp(cfg) if cfg.camera.source == "rtsp" else _fetch_snapshot(cfg)
    try:
        imaging.decode_image(data)
    except imaging.ImageError as exc:
        raise CameraError(str(exc)) from exc
    return data
