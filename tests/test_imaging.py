import io
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

from app import imaging
from app.config import AppConfig, CropConfig, TransformConfig
from tests.conftest import make_image_file


def test_rotate_clockwise_90():
    img = Image.new("RGB", (100, 60), (0, 0, 0))
    img.putpixel((0, 0), (255, 0, 0))
    out = imaging.render_image(img, TransformConfig(rotate=90), stage="transform")
    assert out.size == (60, 100)
    # Oben links landet beim Drehen im Uhrzeigersinn oben rechts.
    assert out.getpixel((59, 0)) == (255, 0, 0)


def test_flip_horizontal_and_vertical():
    img = Image.new("RGB", (10, 8), (0, 0, 0))
    img.putpixel((0, 0), (255, 0, 0))
    h = imaging.render_image(img, TransformConfig(flip_h=True), stage="transform")
    assert h.getpixel((9, 0)) == (255, 0, 0)
    v = imaging.render_image(img, TransformConfig(flip_v=True), stage="transform")
    assert v.getpixel((0, 7)) == (255, 0, 0)


def test_crop_fractions():
    img = Image.new("RGB", (100, 80), (0, 0, 0))
    img.putpixel((50, 40), (0, 255, 0))
    tr = TransformConfig(crop=CropConfig(x=0.25, y=0.25, w=0.5, h=0.5))
    out = imaging.render_image(img, tr, stage="final")
    assert out.size == (50, 40)
    assert out.getpixel((25, 20)) == (0, 255, 0)
    full = imaging.render_image(img, tr, stage="transform")
    assert full.size == (100, 80)


def test_render_bytes_decodes_snapshot():
    buf = io.BytesIO()
    Image.new("RGB", (40, 30), (1, 2, 3)).save(buf, format="JPEG")
    cfg = AppConfig()
    out = imaging.render_bytes(buf.getvalue(), cfg, "final")
    assert out.size == (40, 30)
    with pytest.raises(imaging.ImageError):
        imaging.decode_image(b"kein bild")


def test_preview_scales_down():
    img = Image.new("RGB", (3200, 2000), (5, 10, 15))
    data = imaging.encode_preview(img, max_side=1600)
    with Image.open(io.BytesIO(data)) as prev:
        assert prev.size == (1600, 1000)
        assert prev.format == "JPEG"
    small = Image.new("RGB", (800, 600))
    with Image.open(io.BytesIO(imaging.encode_preview(small))) as prev:
        assert prev.size == (800, 600)  # wird nicht hochskaliert


def test_keogram_takes_center_column(tmp_path):
    frames = []
    colors = [(255, 0, 0), (0, 255, 0), (0, 0, 255)]
    for i, col in enumerate(colors):
        p = tmp_path / f"f{i}.png"
        make_image_file(p, size=(9, 4), color=(0, 0, 0), pixels={(4, 1): col})
        frames.append(p)
    keo = imaging.make_keogram(frames, 50.0)
    assert keo.size == (3, 4)
    arr = np.asarray(keo)
    for i, col in enumerate(colors):
        assert tuple(arr[1, i]) == col
        assert tuple(arr[0, i]) == (0, 0, 0)


def test_keogram_other_column_and_mixed_heights(tmp_path):
    p1 = tmp_path / "a.png"
    p2 = tmp_path / "b.png"
    make_image_file(p1, size=(10, 4), color=(0, 0, 0), pixels={(0, 0): (255, 255, 0)})
    make_image_file(p2, size=(10, 8), color=(0, 0, 0), pixels={(0, 0): (0, 255, 255)})
    keo = imaging.make_keogram([p1, p2], 0.0)
    assert keo.size == (2, 4)  # Höhe vom ersten Bild


def test_startrails_max_composite(tmp_path):
    p1 = tmp_path / "a.png"
    p2 = tmp_path / "b.png"
    make_image_file(p1, size=(8, 8), color=(0, 0, 0), pixels={(1, 1): (255, 0, 0)})
    make_image_file(p2, size=(8, 8), color=(0, 0, 0), pixels={(5, 5): (0, 255, 0)})
    out = imaging.make_startrails([p1, p2])
    arr = np.asarray(out)
    assert tuple(arr[1, 1]) == (255, 0, 0)
    assert tuple(arr[5, 5]) == (0, 255, 0)
    assert tuple(arr[0, 0]) == (0, 0, 0)


def test_timelapse_with_ffmpeg(tmp_path):
    fdir = tmp_path / "frames"
    for i in range(4):
        make_image_file(fdir / f"20261216-23000{i}.jpg", size=(64, 48), color=(i * 40, 10, 20))
    out = tmp_path / "out" / "timelapse.mp4"
    imaging.make_timelapse(sorted(fdir.glob("*.jpg")), 5, out)
    assert out.is_file() and out.stat().st_size > 500
    assert out.read_bytes()[4:8] == b"ftyp"


def test_save_image_atomic(tmp_path):
    path = tmp_path / "sub" / "x.jpg"
    imaging.save_image_atomic(Image.new("RGB", (10, 10)), path, quality=90)
    assert path.is_file()
    assert not (tmp_path / "sub" / "x.jpg.tmp").exists()
