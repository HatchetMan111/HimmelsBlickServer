"""Sonnenstand – NOAA-Näherungsformel, genau genug für Tag/Nacht-Grenzen."""

from __future__ import annotations

import math
from datetime import datetime, timedelta, timezone


def solar_elevation(lat: float, lon: float, when: datetime) -> float:
    """Sonnenhöhe in Grad über dem Horizont (negativ = unter dem Horizont)."""
    if when.tzinfo is None:
        when = when.replace(tzinfo=timezone.utc)
    utc = when.astimezone(timezone.utc)
    doy = utc.timetuple().tm_yday
    hour = utc.hour + utc.minute / 60.0 + utc.second / 3600.0
    gamma = 2.0 * math.pi / 365.0 * (doy - 1 + (hour - 12.0) / 24.0)

    eqtime = 229.18 * (
        0.000075
        + 0.001868 * math.cos(gamma)
        - 0.032077 * math.sin(gamma)
        - 0.014615 * math.cos(2 * gamma)
        - 0.040849 * math.sin(2 * gamma)
    )
    decl = (
        0.006918
        - 0.399912 * math.cos(gamma)
        + 0.070257 * math.sin(gamma)
        - 0.006758 * math.cos(2 * gamma)
        + 0.000907 * math.sin(2 * gamma)
        - 0.002697 * math.cos(3 * gamma)
        + 0.00148 * math.sin(3 * gamma)
    )
    tst = hour * 60.0 + eqtime + 4.0 * lon  # wahre Sonnenzeit in Minuten (UTC-Basis)
    ha = math.radians(tst / 4.0 - 180.0)
    latr = math.radians(lat)
    cosz = math.sin(latr) * math.sin(decl) + math.cos(latr) * math.cos(decl) * math.cos(ha)
    cosz = max(-1.0, min(1.0, cosz))
    return 90.0 - math.degrees(math.acos(cosz))


def is_above_threshold(lat: float, lon: float, threshold: float, when: datetime) -> bool:
    """True, wenn die Sonne unter ``threshold`` Grad steht (Nacht)."""
    return solar_elevation(lat, lon, when) < threshold


def next_below_threshold(
    lat: float,
    lon: float,
    threshold: float,
    start: datetime,
    step_minutes: int = 2,
    horizon_hours: int = 48,
) -> datetime | None:
    """Erster Zeitpunkt ab ``start``, an dem die Sonne unter ``threshold`` steht."""
    if is_above_threshold(lat, lon, threshold, start):
        return start
    t = start
    end = start + timedelta(hours=horizon_hours)
    step = timedelta(minutes=step_minutes)
    while t < end:
        t += step
        if is_above_threshold(lat, lon, threshold, t):
            return t
    return None
