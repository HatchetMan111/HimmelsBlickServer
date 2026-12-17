import React, { useEffect, useState } from 'react';
import { api } from '../api';
import { fmtNight, fmtShortTime } from '../format';
import { Banner, Card, Spinner } from './ui.jsx';

export default function Gallery({ nights, onRefresh, showToast }) {
  const [open, setOpen] = useState(null);
  const [busy, setBusy] = useState({});

  const anyRunning = nights.some((n) => n.job && n.job.state === 'running');
  useEffect(() => {
    if (!anyRunning) return undefined;
    const t = setInterval(() => {
      onRefresh();
    }, 2000);
    return () => clearInterval(t);
  }, [anyRunning, onRefresh]);

  const generate = async (night) => {
    setBusy((b) => ({ ...b, [night]: 'generate' }));
    try {
      await api(`/api/nights/${night}/generate`, { method: 'POST' });
      showToast(`Auswertung für ${fmtNight(night)} gestartet`);
      await onRefresh();
    } catch (err) {
      showToast(err.message, 'err');
    } finally {
      setBusy((b) => ({ ...b, [night]: null }));
    }
  };

  const remove = async (night) => {
    if (!window.confirm(`Nacht vom ${fmtNight(night)} mit allen Bildern und Auswertungen löschen?`)) {
      return;
    }
    setBusy((b) => ({ ...b, [night]: 'delete' }));
    try {
      await api(`/api/nights/${night}`, { method: 'DELETE' });
      showToast('Nacht gelöscht');
      if (open === night) setOpen(null);
      await onRefresh();
    } catch (err) {
      showToast(err.message, 'err');
    } finally {
      setBusy((b) => ({ ...b, [night]: null }));
    }
  };

  if (!nights.length) {
    return (
      <Card title="Galerie">
        <div className="placeholder">
          Noch keine Nächte aufgenommen. Sobald die Kamera nachts Bilder liefert, erscheinen hier
          Keogramm, Startrails und Timelapse.
        </div>
      </Card>
    );
  }

  return (
    <div className="stack">
      {nights.map((n) => {
        const stamp = encodeURIComponent(n.generated_at || '0');
        const isOpen = open === n.night;
        const running = n.job && n.job.state === 'running';
        return (
          <Card key={n.night} className="night-card">
            <div className="night-head">
              <div>
                <h3>Nacht vom {fmtNight(n.night)}</h3>
                <p className="muted small">
                  {n.frames} Bilder
                  {n.first && n.last ? ` · ${fmtShortTime(n.first)}–${fmtShortTime(n.last)}` : ''}
                  {n.generated_at ? ` · ausgewertet ${fmtShortTime(n.generated_at)}` : ''}
                </p>
              </div>
              <div className="row wrap">
                {running && <Spinner label="Auswertung läuft …" />}
                <button
                  type="button"
                  className="btn small"
                  onClick={() => setOpen(isOpen ? null : n.night)}
                >
                  {isOpen ? 'Schließen' : 'Details'}
                </button>
                {n.frames > 0 && !running && (
                  <button
                    type="button"
                    className="btn small"
                    onClick={() => generate(n.night)}
                    disabled={!!busy[n.night]}
                  >
                    {n.keogram ? 'Neu auswerten' : 'Auswerten'}
                  </button>
                )}
                <button
                  type="button"
                  className="btn small danger"
                  onClick={() => remove(n.night)}
                  disabled={!!busy[n.night] || running}
                >
                  Löschen
                </button>
              </div>
            </div>

            {n.error && <Banner kind="err">Auswertung: {n.error}</Banner>}

            {n.keogram ? (
              <div className="night-thumb">
                <img
                  src={`/api/nights/${n.night}/keogram.jpg?t=${stamp}`}
                  alt={`Keogramm der Nacht ${n.night}`}
                  loading="lazy"
                />
              </div>
            ) : (
              <div className="placeholder small">
                {running
                  ? 'Keogramm, Startrails und Timelapse werden berechnet …'
                  : n.frames === 0
                    ? 'Keine Bilder in dieser Nacht.'
                    : 'Noch nicht ausgewertet – „Auswerten“ drücken.'}
              </div>
            )}

            {isOpen && (
              <div className="night-detail">
                {n.keogram && (
                  <div>
                    <h4>Keogramm</h4>
                    <a
                      href={`/api/nights/${n.night}/keogram.jpg`}
                      target="_blank"
                      rel="noreferrer"
                    >
                      <img
                        src={`/api/nights/${n.night}/keogram.jpg?t=${stamp}`}
                        alt="Keogramm"
                        loading="lazy"
                      />
                    </a>
                    <a
                      className="btn small"
                      href={`/api/nights/${n.night}/keogram.jpg`}
                      download={`keogramm-${n.night}.jpg`}
                    >
                      Herunterladen
                    </a>
                  </div>
                )}
                {n.startrails && (
                  <div>
                    <h4>Startrails</h4>
                    <a
                      href={`/api/nights/${n.night}/startrails.jpg`}
                      target="_blank"
                      rel="noreferrer"
                    >
                      <img
                        src={`/api/nights/${n.night}/startrails.jpg?t=${stamp}`}
                        alt="Startrails"
                        loading="lazy"
                      />
                    </a>
                    <a
                      className="btn small"
                      href={`/api/nights/${n.night}/startrails.jpg`}
                      download={`startrails-${n.night}.jpg`}
                    >
                      Herunterladen
                    </a>
                  </div>
                )}
                {n.timelapse && (
                  <div>
                    <h4>Timelapse</h4>
                    <video
                      controls
                      preload="metadata"
                      src={`/api/nights/${n.night}/timelapse.mp4?t=${stamp}`}
                    />
                    <a
                      className="btn small"
                      href={`/api/nights/${n.night}/timelapse.mp4`}
                      download={`timelapse-${n.night}.mp4`}
                    >
                      Herunterladen
                    </a>
                  </div>
                )}
                {!n.keogram && !n.startrails && !n.timelapse && (
                  <p className="muted small">Für diese Nacht gibt es noch keine Auswertung.</p>
                )}
              </div>
            )}
          </Card>
        );
      })}
    </div>
  );
}
