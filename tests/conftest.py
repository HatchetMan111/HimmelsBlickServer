"""Gemeinsame Fixtures für die HimmelsBlick-Backendtests."""

from __future__ import annotations

import sys
from pathlib import Path

import pytest
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))


@pytest.fixture()
def data_dir(tmp_path, monkeypatch):
    d = tmp_path / "data"
    d.mkdir()
    monkeypatch.setenv("HIMMELSBLICK_DATA", str(d))
    monkeypatch.setenv("HIMMELSBLICK_NO_WORKER", "1")
    return d


@pytest.fixture()
def client(data_dir):
    from fastapi.testclient import TestClient

    from app.main import app

    with TestClient(app) as c:
        yield c


def make_image_file(path: Path, size=(64, 48), color=(20, 30, 40), pixels=None) -> Path:
    """Testbild schreiben (PNG für exakte Farben, Endung bestimmt das Format)."""
    img = Image.new("RGB", size, color)
    if pixels:
        for (x, y), col in pixels.items():
            img.putpixel((x, y), col)
    path.parent.mkdir(parents=True, exist_ok=True)
    img.save(path)
    return path
