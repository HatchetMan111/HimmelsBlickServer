"""Konfigurationsmodelle von HimmelsBlick."""

from __future__ import annotations

from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, model_validator


class CropConfig(BaseModel):
    """Ausschnitt als Anteile (0..1) des bereits gedrehten/gespiegelten Bildes."""

    model_config = ConfigDict(extra="forbid")

    x: float = Field(0.0, ge=0.0, le=0.99)
    y: float = Field(0.0, ge=0.0, le=0.99)
    w: float = Field(1.0, gt=0.02, le=1.0)
    h: float = Field(1.0, gt=0.02, le=1.0)

    @model_validator(mode="after")
    def _inside_image(self) -> "CropConfig":
        eps = 1e-6
        if self.x + self.w > 1.0 + eps or self.y + self.h > 1.0 + eps:
            raise ValueError(
                "Ausschnitt liegt außerhalb des Bildes (x + Breite bzw. y + Höhe > 100 %)."
            )
        return self


class CameraConfig(BaseModel):
    model_config = ConfigDict(extra="forbid")

    source: Literal["rtsp", "snapshot"] = "rtsp"
    rtsp_url: str = ""
    snapshot_url: str = ""
    username: str = ""
    password: str = ""
    rtsp_transport: Literal["tcp", "udp"] = "tcp"
    timeout_seconds: int = Field(20, ge=3, le=120)


class TransformConfig(BaseModel):
    model_config = ConfigDict(extra="forbid")

    rotate: Literal[0, 90, 180, 270] = 0
    flip_h: bool = False
    flip_v: bool = False
    crop: CropConfig = Field(default_factory=CropConfig)


class ScheduleConfig(BaseModel):
    model_config = ConfigDict(extra="forbid")

    only_night: bool = True
    latitude: float = Field(49.47, ge=-90.0, le=90.0)
    longitude: float = Field(10.03, ge=-180.0, le=180.0)
    sun_altitude: float = Field(-6.0, ge=-90.0, le=90.0)
    interval_seconds: int = Field(30, ge=5, le=3600)


class ProcessingConfig(BaseModel):
    model_config = ConfigDict(extra="forbid")

    keogram_x: float = Field(50.0, ge=0.0, le=100.0)
    timelapse_fps: int = Field(15, ge=1, le=60)
    auto_generate: bool = True
    retention_days: int = Field(14, ge=0, le=365)


class AppConfig(BaseModel):
    model_config = ConfigDict(extra="forbid")

    site_name: str = Field("HimmelsBlick", max_length=80)
    camera: CameraConfig = Field(default_factory=CameraConfig)
    transform: TransformConfig = Field(default_factory=TransformConfig)
    schedule: ScheduleConfig = Field(default_factory=ScheduleConfig)
    processing: ProcessingConfig = Field(default_factory=ProcessingConfig)
