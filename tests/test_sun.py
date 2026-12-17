from datetime import datetime, timezone

from app import sun

LAT, LON = 49.47, 10.03


def test_summer_noon_high():
    # 21.06.2026, 13:15 MESZ (11:15 UTC) – Sonne nahe Mittag, Höchststand ~64°
    elev = sun.solar_elevation(LAT, LON, datetime(2026, 6, 21, 11, 15, tzinfo=timezone.utc))
    assert 62.0 <= elev <= 66.0


def test_winter_noon_low():
    # 21.12.2026, 12:20 MEZ (11:20 UTC) – Winterhöchststand ~17°
    elev = sun.solar_elevation(LAT, LON, datetime(2026, 12, 21, 11, 20, tzinfo=timezone.utc))
    assert 15.0 <= elev <= 19.0


def test_summer_midnight_below_horizon():
    elev = sun.solar_elevation(LAT, LON, datetime(2026, 6, 21, 23, 30, tzinfo=timezone.utc))
    assert elev < -10.0


def test_naive_datetime_is_utc():
    a = sun.solar_elevation(LAT, LON, datetime(2026, 12, 17, 12, 0))
    b = sun.solar_elevation(LAT, LON, datetime(2026, 12, 17, 12, 0, tzinfo=timezone.utc))
    assert abs(a - b) < 1e-9


def test_threshold_day_and_night():
    noon = datetime(2026, 12, 17, 12, 0, tzinfo=timezone.utc)
    night = datetime(2026, 12, 17, 23, 0, tzinfo=timezone.utc)
    assert sun.is_above_threshold(LAT, LON, -6.0, noon) is False
    assert sun.is_above_threshold(LAT, LON, -6.0, night) is True


def test_next_below_threshold_from_noon():
    local = timezone.utc
    start = datetime(2026, 12, 17, 12, 0, tzinfo=local)
    nxt = sun.next_below_threshold(LAT, LON, -6.0, start)
    assert nxt is not None
    assert nxt > start
    assert nxt < datetime(2026, 12, 17, 20, 0, tzinfo=local)
    assert sun.solar_elevation(LAT, LON, nxt) < -6.0


def test_next_below_threshold_already_night():
    start = datetime(2026, 12, 17, 22, 0, tzinfo=timezone.utc)
    assert sun.next_below_threshold(LAT, LON, -6.0, start) == start
