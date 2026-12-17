import React, { useEffect, useMemo, useState } from 'react';
import { apiBlob } from '../api';
import { Banner, Card, Field, Spinner, Toggle } from './ui.jsx';

export default function Settings({ config, onSave, showToast }) {
  const [form, setForm] = useState(() => structuredClone(config));
  const [saving, setSaving] = useState(false);
  const [testing, setTesting] = useState(false);
  const [testUrl, setTestUrl] = useState(null);
  const [testError, setTestError] = useState(null);
  const [error, setError] = useState(null);

  useEffect(() => {
    setForm(structuredClone(config));
  }, [config]);

  useEffect(
    () => () => {
      if (testUrl) URL.revokeObjectURL(testUrl);
    },
    [testUrl]
  );

  const dirty = useMemo(
    () => JSON.stringify(form) !== JSON.stringify(config),
    [form, config]
  );

  const set = (section, key, value) => {
    setForm((f) => ({ ...f, [section]: { ...f[section], [key]: value } }));
  };

  const setNum = (section, key, raw) => {
    const v = raw === '' ? 0 : Number(raw);
    if (!Number.isNaN(v)) set(section, key, v);
  };

  const handleTest = async () => {
    setTesting(true);
    setTestError(null);
    try {
      const url = await apiBlob('/api/camera/test', { method: 'POST', body: { config: form } });
      if (testUrl) URL.revokeObjectURL(testUrl);
      setTestUrl(url);
      showToast('Kamera antwortet – Testbild geladen');
    } catch (err) {
      setTestError(err.message);
    } finally {
      setTesting(false);
    }
  };

  const handleSave = async (e) => {
    e?.preventDefault();
    setSaving(true);
    setError(null);
    try {
      await onSave(form);
      showToast('Einstellungen gespeichert');
    } catch (err) {
      setError(err.message);
    } finally {
      setSaving(false);
    }
  };

  const cam = form.camera;
  const intervalNum = Number(form.schedule.interval_seconds);
  const interval = Number.isFinite(intervalNum) && intervalNum >= 5 ? Math.round(intervalNum) : 30;
  const perMin = 60 / interval;
  const perMinText = perMin.toLocaleString('de-DE', { maximumFractionDigits: 1 });
  const perNightText = Math.round((12 * 3600) / interval).toLocaleString('de-DE');

  return (
    <form className="stack" onSubmit={handleSave}>
      {error && <Banner kind="err">{error}</Banner>}

      <Card title="Standort & Name" subtitle="Name der Station in der Kopfzeile.">
        <Field label="Name der Station">
          <input
            type="text"
            maxLength={80}
            value={form.site_name}
            onChange={(e) => setForm((f) => ({ ...f, site_name: e.target.value }))}
          />
        </Field>
      </Card>

      <Card
        title="Kameraquelle"
        subtitle="RTSP-Stream (ffmpeg) oder HTTP-Snapshot (JPEG/PNG von einer URL)."
      >
        <div className="segmented" role="group" aria-label="Kameraquelle">
          <button
            type="button"
            className={cam.source === 'rtsp' ? 'active' : ''}
            onClick={() => set('camera', 'source', 'rtsp')}
          >
            RTSP-Stream
          </button>
          <button
            type="button"
            className={cam.source === 'snapshot' ? 'active' : ''}
            onClick={() => set('camera', 'source', 'snapshot')}
          >
            HTTP-Snapshot
          </button>
        </div>

        {cam.source === 'rtsp' ? (
          <>
            <Field
              label="RTSP-URL"
              hint="Beispiel thingino: rtsp://thingino:thingino@192.168.178.34:554/ch0 (Hauptstream) oder …/ch1 (Substream). Zugangsdaten können auch in der URL stehen."
            >
              <input
                type="text"
                value={cam.rtsp_url}
                placeholder="rtsp://benutzer:passwort@kamera-ip:554/ch0"
                onChange={(e) => set('camera', 'rtsp_url', e.target.value)}
              />
            </Field>
            <div className="grid-2">
              <Field label="RTSP-Transport">
                <select
                  value={cam.rtsp_transport}
                  onChange={(e) => set('camera', 'rtsp_transport', e.target.value)}
                >
                  <option value="tcp">TCP (robust, empfohlen)</option>
                  <option value="udp">UDP</option>
                </select>
              </Field>
              <Field label="Zeitlimit (Sekunden)" hint="Maximale Wartezeit je Bildabruf.">
                <input
                  type="number"
                  min="3"
                  max="120"
                  value={cam.timeout_seconds}
                  onChange={(e) => setNum('camera', 'timeout_seconds', e.target.value)}
                />
              </Field>
            </div>
          </>
        ) : (
          <>
            <Field
              label="Snapshot-URL"
              hint="JPEG-URL der Kamera (z. B. http://<kamera-ip>/snapshot.jpg) oder go2rtc: http://<host>:1984/api/frame.jpeg?src=<stream>. Aktuelle thingino-Firmware schützt /x/ch0.jpg mit API-Token/Session – dort ist RTSP der einfachere Weg."
            >
              <input
                type="text"
                value={cam.snapshot_url}
                placeholder="http://<kamera-ip>/snapshot.jpg"
                onChange={(e) => set('camera', 'snapshot_url', e.target.value)}
              />
            </Field>
            <Field label="Zeitlimit (Sekunden)" hint="Maximale Wartezeit je Bildabruf.">
              <input
                type="number"
                min="3"
                max="120"
                value={cam.timeout_seconds}
                onChange={(e) => setNum('camera', 'timeout_seconds', e.target.value)}
              />
            </Field>
          </>
        )}

        <div className="grid-2">
          <Field label="Benutzername" hint="Optional – nur wenn die Kamera Basic Auth verlangt.">
            <input
              type="text"
              autoComplete="off"
              value={cam.username}
              onChange={(e) => set('camera', 'username', e.target.value)}
            />
          </Field>
          <Field label="Passwort">
            <input
              type="password"
              autoComplete="off"
              value={cam.password}
              onChange={(e) => set('camera', 'password', e.target.value)}
            />
          </Field>
        </div>

        <p className="muted small">
          Hinweis: Belichtung, Gain, IR-Cut und IR-LEDs stellt die Kamera selbst ein
          (thingino-Web-UI → Config/Photosensing und Streamer/Image, ggf. Config/Dusk2Dawn).
          HimmelsBlick steuert Aufnahmezeit, Intervall und Bildausschnitt.
        </p>

        <div className="row wrap">
          <button type="button" className="btn" onClick={handleTest} disabled={testing}>
            {testing ? 'Teste …' : 'Verbindung testen'}
          </button>
          {testing && <Spinner label="Kamera wird gefragt …" />}
        </div>
        {testError && <Banner kind="err">{testError}</Banner>}
        {testUrl && (
          <div className="test-preview">
            <img src={testUrl} alt="Kamera-Testbild" />
            <span className="muted small">Testbild der Kamera (ungekürzt, ungedreht)</span>
          </div>
        )}
      </Card>

      <Card
        title="Zeitplan & Sonnenstand"
        subtitle="Wann aufgenommen wird – gesteuert über die Sonnenhöhe am Standort."
      >
        <Toggle
          checked={form.schedule.only_night}
          onChange={(v) => set('schedule', 'only_night', v)}
          label="Nur nachts aufnehmen"
          hint="Aus: Daueraufnahme rund um die Uhr (verbraucht mehr Speicher)."
        />
        <div className="grid-2">
          <Field label="Breitengrad (°)" hint="Nördlich positiv, z. B. 49.47 für Creglingen.">
            <input
              type="number"
              min="-90"
              max="90"
              step="0.01"
              value={form.schedule.latitude}
              onChange={(e) => setNum('schedule', 'latitude', e.target.value)}
            />
          </Field>
          <Field label="Längengrad (°)" hint="Östlich positiv, z. B. 10.03 für Creglingen.">
            <input
              type="number"
              min="-180"
              max="180"
              step="0.01"
              value={form.schedule.longitude}
              onChange={(e) => setNum('schedule', 'longitude', e.target.value)}
            />
          </Field>
          <Field
            label="Sonnenhöhe-Schwelle (°)"
            hint="Aufnahme, solange die Sonne darunter steht. -6 = bürgerliche Dämmerung, -12 = nautisch, -18 = astronomisch."
          >
            <input
              type="number"
              min="-90"
              max="90"
              step="0.5"
              value={form.schedule.sun_altitude}
              onChange={(e) => setNum('schedule', 'sun_altitude', e.target.value)}
            />
          </Field>
          <Field
            label="Aufnahmeintervall (Sekunden)"
            hint={`5–3600 s = ein Bild alle ${interval} s → ca. ${perMinText} Bilder pro Minute (≈ ${perNightText} Bilder in einer 12-h-Nacht). Es wird kein Video aufgenommen; die Bildrate des Timelapse steht unter „Auswertung & Speicher“.`}
          >
            <input
              type="number"
              min="5"
              max="3600"
              value={form.schedule.interval_seconds}
              onChange={(e) => setNum('schedule', 'interval_seconds', e.target.value)}
            />
          </Field>
        </div>
      </Card>

      <Card
        title="Auswertung & Speicher"
        subtitle="Keogramm, Startrails und Timelapse werden nach Sonnenaufgang automatisch erzeugt."
      >
        <Toggle
          checked={form.processing.auto_generate}
          onChange={(v) => set('processing', 'auto_generate', v)}
          label="Automatisch auswerten"
          hint="Am Morgen (bzw. nach Sonnenaufgang) Keogramm, Startrails und Timelapse erzeugen."
        />
        <div className="grid-2">
          <Field
            label="Timelapse-Bildrate (fps)"
            hint="Nur fürs Abspielen des Videos (1–60 fps): Bei 30 s Intervall ergeben 12 h Nacht (1.440 Bilder) mit 15 fps ein ca. 96 s langes Timelapse."
          >
            <input
              type="number"
              min="1"
              max="60"
              value={form.processing.timelapse_fps}
              onChange={(e) => setNum('processing', 'timelapse_fps', e.target.value)}
            />
          </Field>
          <Field label="Aufbewahrung (Tage)" hint="0 = nie automatisch löschen. Ältere Nächte (Bilder + Auswertung) werden entfernt.">
            <input
              type="number"
              min="0"
              max="365"
              value={form.processing.retention_days}
              onChange={(e) => setNum('processing', 'retention_days', e.target.value)}
            />
          </Field>
        </div>
        <p className="muted small">
          Die Keogramm-Spalte stellst du im Reiter „Bildausschnitt“ ein (derzeit {form.processing.keogram_x} %).
        </p>
      </Card>

      <div className="savebar">
        {dirty ? (
          <span className="muted small">Ungespeicherte Änderungen</span>
        ) : (
          <span className="muted small">Alles gespeichert</span>
        )}
        <button type="submit" className="btn primary" disabled={saving || !dirty}>
          {saving ? 'Speichere …' : 'Einstellungen speichern'}
        </button>
      </div>
    </form>
  );
}
