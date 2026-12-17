"""FastAPI-Anwendung: REST-API + Auslieferung der gebauten Web-UI."""

from __future__ import annotations

import asyncio
import logging
import os
import re
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import Body, FastAPI, HTTPException, Query, Response
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from . import APP_VERSION, camera, imaging, storage
from .config import AppConfig
from .worker import Worker

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
log = logging.getLogger("himmelsblick")

worker = Worker()
STATIC_DIR = Path(__file__).resolve().parent / "static"
NIGHT_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


@asynccontextmanager
async def lifespan(_app: FastAPI):
    storage.ensure_dirs()
    if os.environ.get("HIMMELSBLICK_NO_WORKER", "").lower() not in ("1", "true", "yes"):
        worker.start()
    try:
        yield
    finally:
        await worker.stop()


app = FastAPI(title="HimmelsBlick", version=APP_VERSION, lifespan=lifespan)


class ConfigBody(BaseModel):
    config: AppConfig | None = None


def _cfg_from_body(body: ConfigBody | None) -> AppConfig:
    if body is not None and body.config is not None:
        return body.config
    return storage.load_config()


def _check_night(night: str) -> str:
    if not storage.valid_night(night):
        raise HTTPException(status_code=400, detail="Ungültige Nacht-Angabe (erwartet YYYY-MM-DD).")
    return night


def _night_file(night: str, name: str, media_type: str) -> FileResponse:
    _check_night(night)
    path = storage.nights_dir(night) / name
    if not path.is_file():
        raise HTTPException(status_code=404, detail=f"{name} für diese Nacht nicht vorhanden.")
    return FileResponse(path, media_type=media_type, headers={"Cache-Control": "no-cache"})


# ── Gesundheit & Status ────────────────────────────────────────────────────
@app.get("/health")
def health() -> dict:
    return {"status": "ok", "app": "himmelsblick", "version": APP_VERSION}


@app.get("/api/status")
def get_status() -> dict:
    return worker.status()


# ── Konfiguration ──────────────────────────────────────────────────────────
@app.get("/api/config")
def get_config() -> dict:
    return storage.load_config().model_dump()


@app.put("/api/config")
def put_config(cfg: AppConfig) -> dict:
    storage.save_config(cfg)
    return cfg.model_dump()


# ── Kamera-Test & Vorschau ─────────────────────────────────────────────────
@app.post("/api/camera/test")
async def camera_test(body: ConfigBody | None = Body(default=None)) -> Response:
    cfg = _cfg_from_body(body)
    try:
        raw = await asyncio.to_thread(camera.grab_raw, cfg)
        img = await asyncio.to_thread(imaging.decode_image, raw)
        data = await asyncio.to_thread(imaging.encode_preview, img, 1600, 85)
    except (camera.CameraError, imaging.ImageError) as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc
    return Response(content=data, media_type="image/jpeg", headers={"Cache-Control": "no-store"})


@app.post("/api/preview")
async def preview(
    stage: str = Query("final", pattern="^(transform|final)$"),
    body: ConfigBody | None = Body(default=None),
) -> Response:
    cfg = _cfg_from_body(body)
    try:
        raw = await asyncio.to_thread(camera.grab_raw, cfg)
        img = await asyncio.to_thread(imaging.render_bytes, raw, cfg, stage)
        data = await asyncio.to_thread(imaging.encode_preview, img, 1600, 85)
    except (camera.CameraError, imaging.ImageError) as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc
    return Response(content=data, media_type="image/jpeg", headers={"Cache-Control": "no-store"})


# ── Aufnahme ───────────────────────────────────────────────────────────────
@app.post("/api/capture")
async def capture_now() -> dict:
    try:
        return await worker.capture_now()
    except camera.CameraError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc
    except imaging.ImageError as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Aufnahme fehlgeschlagen: {exc}") from exc


@app.get("/api/latest.jpg")
def latest_image() -> FileResponse:
    path = storage.latest_path()
    if not path.is_file():
        raise HTTPException(status_code=404, detail="Noch kein Bild aufgenommen.")
    return FileResponse(path, media_type="image/jpeg", headers={"Cache-Control": "no-store"})


# ── Nächte / Galerie ───────────────────────────────────────────────────────
@app.get("/api/nights")
def list_nights() -> list[dict]:
    result: list[dict] = []
    for night in sorted(storage.list_night_keys(), reverse=True):
        info = storage.night_info(night)
        info["job"] = worker.generating.get(night)
        result.append(info)
    return result


@app.get("/api/nights/{night}")
def get_night(night: str) -> dict:
    _check_night(night)
    info = storage.night_info(night)
    if info["frames"] == 0 and not (info["keogram"] or info["startrails"] or info["timelapse"]):
        raise HTTPException(status_code=404, detail="Nacht nicht gefunden.")
    info["job"] = worker.generating.get(night)
    return info


@app.post("/api/nights/{night}/generate")
async def generate_night(night: str) -> dict:
    _check_night(night)
    if not storage.list_frames(night):
        raise HTTPException(status_code=404, detail="Keine Bilder für diese Nacht vorhanden.")
    job = worker.start_generation(night)
    return {"night": night, "job": job}


@app.delete("/api/nights/{night}")
async def delete_night(night: str) -> dict:
    _check_night(night)
    job = worker.generating.get(night)
    if job and job.get("state") == "running":
        raise HTTPException(status_code=409, detail="Auswertung läuft noch – bitte warten.")
    if not storage.list_frames(night) and not storage.nights_dir(night).is_dir():
        raise HTTPException(status_code=404, detail="Nacht nicht gefunden.")
    storage.delete_night(night)
    worker.generating.pop(night, None)
    return {"ok": True, "night": night}


@app.get("/api/nights/{night}/keogram.jpg")
def night_keogram(night: str) -> FileResponse:
    return _night_file(night, "keogram.jpg", "image/jpeg")


@app.get("/api/nights/{night}/startrails.jpg")
def night_startrails(night: str) -> FileResponse:
    return _night_file(night, "startrails.jpg", "image/jpeg")


@app.get("/api/nights/{night}/timelapse.mp4")
def night_timelapse(night: str) -> FileResponse:
    return _night_file(night, "timelapse.mp4", "video/mp4")


# ── Web-UI ─────────────────────────────────────────────────────────────────
if STATIC_DIR.is_dir():
    app.mount("/", StaticFiles(directory=STATIC_DIR, html=True), name="static")
else:

    @app.get("/")
    def root_hint() -> dict:
        return {
            "app": "HimmelsBlick",
            "hint": "Web-UI ist nicht gebaut (npm run build in web/). API: /api/status",
            "version": APP_VERSION,
        }
