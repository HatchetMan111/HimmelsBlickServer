import React, { useCallback, useEffect, useRef, useState } from 'react';
import { apiBlob, clamp } from '../api';
import { Banner, Card, Field, Spinner } from './ui.jsx';

const MIN_SIZE = 0.05;
const round4 = (v) => Math.round(v * 10000) / 10000;

function buildConfig(config, { rotate, flipH, flipV, crop, keogramX }) {
  return {
    ...config,
    transform: { rotate, flip_h: flipH, flip_v: flipV, crop },
    processing: { ...config.processing, keogram_x: keogramX },
  };
}

export default function CropEditor({ config, onSave, showToast }) {
  const [rotate, setRotate] = useState(config.transform.rotate);
  const [flipH, setFlipH] = useState(config.transform.flip_h);
  const [flipV, setFlipV] = useState(config.transform.flip_v);
  const [crop, setCrop] = useState({ ...config.transform.crop });
  const [keogramX, setKeogramX] = useState(config.processing.keogram_x);
  const [transformUrl, setTransformUrl] = useState(null);
  const [finalUrl, setFinalUrl] = useState(null);
  const [loading, setLoading] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState(null);
  const [drag, setDrag] = useState(null);
  const stageRef = useRef(null);
  const urlsRef = useRef({ transform: null, final: null });

  const loadPreview = useCallback(
    async (stage) => {
      setLoading(true);
      setError(null);
      try {
        const body = {
          config: buildConfig(config, { rotate, flipH, flipV, crop, keogramX }),
        };
        const url = await apiBlob(`/api/preview?stage=${stage}`, { method: 'POST', body });
        if (stage === 'transform') {
          if (urlsRef.current.transform) URL.revokeObjectURL(urlsRef.current.transform);
          urlsRef.current.transform = url;
          setTransformUrl(url);
        } else {
          if (urlsRef.current.final) URL.revokeObjectURL(urlsRef.current.final);
          urlsRef.current.final = url;
          setFinalUrl(url);
        }
      } catch (err) {
        setError(err.message);
      } finally {
        setLoading(false);
      }
    },
    [config, rotate, flipH, flipV, crop, keogramX]
  );

  // Vorschau beim Öffnen und bei jeder Änderung von Drehung/Spiegelung laden.
  useEffect(() => {
    setFinalUrl(null);
    loadPreview('transform');
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [rotate, flipH, flipV]);

  // Objekt-URLs beim Verlassen der Seite freigeben.
  useEffect(
    () => () => {
      if (urlsRef.current.transform) URL.revokeObjectURL(urlsRef.current.transform);
      if (urlsRef.current.final) URL.revokeObjectURL(urlsRef.current.final);
      urlsRef.current = { transform: null, final: null };
    },
    []
  );

  // Ziehen des Ausschnitts (Verschieben + 4 Ecken).
  useEffect(() => {
    if (!drag || !stageRef.current) return undefined;
    const onMove = (e) => {
      const rect = stageRef.current.getBoundingClientRect();
      if (!rect.width || !rect.height) return;
      const dx = (e.clientX - drag.startX) / rect.width;
      const dy = (e.clientY - drag.startY) / rect.height;
      const { x, y, w, h } = drag.orig;
      let nx = x;
      let ny = y;
      let nw = w;
      let nh = h;
      if (drag.mode === 'move') {
        nx = clamp(x + dx, 0, 1 - w);
        ny = clamp(y + dy, 0, 1 - h);
      } else {
        let x0 = x;
        let y0 = y;
        let x1 = x + w;
        let y1 = y + h;
        if (drag.mode.includes('w')) x0 = clamp(x0 + dx, 0, x1 - MIN_SIZE);
        if (drag.mode.includes('e')) x1 = clamp(x1 + dx, x0 + MIN_SIZE, 1);
        if (drag.mode.includes('n')) y0 = clamp(y0 + dy, 0, y1 - MIN_SIZE);
        if (drag.mode.includes('s')) y1 = clamp(y1 + dy, y0 + MIN_SIZE, 1);
        nx = x0;
        ny = y0;
        nw = x1 - x0;
        nh = y1 - y0;
      }
      setCrop({ x: round4(nx), y: round4(ny), w: round4(nw), h: round4(nh) });
    };
    const onUp = () => setDrag(null);
    window.addEventListener('pointermove', onMove);
    window.addEventListener('pointerup', onUp);
    window.addEventListener('pointercancel', onUp);
    return () => {
      window.removeEventListener('pointermove', onMove);
      window.removeEventListener('pointerup', onUp);
      window.removeEventListener('pointercancel', onUp);
    };
  }, [drag]);

  const startDrag = (mode) => (e) => {
    if (e.button !== undefined && e.button !== 0) return;
    e.preventDefault();
    e.stopPropagation();
    setDrag({ mode, startX: e.clientX, startY: e.clientY, orig: { ...crop } });
  };

  const setCropPct = (key, raw) => {
    const v = Number(raw);
    if (Number.isNaN(v)) return;
    setCrop((c) => {
      let { x, y, w, h } = c;
      if (key === 'x') {
        x = clamp(v / 100, 0, 1 - MIN_SIZE);
        w = Math.min(w, 1 - x);
      } else if (key === 'y') {
        y = clamp(v / 100, 0, 1 - MIN_SIZE);
        h = Math.min(h, 1 - y);
      } else if (key === 'w') {
        w = clamp(v / 100, MIN_SIZE, 1 - x);
      } else if (key === 'h') {
        h = clamp(v / 100, MIN_SIZE, 1 - y);
      }
      return { x: round4(x), y: round4(y), w: round4(w), h: round4(h) };
    });
  };

  const handleSave = async () => {
    setSaving(true);
    setError(null);
    try {
      await onSave(buildConfig(config, { rotate, flipH, flipV, crop, keogramX }));
      showToast('Bildausschnitt gespeichert');
    } catch (err) {
      setError(err.message);
      showToast(err.message, 'err');
    } finally {
      setSaving(false);
    }
  };

  const keoLinePct = (crop.x + (keogramX / 100) * crop.w) * 100;

  return (
    <div className="stack">
      <Card
        title="Bildausschnitt & Ausrichtung"
        subtitle="Vorschau direkt von der Kamera. Erst drehen/spiegeln, dann den Ausschnitt auf den Himmel ziehen. Die gestrichelte Linie zeigt die spätere Keogramm-Spalte."
        actions={
          <button
            type="button"
            className="btn small"
            onClick={() => loadPreview('transform')}
            disabled={loading}
          >
            {loading ? 'Lade …' : 'Vorschau neu laden'}
          </button>
        }
      >
        <div className="toolbar">
          <div className="segmented" role="group" aria-label="Drehung">
            {[0, 90, 180, 270].map((deg) => (
              <button
                key={deg}
                type="button"
                className={rotate === deg ? 'active' : ''}
                onClick={() => setRotate(deg)}
              >
                {deg}°
              </button>
            ))}
          </div>
          <button
            type="button"
            className={`btn small ${flipH ? 'active' : ''}`}
            onClick={() => setFlipH((v) => !v)}
          >
            ⇆ Horizontal spiegeln
          </button>
          <button
            type="button"
            className={`btn small ${flipV ? 'active' : ''}`}
            onClick={() => setFlipV((v) => !v)}
          >
            ⇅ Vertikal spiegeln
          </button>
        </div>

        {error && <Banner kind="err">{error}</Banner>}

        {transformUrl ? (
          <div className="crop-wrap">
            <div className="crop-stage" ref={stageRef}>
              <img src={transformUrl} alt="Kameravorschau" draggable="false" />
              {keoLinePct >= 0 && keoLinePct <= 100 && (
                <div className="keo-line" style={{ left: `${keoLinePct}%` }}>
                  <span>Keogramm</span>
                </div>
              )}
              <div
                className="crop-rect"
                style={{
                  left: `${crop.x * 100}%`,
                  top: `${crop.y * 100}%`,
                  width: `${crop.w * 100}%`,
                  height: `${crop.h * 100}%`,
                }}
                onPointerDown={startDrag('move')}
              >
                <span className="crop-size">
                  {Math.round(crop.w * 100)} % × {Math.round(crop.h * 100)} %
                </span>
                {['nw', 'ne', 'sw', 'se'].map((handle) => (
                  <span
                    key={handle}
                    className={`crop-handle ${handle}`}
                    onPointerDown={startDrag(handle)}
                  />
                ))}
              </div>
            </div>
            <p className="muted small">
              Ziehen zum Verschieben, Ecken zum Größe ändern. Der abgedunkelte Bereich wird nicht
              gespeichert.
            </p>
          </div>
        ) : (
          <div className="placeholder">
            {loading
              ? 'Kameravorschau wird geladen …'
              : 'Keine Vorschau – bitte Kameraquelle in den Einstellungen prüfen.'}
          </div>
        )}

        <div className="grid-4">
          <Field label="Links (%)">
            <input
              type="number"
              min="0"
              max="100"
              step="0.5"
              value={Math.round(crop.x * 1000) / 10}
              onChange={(e) => setCropPct('x', e.target.value)}
            />
          </Field>
          <Field label="Oben (%)">
            <input
              type="number"
              min="0"
              max="100"
              step="0.5"
              value={Math.round(crop.y * 1000) / 10}
              onChange={(e) => setCropPct('y', e.target.value)}
            />
          </Field>
          <Field label="Breite (%)">
            <input
              type="number"
              min="5"
              max="100"
              step="0.5"
              value={Math.round(crop.w * 1000) / 10}
              onChange={(e) => setCropPct('w', e.target.value)}
            />
          </Field>
          <Field label="Höhe (%)">
            <input
              type="number"
              min="5"
              max="100"
              step="0.5"
              value={Math.round(crop.h * 1000) / 10}
              onChange={(e) => setCropPct('h', e.target.value)}
            />
          </Field>
        </div>

        <Field
          label={`Keogramm-Spalte: ${keogramX} % der Ausschnittsbreite`}
          hint="Senkrechte Linie im Ausschnitt = Stelle, aus der später das Keogramm gebaut wird (0 % = linker Rand, 100 % = rechter Rand)."
        >
          <input
            type="range"
            min="0"
            max="100"
            step="0.5"
            value={keogramX}
            onChange={(e) => setKeogramX(Number(e.target.value))}
          />
        </Field>

        <div className="row wrap">
          <button
            type="button"
            className="btn"
            onClick={() => loadPreview('final')}
            disabled={loading}
          >
            Finale Vorschau
          </button>
          <button type="button" className="btn primary" onClick={handleSave} disabled={saving}>
            {saving ? 'Speichere …' : 'Ausschnitt speichern'}
          </button>
          {loading && <Spinner label="Kamera wird gefragt …" />}
        </div>

        {finalUrl && (
          <div className="final-preview">
            <h3>So wird gespeichert</h3>
            <img src={finalUrl} alt="Finaler Bildausschnitt" />
          </div>
        )}
      </Card>
    </div>
  );
}
