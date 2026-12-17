import React, { useState } from 'react';
import { api } from '../api';
import { fmtBytes, fmtClock, fmtDateTime, fmtNight, fmtNumber, fmtTime } from '../format';
import { Banner, Card, Spinner } from './ui.jsx';

function Stat({ label, value, sub, tone = '' }) {
  return (
    <div className={`stat ${tone}`}>
      <span className="stat-label">{label}</span>
      <span className="stat-value">{value}</span>
      {sub && <span className="stat-sub">{sub}</span>}
    </div>
  );
}

export default function Overview({ status, nights, onRefresh, onRefreshNights, showToast, goto }) {
  const [busy, setBusy] = useState(false);
  const [genBusy, setGenBusy] = useState(false);
  const latestNight = nights[0] || null;
  const latestUrl = status.latest_frame
    ? `/api/latest.jpg?t=${encodeURIComponent(status.last_capture_at || '0')}`
    : null;

  const handleCapture = async () => {
    setBusy(true);
    try {
      const res = await api('/api/capture', { method: 'POST' });
      showToast(`Bild aufgenommen (Nacht ${res.night})`);
      await onRefresh();
    } catch (err) {
      showToast(err.message, 'err');
      await onRefresh();
    } finally {
      setBusy(false);
    }
  };

  const handleGenerate = async (night) => {
    setGenBusy(true);
    try {
      await api(`/api/nights/${night}/generate`, { method: 'POST' });
      showToast('Auswertung gestartet');
      await onRefreshNights();
    } catch (err) {
      showToast(err.message, 'err');
    } finally {
      setGenBusy(false);
    }
  };

  let captureState = 'Pause (Tag)';
  let captureTone = '';
  if (status.capture_allowed) {
    if (status.camera_configured) {
      captureState = status.is_night ? 'Nachtaufnahme aktiv' : 'Daueraufnahme aktiv';
      captureTone = 'good';
    } else {
      captureState = 'Kamera fehlt';
      captureTone = 'warn';
    }
  }

  return (
    <div className="stack">
      {!status.camera_configured && (
        <Banner kind="warn">
          Noch keine Kamera konfiguriert (RTSP-URL oder Snapshot-URL fehlt).{' '}
          <button type="button" className="link" onClick={() => goto('settings')}>
            Jetzt einrichten →
          </button>
        </Banner>
      )}
      {status.last_error && (
        <Banner kind="err">
          Letzter Fehler {status.last_error_at ? `(${fmtDateTime(status.last_error_at)})` : ''}:{' '}
          {status.last_error}
        </Banner>
      )}

      <div className="overview-grid">
        <Card
          className="hero-card"
          title="Aktuelles Bild"
          subtitle={
            status.last_capture_at
              ? `Aufgenommen ${fmtDateTime(status.last_capture_at)}`
              : 'Noch keine Aufnahme'
          }
          actions={
            <button
              type="button"
              className="btn primary"
              onClick={handleCapture}
              disabled={busy || !status.camera_configured}
            >
              {busy ? 'Aufnahme …' : 'Jetzt aufnehmen'}
            </button>
          }
        >
          {latestUrl ? (
            <img className="hero-image" src={latestUrl} alt="Letzte Aufnahme des Himmels" />
          ) : (
            <div className="placeholder">
              Noch kein Bild aufgenommen.
              <br />
              <span className="small">Kamera in den Einstellungen eintragen und „Jetzt aufnehmen“ drücken.</span>
            </div>
          )}
        </Card>

        <div className="stat-grid">
          <Stat
            label="Aufnahme"
            value={captureState}
            tone={captureTone}
            sub={`Intervall ${status.interval_seconds} s`}
          />
          <Stat
            label="Nächste Aufnahme"
            value={status.next_capture_at ? fmtClock(status.next_capture_at, status.now) : '–'}
            sub={
              status.capture_allowed
                ? status.camera_configured
                  ? 'heute'
                  : 'Kamera nicht konfiguriert'
                : 'nach Sonnenuntergang'
            }
          />
          <Stat
            label="Letzte Aufnahme"
            value={status.last_capture_at ? fmtTime(status.last_capture_at) : '–'}
            sub={
              status.last_capture_ok === true
                ? 'erfolgreich'
                : status.last_capture_ok === false
                  ? 'fehlgeschlagen'
                  : 'noch keine'
            }
            tone={status.last_capture_ok === false ? 'bad' : ''}
          />
          <Stat
            label="Bilder diese Nacht"
            value={fmtNumber(status.frames_current_night)}
            sub={`Nacht ${status.current_night}`}
          />
          <Stat
            label="Sonne"
            value={`${Number(status.sun_elevation).toFixed(1)}°`}
            sub={`Schwelle ${status.sun_altitude_threshold}°`}
          />
          <Stat
            label="Speicher"
            value={`${fmtBytes(status.disk.free_bytes)} frei`}
            sub={`${fmtBytes(status.storage_bytes)} Bilder & Auswertungen`}
          />
        </div>
      </div>

      <Card
        title="Letzte Nacht"
        subtitle={
          latestNight
            ? `${fmtNight(latestNight.night)} · ${latestNight.frames} Bilder`
            : undefined
        }
        actions={
          <button type="button" className="btn ghost small" onClick={() => goto('gallery')}>
            Galerie öffnen →
          </button>
        }
      >
        {!latestNight ? (
          <p className="muted">Noch keine Nacht aufgenommen – Aufnahmen starten automatisch in der Nacht.</p>
        ) : (
          <div className="stack-sm">
            {latestNight.error && <Banner kind="err">Auswertung: {latestNight.error}</Banner>}
            {latestNight.keogram ? (
              <img
                className="keogram-preview"
                src={`/api/nights/${latestNight.night}/keogram.jpg?t=${encodeURIComponent(latestNight.generated_at || '0')}`}
                alt={`Keogramm der Nacht ${latestNight.night}`}
              />
            ) : (
              <div className="placeholder small">
                {latestNight.job && latestNight.job.state === 'running'
                  ? 'Auswertung (Keogramm, Startrails, Timelapse) läuft …'
                  : 'Noch nicht ausgewertet – Keogramm, Startrails und Timelapse fehlen.'}
              </div>
            )}
            <div className="row wrap">
              {latestNight.job && latestNight.job.state === 'running' && (
                <Spinner label="Auswertung läuft …" />
              )}
              {latestNight.frames > 0 &&
                !(latestNight.job && latestNight.job.state === 'running') && (
                  <button
                    type="button"
                    className="btn"
                    disabled={genBusy}
                    onClick={() => handleGenerate(latestNight.night)}
                  >
                    {latestNight.keogram ? 'Neu auswerten' : 'Jetzt auswerten'}
                  </button>
                )}
              {latestNight.keogram && (
                <span className="muted small">
                  Keogramm, Startrails und Timelapse gibt es in der Galerie.
                </span>
              )}
            </div>
          </div>
        )}
      </Card>
    </div>
  );
}
