import React from 'react';

export function SkyMark() {
  return (
    <svg className="brand-mark" viewBox="0 0 48 48" aria-hidden="true">
      <defs>
        <linearGradient id="hb-sky" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" stopColor="#ffd45c" />
          <stop offset="1" stopColor="#ff9d6c" />
        </linearGradient>
      </defs>
      <circle cx="24" cy="24" r="22" fill="rgba(255,212,92,.10)" stroke="rgba(255,212,92,.38)" />
      <path d="M31 12a13 13 0 1 0 6 21 10.5 10.5 0 0 1-6-21z" fill="url(#hb-sky)" />
      <circle cx="35" cy="15" r="2.4" fill="#fff" />
      <circle cx="39" cy="23" r="1.3" fill="#fff" opacity=".8" />
      <circle cx="12" cy="14" r="1.1" fill="#fff" opacity=".55" />
    </svg>
  );
}

export function Card({ title, subtitle, actions, children, className = '' }) {
  return (
    <section className={`card ${className}`}>
      {(title || actions) && (
        <div className="card-head">
          <div>
            {title && <h2>{title}</h2>}
            {subtitle && <p className="muted small">{subtitle}</p>}
          </div>
          {actions && <div className="card-actions">{actions}</div>}
        </div>
      )}
      {children}
    </section>
  );
}

export function Field({ label, hint, children }) {
  return (
    <label className="field">
      <span className="field-label">{label}</span>
      {children}
      {hint && <span className="field-hint">{hint}</span>}
    </label>
  );
}

export function Toggle({ checked, onChange, label, hint }) {
  return (
    <label className="toggle">
      <input type="checkbox" checked={!!checked} onChange={(e) => onChange(e.target.checked)} />
      <span>
        <span className="toggle-label">{label}</span>
        {hint && <span className="field-hint">{hint}</span>}
      </span>
    </label>
  );
}

export function Spinner({ label }) {
  return (
    <span className="spinner-wrap">
      <span className="spinner" aria-hidden="true" />
      {label && <span className="muted small">{label}</span>}
    </span>
  );
}

export function Banner({ kind = 'info', children }) {
  return <div className={`banner ${kind}`}>{children}</div>;
}
