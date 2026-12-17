"""Bildaufbereitung: Zuschnitt/Drehung, Keogramm, Startrails, Timelapse."""

from __future__ import annotations

import io
import logging
import os
import subprocess
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

from .config import AppConfig, CropConfig, TransformConfig

log = logging.getLogger("himmelsblick.imaging")


class ImageError(Exception):
    """Bild konnte nicht gelesen/verarbeitet werden."""


def decode_image(data: bytes) -> Image.Image:
    """Rohbytes (JPEG/PNG/…) prüfen und als RGB-Bild zurückgeben."""
    if not data:
        raise ImageError("Die Kamera hat ein leeres Bild geliefert.")
    try:
        with Image.open(io.BytesIO(data)) as im:
            im.load()
            return im.convert("RGB")
    except Exception as exc:
        raise ImageError(f"Kamerabild ist kein lesbares Bild: {exc}") from exc


def open_image_file(path: Path) -> Image.Image:
    try:
        with Image.open(path) as im:
            im.load()
            return im.convert("RGB")
    except Exception as exc:
        raise ImageError(f"Bild {path.name} nicht lesbar: {exc}") from exc


def apply_transform(img: Image.Image, tr: TransformConfig) -> Image.Image:
    """Drehen (im Uhrzeigersinn) und spiegeln – vor dem Zuschneiden."""
    if tr.rotate:
        img = img.rotate(-tr.rotate, expand=True)
    if tr.flip_h:
        img = ImageOps.mirror(img)
    if tr.flip_v:
        img = ImageOps.flip(img)
    return img


def crop_image(img: Image.Image, crop: CropConfig) -> Image.Image:
    w, h = img.size
    x0 = int(round(crop.x * w))
    y0 = int(round(crop.y * h))
    x1 = int(round((crop.x + crop.w) * w))
    y1 = int(round((crop.y + crop.h) * h))
    x0 = max(0, min(w - 1, x0))
    y0 = max(0, min(h - 1, y0))
    x1 = max(x0 + 1, min(w, x1))
    y1 = max(y0 + 1, min(h, y1))
    return img.crop((x0, y0, x1, y1))


def render_image(img: Image.Image, tr: TransformConfig, stage: str = "final") -> Image.Image:
    """Bild aufbereiten.

    stage = "transform": nur drehen/spiegeln (für den Zuschnitt-Editor),
    stage = "final":     drehen/spiegeln und zuschneiden (so wird gespeichert).
    """
    out = apply_transform(img, tr)
    if stage == "final":
        out = crop_image(out, tr.crop)
    elif stage != "transform":
        raise ValueError(f"Unbekannte Stufe: {stage}")
    return out


def render_bytes(raw: bytes, cfg: AppConfig, stage: str = "final") -> Image.Image:
    return render_image(decode_image(raw), cfg.transform, stage)


def encode_jpeg(img: Image.Image, quality: int = 90) -> bytes:
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=quality)
    return buf.getvalue()


def encode_preview(img: Image.Image, max_side: int = 1600, quality: int = 85) -> bytes:
    preview = img.copy()
    preview.thumbnail((max_side, max_side), Image.Resampling.LANCZOS)
    return encode_jpeg(preview, quality=quality)


def save_image_atomic(img: Image.Image, path: Path, quality: int = 90) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    img.save(tmp, format="JPEG", quality=quality)
    os.replace(tmp, path)


def make_keogram(frame_paths: list[Path], x_percent: float) -> Image.Image:
    """Mittelspalte jedes Bildes (bei ``x_percent`` der Breite) aneinanderreihen."""
    columns: list[np.ndarray] = []
    target_h: int | None = None
    for path in frame_paths:
        im = open_image_file(path)
        w, h = im.size
        x = int(round(max(0.0, min(100.0, x_percent)) / 100.0 * (w - 1)))
        col = im.crop((x, 0, x + 1, h))
        if target_h is None:
            target_h = h
        elif h != target_h:
            col = col.resize((1, target_h), Image.Resampling.BILINEAR)
        columns.append(np.asarray(col, dtype=np.uint8))
    if not columns:
        raise ImageError("Keine Bilder für das Keogramm vorhanden.")
    arr = np.concatenate(columns, axis=1)
    return Image.fromarray(arr, mode="RGB")


def make_startrails(frame_paths: list[Path]) -> Image.Image:
    """Maximum über alle Bilder – Sterne/Flugzeuge zeichnen ihre Bahnen."""
    acc: np.ndarray | None = None
    target_size: tuple[int, int] | None = None
    for path in frame_paths:
        im = open_image_file(path)
        if target_size is None:
            target_size = im.size
        elif im.size != target_size:
            im = im.resize(target_size, Image.Resampling.BILINEAR)
        arr = np.asarray(im, dtype=np.uint8)
        if acc is None:
            acc = arr.copy()
        else:
            np.maximum(acc, arr, out=acc)
    if acc is None:
        raise ImageError("Keine Bilder für die Startrails vorhanden.")
    return Image.fromarray(acc, mode="RGB")


def make_timelapse(frame_paths: list[Path], fps: int, out_path: Path) -> None:
    """MP4 aus den Bildern eines Ordners (ffmpeg, H.264, yuv420p)."""
    if not frame_paths:
        raise ImageError("Keine Bilder für das Timelapse vorhanden.")
    frames_dir = frame_paths[0].parent
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = out_path.with_name(out_path.stem + ".tmp" + out_path.suffix)
    if tmp_path.exists():
        tmp_path.unlink()
    pattern = str(frames_dir / "*.jpg")
    cmd = [
        "ffmpeg",
        "-y",
        "-hide_banner",
        "-loglevel",
        "error",
        "-framerate",
        str(int(fps)),
        "-pattern_type",
        "glob",
        "-i",
        pattern,
        "-vf",
        "scale=trunc(iw/2)*2:trunc(ih/2)*2",
        "-c:v",
        "libx264",
        "-preset",
        "medium",
        "-crf",
        "20",
        "-pix_fmt",
        "yuv420p",
        "-movflags",
        "+faststart",
        str(tmp_path),
    ]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=3600)
    except FileNotFoundError as exc:
        raise ImageError("ffmpeg ist nicht installiert (im LXC: apt-get install ffmpeg).") from exc
    except subprocess.TimeoutExpired as exc:
        raise ImageError("Timelapse-Erzeugung hat das Zeitlimit überschritten.") from exc
    if proc.returncode != 0 or not tmp_path.is_file() or tmp_path.stat().st_size == 0:
        err = (proc.stderr or "").strip().splitlines()
        tail = " | ".join(err[-3:]) if err else f"Exit-Code {proc.returncode}"
        if tmp_path.exists():
            tmp_path.unlink()
        raise ImageError(f"ffmpeg-Timelapse fehlgeschlagen: {tail}")
    os.replace(tmp_path, out_path)
