import React, { useCallback, useEffect, useRef, useState } from 'react';
import { api } from './api';
import { SkyMark } from './components/ui.jsx';
import Overview from './components/Overview.jsx';
import CropEditor from './components/CropEditor.jsx';
import Settings from './components/Settings.jsx';
import Gallery from './components/Gallery.jsx';

const TABS = [
  { id: 'overview', label: 'Übersicht' },
  { id: 'crop', label: 'Bildausschnitt' },
  { id: 'settings', label: 'Einstellungen' },
  { id: 'gallery', label: 'Galerie' },
];

export default function App() {
  const [tab, setTab] = useState('overview');
  const [config, setConfig] = useState(null);
  const [status, setStatus] = useState(null);
  const [nights, setNights] = useState([]);
  const [bootError, setBootError] = useState(null);
  const [toast, setToast] = useState(null);
  const toastTimer = useRef(null);

  const showToast = useCallback((message, kind = 'ok') => {
    setToast({ message, kind });
    if (toastTimer.current) clearTimeout(toastTimer.current);
    toastTimer.current = setTimeout(() => setToast(null), 5000);
  }, []);

  useEffect(
    () => () => {
      if (toastTimer.current) clearTimeout(toastTimer.current);
    },
    []
  );

  const refreshStatus = useCallback(async () => {
    try {
      setStatus(await api('/api/status'));
    } catch {
      /* Polling-Fehler still ignorieren */
    }
  }, []);

  const refreshNights = useCallback(async () => {
    try {
      setNights(await api('/api/nights'));
    } catch {
      /* Polling-Fehler still ignorieren */
    }
  }, []);

  const refreshAll = useCallback(async () => {
    await Promise.all([refreshStatus(), refreshNights()]);
  }, [refreshStatus, refreshNights]);

  useEffect(() => {
    let cancelled = false;
    (async () => {
      try {
        const [cfg, st, ns] = await Promise.all([
          api('/api/config'),
          api('/api/status'),
          api('/api/nights'),
        ]);
        if (!cancelled) {
          setConfig(cfg);
          setStatus(st);
          setNights(ns);
        }
      } catch (err) {
        if (!cancelled) setBootError(err.message);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    const t1 = setInterval(refreshStatus, 5000);
    const t2 = setInterval(refreshNights, 5000);
    return () => {
      clearInterval(t1);
      clearInterval(t2);
    };
  }, [refreshStatus, refreshNights]);

  const saveConfig = useCallback(async (next) => {
    const saved = await api('/api/config', { method: 'PUT', body: next });
    setConfig(saved);
    await refreshStatus();
    return saved;
  }, [refreshStatus]);

  if (bootError) {
    return (
      <div className="boot">
        <div className="card error-card">
          <h1>Verbindung fehlgeschlagen</h1>
          <p className="muted">{bootError}</p>
          <button className="btn primary" type="button" onClick={() => window.location.reload()}>
            Neu laden
          </button>
        </div>
      </div>
    );
  }

  if (!config || !status) {
    return <div className="boot">HimmelsBlick wird geladen …</div>;
  }

  return (
    <div className="app">
      <header className="topbar">
        <div className="topbar-inner">
          <div className="brand">
            <SkyMark />
            <div className="brand-text">
              <span className="brand-name">{config.site_name || 'HimmelsBlick'}</span>
              <span className="brand-sub">Nachthimmel-Kamera</span>
            </div>
          </div>
          <span className={`status-chip ${status.is_night ? 'night' : 'day'}`}>
            <span className="dot" />
            {status.is_night ? 'Nacht' : 'Tag'} · Sonne {Number(status.sun_elevation).toFixed(1)}°
          </span>
        </div>
        <nav className="tabs" aria-label="Bereiche">
          {TABS.map((t) => (
            <button
              key={t.id}
              type="button"
              className={`tab ${tab === t.id ? 'active' : ''}`}
              aria-current={tab === t.id ? 'page' : undefined}
              onClick={() => setTab(t.id)}
            >
              {t.label}
            </button>
          ))}
        </nav>
      </header>

      <main className="content">
        {tab === 'overview' && (
          <Overview
            config={config}
            status={status}
            nights={nights}
            onRefresh={refreshAll}
            onRefreshNights={refreshNights}
            showToast={showToast}
            goto={setTab}
          />
        )}
        {tab === 'crop' && <CropEditor config={config} onSave={saveConfig} showToast={showToast} />}
        {tab === 'settings' && (
          <Settings config={config} onSave={saveConfig} showToast={showToast} />
        )}
        {tab === 'gallery' && (
          <Gallery nights={nights} onRefresh={refreshNights} showToast={showToast} />
        )}
      </main>

      {toast && (
        <div className={`toast ${toast.kind}`} role="status">
          {toast.message}
        </div>
      )}
    </div>
  );
}
