"""Hintergrund-Worker: Aufnahme-Zeitplan, Nacht-Auswertung, Aufräumen."""

from __future__ import annotations

import asyncio
import contextlib
import logging
import time
from datetime import datetime

from . import APP_VERSION, camera, imaging, storage, sun
from .config import AppConfig

log = logging.getLogger("himmelsblick.worker")


def _iso(dt: datetime) -> str:
    return dt.isoformat(timespec="seconds")


class Worker:
    """Läuft als einzelne asyncio-Task neben der FastAPI-App."""

    def __init__(self) -> None:
        self._task: asyncio.Task | None = None
        self._lock_loop: asyncio.AbstractEventLoop | None = None
        self._capture_lock: asyncio.Lock | None = None
        self._gen_lock: asyncio.Lock | None = None
        self._gen_tasks: dict[str, asyncio.Task] = {}
        self.generating: dict[str, dict] = {}
        self.last_capture_at: str | None = None
        self.last_capture_ok: bool | None = None
        self.last_error: str | None = None
        self.last_error_at: str | None = None
        self._last_attempt: float | None = None
        self._was_night: bool | None = None
        self._last_auto_check = 0.0
        self._last_housekeeping = 0.0

    # ── Lifecycle ──────────────────────────────────────────────────────────
    def start(self) -> None:
        storage.ensure_dirs()
        if self._task is None or self._task.done():
            self._task = asyncio.get_running_loop().create_task(self._run_loop())
            log.info("Hintergrund-Worker gestartet.")

    async def stop(self) -> None:
        task, self._task = self._task, None
        if task is not None and not task.done():
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
        for t in list(self._gen_tasks.values()):
            if not t.done():
                t.cancel()
        self._gen_tasks.clear()

    def _locks(self) -> tuple[asyncio.Lock, asyncio.Lock]:
        """Locks gehören zum laufenden Event-Loop (Tests nutzen mehrere Loops)."""
        loop = asyncio.get_running_loop()
        if self._lock_loop is not loop:
            self._capture_lock = asyncio.Lock()
            self._gen_lock = asyncio.Lock()
            self._lock_loop = loop
        assert self._capture_lock is not None and self._gen_lock is not None
        return self._capture_lock, self._gen_lock

    # ── Aufnahme ───────────────────────────────────────────────────────────
    async def capture_now(self, cfg: AppConfig | None = None) -> dict:
        """Sofort ein Bild holen, aufbereiten und als Frame speichern."""
        cfg = cfg or storage.load_config()
        capture_lock, _ = self._locks()
        async with capture_lock:
            started = datetime.now().astimezone()
            try:
                raw = await asyncio.to_thread(camera.grab_raw, cfg)
                img = await asyncio.to_thread(imaging.render_bytes, raw, cfg, "final")
                night = storage.night_key(started)
                path = storage.next_frame_path(night, started)
                await asyncio.to_thread(imaging.save_image_atomic, img, path, 90)
                await asyncio.to_thread(imaging.save_image_atomic, img, storage.latest_path(), 88)
            except Exception as exc:
                self.last_capture_ok = False
                self.last_error = str(exc)
                self.last_error_at = _iso(datetime.now().astimezone())
                raise
            captured = _iso(started)
            self.last_capture_at = captured
            self.last_capture_ok = True
            self.last_error = None
            self.last_error_at = None
            return {
                "ok": True,
                "night": night,
                "frame": path.name,
                "captured_at": captured,
            }

    # ── Schleife ───────────────────────────────────────────────────────────
    async def _run_loop(self) -> None:
        log.info("Worker-Schleife läuft.")
        while True:
            try:
                await self._tick()
            except asyncio.CancelledError:
                raise
            except Exception:
                log.exception("Fehler im Worker-Tick")
            await asyncio.sleep(1.0)

    async def _tick(self) -> None:
        cfg = storage.load_config()
        now = datetime.now().astimezone()
        sched = cfg.schedule
        elev = sun.solar_elevation(sched.latitude, sched.longitude, now)
        night_now = elev < sched.sun_altitude
        now_ts = time.time()

        # Übergang Nacht → Tag: sofort auswerten.
        if self._was_night is None:
            self._was_night = night_now
        elif self._was_night and not night_now:
            if cfg.processing.auto_generate:
                night = storage.night_key(now)
                if self._needs_generation(night):
                    self.start_generation(night)
        self._was_night = night_now

        allowed = night_now or not sched.only_night
        if allowed and camera.configured(cfg):
            if self._last_attempt is None or now_ts - self._last_attempt >= sched.interval_seconds:
                self._last_attempt = now_ts
                try:
                    await self.capture_now(cfg)
                except Exception as exc:
                    log.warning("Automatische Aufnahme fehlgeschlagen: %s", exc)

        if now_ts - self._last_auto_check >= 30.0:
            self._last_auto_check = now_ts
            if cfg.processing.auto_generate:
                try:
                    self._auto_generate_pending(now, night_now)
                except Exception:
                    log.exception("Automatische Auswertung fehlgeschlagen")

        if now_ts - self._last_housekeeping >= 600.0:
            self._last_housekeeping = now_ts
            if cfg.processing.retention_days > 0:
                try:
                    removed = storage.cleanup_old_nights(cfg.processing.retention_days, now)
                    if removed:
                        log.info("Alte Nächte gelöscht: %s", ", ".join(removed))
                except Exception:
                    log.exception("Aufräumen fehlgeschlagen")

    # ── Auswertung ─────────────────────────────────────────────────────────
    def _needs_generation(self, night: str) -> bool:
        info = storage.night_info(night)
        if info["frames"] == 0:
            return False
        job = self.generating.get(night)
        if job and job.get("state") == "running":
            return False
        return not (info["keogram"] and info["startrails"] and info["timelapse"])

    def _auto_generate_pending(self, now: datetime, night_now: bool) -> None:
        current = storage.night_key(now)
        for night in storage.list_night_keys():
            if not self._needs_generation(night):
                continue
            if night < current:
                self.start_generation(night)
                continue
            # Morgen-Auswertung nach Neustart: Sonne ist auf, länger keine Aufnahme.
            if night == current and not night_now and now.hour < 12:
                info = storage.night_info(night)
                last = info.get("last")
                if not last:
                    continue
                try:
                    last_dt = datetime.fromisoformat(last)
                except ValueError:
                    continue
                if (now - last_dt).total_seconds() > 1800:
                    self.start_generation(night)

    def start_generation(self, night: str) -> dict:
        existing = self.generating.get(night)
        if existing and existing.get("state") == "running":
            return existing
        job = {
            "state": "running",
            "started": _iso(datetime.now().astimezone()),
            "finished": None,
            "message": None,
        }
        self.generating[night] = job
        loop = asyncio.get_running_loop()
        self._gen_tasks[night] = loop.create_task(self._generate(night))
        return job

    async def _generate(self, night: str) -> None:
        _, gen_lock = self._locks()
        started = self.generating.get(night, {}).get("started")
        try:
            async with gen_lock:
                await asyncio.to_thread(self._generate_sync, night)
            self.generating[night] = {
                "state": "done",
                "started": started,
                "finished": _iso(datetime.now().astimezone()),
                "message": None,
            }
            log.info("Auswertung für %s abgeschlossen.", night)
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            log.exception("Auswertung für %s fehlgeschlagen", night)
            self.generating[night] = {
                "state": "error",
                "started": started,
                "finished": _iso(datetime.now().astimezone()),
                "message": str(exc),
            }

    def _generate_sync(self, night: str) -> None:
        cfg = storage.load_config()
        frames = storage.list_frames(night)
        if not frames:
            raise RuntimeError("Keine Bilder für diese Nacht vorhanden.")
        out = storage.nights_dir(night)
        out.mkdir(parents=True, exist_ok=True)
        started = _iso(datetime.now().astimezone())

        keogram = imaging.make_keogram(frames, cfg.processing.keogram_x)
        imaging.save_image_atomic(keogram, out / "keogram.jpg", quality=90)
        startrails = imaging.make_startrails(frames)
        imaging.save_image_atomic(startrails, out / "startrails.jpg", quality=90)

        error: str | None = None
        try:
            imaging.make_timelapse(frames, cfg.processing.timelapse_fps, out / "timelapse.mp4")
        except Exception as exc:
            error = str(exc)

        storage.write_meta(
            night,
            {
                "night": night,
                "frames": len(frames),
                "generated_at": started,
                "keogram": True,
                "startrails": True,
                "timelapse": error is None,
                "error": error,
            },
        )
        if error:
            raise RuntimeError(error)

    # ── Status ─────────────────────────────────────────────────────────────
    def status(self) -> dict:
        cfg = storage.load_config()
        now = datetime.now().astimezone()
        sched = cfg.schedule
        elev = round(sun.solar_elevation(sched.latitude, sched.longitude, now), 1)
        night_now = elev < sched.sun_altitude
        allowed = night_now or not sched.only_night

        next_capture: datetime | None
        if allowed:
            if self._last_attempt is None:
                next_capture = now
            else:
                due = datetime.fromtimestamp(self._last_attempt + sched.interval_seconds, tz=now.tzinfo)
                next_capture = max(now, due)
        else:
            next_capture = sun.next_below_threshold(
                sched.latitude, sched.longitude, sched.sun_altitude, now
            )

        current_night = storage.night_key(now)
        return {
            "now": _iso(now),
            "site_name": cfg.site_name,
            "is_night": night_now,
            "sun_elevation": elev,
            "sun_altitude_threshold": sched.sun_altitude,
            "capture_allowed": allowed,
            "camera_configured": camera.configured(cfg),
            "next_capture_at": _iso(next_capture) if next_capture else None,
            "interval_seconds": sched.interval_seconds,
            "last_capture_at": self.last_capture_at,
            "last_capture_ok": self.last_capture_ok,
            "last_error": self.last_error,
            "last_error_at": self.last_error_at,
            "current_night": current_night,
            "frames_current_night": len(storage.list_frames(current_night)),
            "latest_frame": storage.latest_path().is_file(),
            "jobs": {n: dict(j) for n, j in self.generating.items()},
            "disk": storage.disk_usage(),
            "storage_bytes": storage.storage_size_bytes(),
            "version": APP_VERSION,
        }
