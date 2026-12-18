# 🌌 HimmelsBlick – Proxmox-Installer

**Repo:** <https://github.com/HatchetMan111/HimmelsBlickServer>

Nachthimmel-Kamera für Proxmox: nimmt per **RTSP-Stream** oder **HTTP-Snapshot** Bilder
auf (z. B. von einer thingino-/go2rtc-Kamera), schneidet sie im Browser auf den
Himmelsausschnitt zu und erzeugt nachts automatisch **Keogramm**, **Startrails** und
**Timelapse** – alles offline in einem unprivilegierten LXC, ohne Cloud, ohne Konto.

Die App ist die schlanke LXC-Variante für Netzwerkkameras: kein INDI, keine
ZWO-/Raspberry-Pi-Kamera, kein `indi-allsky`-Stack. Als Kameraquelle genügt ein
JPEG-Snapshot (z. B. `http://<kamera-ip>/image.jpg`) oder ein RTSP-Stream
(`rtsp://…/ch0`). Damit läuft sie auch mit günstigen IP-Kameras, die keine
Langzeitbelichtung können – nachts kommen dann vor allem Mond, Wolken und helle
Sterne/Planeten in die Galerie.

## Was die App kann

| Bereich | Funktion |
|---|---|
| **Übersicht** | Live-Bild der letzten Aufnahme, Status (Nacht/Tag, Sonnenhöhe), letzte/next Aufnahme, Bilder der Nacht, Speicher, „Jetzt aufnehmen“ |
| **Bildausschnitt** | Kameravorschau im Browser; **Drehen** (0/90/180/270°), **Spiegeln**, **Zuschneiden** per Drag & Ecken oder Prozentfeldern; **Keogramm-Spalte** als Linie setzen; finale Vorschau |
| **Einstellungen** | Kameraquelle (RTSP/Snapshot, URL, Benutzer/Passwort, Transport, Timeout), **Verbindung testen** mit Testbild; Aufnahme nach Sonnenstand (Breite/Länge, Schwelle, Intervall) oder dauerhaft; automatische Auswertung, Timelapse-fps, Aufbewahrung |
| **Galerie** | Nächte-Liste mit Keogramm-Vorschau, Details mit Keogramm/Startrails/Video, Download, **Neu auswerten**, Löschen |
| **Automatik** | Aufnahme nur bei Sonne unter der Schwelle, Auswertung am Morgen (auch nach Neustart), alte Nächte nach `retention_days` löschen, sofortige Auswertung beim Übergang Nacht→Tag |

## Architektur

```
┌───────────────────────── LXC (unprivilegiert, Debian 12) ─────────────────────────┐
│  React/Vite-SPA  ◄──►  FastAPI (Port 8784)  ──►  SQLite/JSON-Konfig, Frames, Nächte │
│      (Browser)              │                                                       │
│                             ├── Kamera: HTTP-Snapshot (urllib) oder RTSP (ffmpeg)   │
│                             ├── Bild: Drehen/Spiegeln/Zuschnitt (Pillow)            │
│                             └── Auswertung: Keogramm/Startrails (NumPy), MP4 (ffmpeg)│
└───────────────────────────────────────────────────────────────────────────────────┘
```

Daten liegen unter `/var/lib/himmelsblick/` (`frames/<nacht>/`, `nights/<nacht>/` mit
`keogram.jpg`, `startrails.jpg`, `timelapse.mp4`). Eine Nacht läuft von Mittag bis
Mittag: Aufnahmen vor 12 Uhr gehören zur Nacht des Vortags.

## Installation (Einzeiler auf dem Proxmox-Host)

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/HimmelsBlickServer/main/install/himmelsblick.sh)"
```

Das Script legt einen unprivilegierten LXC-Container an (Default: nächste freie ID ab
200, Debian 12, 2 vCPU / 2048 MB RAM / 16 GB Disk auf dem ersten Storage mit genug
freiem Platz), installiert Python, ffmpeg und die App, richtet den systemd-Service
`himmelsblick` ein und prüft `/health` im Container und vom Host. Die Installation dauert
im Container einige Minuten (apt-Pakete + Python-Umgebung).

Danach ist die Web-UI erreichbar unter **`http://<CT-IP>:8784`**. URL, Root-Passwort und
alle Folgekommandos stehen am Ende der Installation.

### Erste Schritte in der Web-UI

1. **Einstellungen → Kameraquelle**: z. B. `RTSP-Stream` mit
   `rtsp://thingino:thingino@<kamera-ip>:554/ch0` (thingino-Hauptstream) oder
   `HTTP-Snapshot` mit einer JPEG-URL (z. B. go2rtc
   `http://<go2rtc>:1984/api/frame.jpeg?src=<stream>`). „Verbindung testen“ zeigt ein Testbild.
2. **Bildausschnitt**: drehen/spiegeln, Ausschnitt auf den Himmel ziehen (Wald als
   Silhouette darf im Bild bleiben oder weggeschnitten werden), Keogramm-Spalte setzen,
   „Finale Vorschau“, speichern.
3. **Zeitplan**: Breitengrad/Längengrad prüfen (Default 49.47 / 10.03), Schwelle `-6°`
   = bürgerliche Dämmerung, Intervall z. B. 30 s.
4. Nachts wird automatisch aufgenommen; morgens entstehen in der **Galerie** Keogramm,
   Startrails und Timelapse (oder per „Jetzt auswerten“).

### Produktiv einrichten – Checkliste

1. **Netz stabil machen**: Der Kamera im Router eine feste IP geben (FritzBox: „immer
   dieselbe IPv4“) und dem Container eine feste Adresse geben (DHCP-Reservierung oder
   statische IP; bei Neuinstallation z. B. `--ip 10.120.1.50/24 --gateway 10.120.1.1`).
2. **Kamera montieren**: fest, wettergeschützt, Blick auf den Himmel (Wald/Silhouette
   darf im Bild bleiben). Linse/Fokus prüfen, WLAN-Empfang am Montageort testen,
   Stromversorgung dauerhaft sicherstellen.
3. **Kameraquelle in HimmelsBlick**: Einstellungen → Kameraquelle (RTSP empfohlen),
   „Verbindung testen“ → Testbild muss erscheinen → „Einstellungen speichern“.
4. **Standort & Zeitplan**: Breitengrad/Längengrad auf den echten Standort setzen (die
   Sonnenhöhe steuert die Aufnahme); „Nur nachts aufnehmen“ an; Sonnenhöhe z. B. `-6°`
   (bürgerliche Dämmerung) bis `-18°` (astronomisch); Intervall wählen (siehe unten).
5. **Bildausschnitt**: drehen/spiegeln, Ausschnitt auf den Himmel ziehen, Keogramm-Spalte
   setzen, „Finale Vorschau“ prüfen, speichern.
6. **Auswertung & Speicher**: „Automatisch auswerten“ an; Timelapse-fps (15–24);
   Aufbewahrung in Tagen passend zur Disk (Default 14). Speicherplatz in der Übersicht
   beobachten.
7. **Nacht-Kontrolle**: nach der ersten Nacht Galerie prüfen (Keogramm, Startrails,
   Timelapse); ggf. Kamera-Einstellungen und Zeitfenster nachjustieren.
8. **Absichern**: keine Portfreigabe ins Internet (die Web-UI hat bewusst keinen Login);
   gelegentlich Backup/Snapshot des CTs; Updates mit `--update --id <CTID>`.

Danach läuft alles unbeaufsichtigt: Der Service startet beim Booten (`onboot: 1`),
Aufnahme beginnt automatisch, sobald die Sonne unter die Schwelle fällt, die Auswertung
läuft am Morgen, alte Nächte werden nach `retention_days` gelöscht.

### Aufnahmerate, Zeitplan & Nacht-Einstellungen

**Wo stellt man die Aufnahmerate ein?** Einstellungen → Zeitplan & Sonnenstand →
**Aufnahmeintervall (Sekunden)**, erlaubt 5–3600 s. Gespeichert wird **ein Bild alle
N Sekunden** (kein Video): `Bilder/Minute = 60 / N`; unter dem Feld zeigt die UI die
aktuelle Umrechnung. Eine „Bilder pro Sekunde“-Aufnahme gibt es bewusst nicht (Minimum
5 s); fps gibt es nur fürs Timelapse-Video unter „Auswertung & Speicher“.

| Intervall | Bilder/Minute | Bilder pro 12-h-Nacht | Timelapse bei 15 fps |
|---:|---:|---:|---:|
| 5 s | 12 | 8.640 | ~576 s |
| 10 s | 6 | 4.320 | ~288 s |
| 15 s | 4 | 2.880 | ~192 s |
| 20 s | 3 | 2.160 | ~144 s |
| 30 s | 2 | 1.440 | ~96 s |
| 60 s | 1 | 720 | ~48 s |
| 120 s | 0,5 | 360 | ~24 s |

Faustregel Speicher (1080p-JPEG ≈ 0,2–0,4 MB): 30 s ≈ 0,3–0,6 GB/Nacht inkl. Video;
16 GB Default reichen mit `retention_days = 14` etwa zwei Wochen. Kürzeres Intervall →
mehr Bilder, mehr Platzbedarf, längere Auswertung.

**Welche „Nacht-Einstellungen“ gibt es in HimmelsBlick?** Alle Werte werden dauerhaft in
`/var/lib/himmelsblick/config.json` gespeichert und gelten jede Nacht; ein separates
Tagesprofil gibt es nicht – mit „Nur nachts aufnehmen“ ist das Intervall automatisch das
Nacht-Intervall. Einstellbar sind: Nur-nachts-Schalter, Sonnenhöhe-Schwelle, Intervall,
Bildausschnitt/Drehung/Spiegelung, Keogramm-Spalte, Timelapse-fps, Auto-Auswertung und
Aufbewahrung. „Beste Einstellungen übernehmen“ heißt: einmal setzen und speichern – sie
bleiben über Updates und Reboots erhalten.

**Kamera-seitige Nachtwerte (Belichtung, Gain, IR, Bild):** Die steuert die Kamera selbst,
nicht HimmelsBlick (B1P/thingino = Auto-Belichtung, kein Shutter-Regler). In der
thingino-Web-UI (`http://<kamera-ip>/`, Login default `root/root`):

- **Config → Photosensing**: Tag/Nacht-Automatik; „Lock mode“ auf `Night` erzwingt Nacht;
  „Change color mode“ (B&W), „Flip IR cut filter“ (IRCUT aus = empfindlicher), „Toggle IR
  850/940 nm“ und „Toggle white light“ **aus** (IR-LEDs bringen am Himmel nichts und
  reflektieren an Bäumen/Glas); Schwellen bzw. „Use time-based schedule“ (Start/Stop).
- **Config → Dusk2Dawn**: Tag/Nacht nach Sonnenstand schalten (Breite/Länge + Offsets).
- **Streamer → Image**: Brightness, Contrast, Sharpness, Saturation, WDR (nachts eher
  aus), Noise reduction/Temporal NR, Weißabgleich, ggf. AE-Kompensation. Höhere Werte
  hellen auf, kosten aber Rauschen – langsam rantasten und eine Nacht testen.

Die Kamera speichert diese Einstellungen selbst dauerhaft; HimmelsBlick zieht nur die
Bilder. **Nicht möglich**: manuelle Langzeitbelichtung/Slow Shutter mit der B1P/thingino.

### Kameraquellen

| Quelle | Beispiel | Hinweis |
|---|---|---|
| thingino RTSP | `rtsp://thingino:thingino@192.168.178.34:554/ch0` | 1080p-Hauptstream, `-rtsp_transport tcp`; **empfohlen**, funktioniert auch mit aktueller thingino-Firmware (getestet) |
| thingino Snapshot | `http://192.168.178.34/x/ch0.jpg?token=…` | aktuelle Firmware schützt `/x/ch0.jpg` mit API-Token/Session; ältere Doku nennt `/image.jpg` → meist ist RTSP einfacher |
| go2rtc | `http://<go2rtc>:1984/api/frame.jpeg?src=<stream>` | für beliebige RTSP/ONVIF-Kameras (auch als HA-Add-on) |
| generischer Snapshot | `http://<kamera-ip>/snapshot.jpg` | Basic Auth über Benutzer/Passwort-Felder oder in der URL |

## Optionen

Optionen kommen hinter das schließende Anführungszeichen:

```bash
bash -c "$(wget -qLO - …/install/himmelsblick.sh)" -- --id 215 --ip 192.168.178.60/24 --gateway 192.168.178.1
```

| Option | Bedeutung | Default |
|---|---|---|
| `--id ID` | Container-ID | nächste freie ab 200 |
| `--hostname NAME` | Container-Hostname | `himmelsblick` |
| `--storage NAME` | Storage für rootfs (Thin-Pool bevorzugt, Platz wird geprüft) | erster Thin-Pool/Storage mit genug frei; sonst `local` o. Ä. |
| `--rootfs GB` | Plattengröße | 16 (≈ 2 Wochen Bilder bei 30 s/1080p) |
| `--cores N` | vCPUs | 2 |
| `--memory MB` | RAM | 2048 |
| `--swap MB` | Swap | 1024 |
| `--bridge BR` | Netzwerk-Bridge | `vmbr0` |
| `--ip CIDR` | statische IP statt DHCP | `dhcp` |
| `--gateway GW` | Gateway bei statischer IP | – |
| `--password PW` | Root-Passwort im CT | automatisch generiert |
| `--sshkey PFAD\|URL` | Public Key für root im CT | – |
| `--port PORT` | Web-UI-Port | 8784 |
| `--yes` / `-y` | Rückfragen überspringen (z. B. `--uninstall`) | – |
| `--update` | App im bestehenden Container aktualisieren (Daten bleiben) | – |
| `--uninstall` | Container stoppen und löschen (fragt nach; inkl. Bilder/Config) | – |
| `--status` | Status, Service, Health und Boot-Autostart (`onboot`) prüfen | – |
| `--debug` | vollständiges `bash -x`-Trace | – |

### Ressourcen

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| Aufnahme + tägliche Auswertung (1080p, 30 s, 14 Tage) | 2 | 2048 MB | 16 GB |
| 4K-/viele Bilder oder länger aufheben | 2–4 | 4096 MB | 32 GB+ |

Faustregel: 1080p-JPEG ≈ 0,25–0,4 MB, ~1.400 Bilder/Nacht (30 s) ≈ 0,4 GB + Timelapse
≈ 0,1 GB → ~0,5 GB/Nacht. `retention_days` (Default 14) begrenzt den Speicherbedarf.

### Update, Status, Deinstallation

```bash
# Status
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/HimmelsBlickServer/main/install/himmelsblick.sh)" --status --id 215
# Update
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/HimmelsBlickServer/main/install/himmelsblick.sh)" --update --id 215
# Deinstallieren (fragt nach; ohne Rückfrage --yes anhängen)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/HimmelsBlickServer/main/install/himmelsblick.sh)" --uninstall --id 215
```

`--update` holt den aktuellen Stand von `main` (inkl. vorgebautem Frontend), erneuert
Code und Python-Umgebung und startet den Service neu; `/var/lib/himmelsblick` bleibt
erhalten. `--uninstall` entfernt den Container samt Daten (vorher Backup/Snapshot, falls
die Nächte wichtig sind).

## Von Hand / Entwicklung

```bash
# Backend (FastAPI + Pillow/NumPy + ffmpeg)
python3 -m venv .venv && .venv/bin/pip install -r app/requirements.txt
.venv/bin/python -m uvicorn app.main:app --host 0.0.0.0 --port 8784

# Web-UI bauen (schreibt nach app/static)
cd web && npm ci && npm run build

# Backend-Tests
PYTEST_DISABLE_PLUGIN_AUTOLOAD=1 python3 -m pytest tests -q

# Installer prüfen
bash -n install/himmelsblick.sh && shellcheck -S warning install/himmelsblick.sh
bash harness/run.sh          # Mock-Proxmox-Harness (173 Checks, kein PVE nötig)
```

Das vorgebaute Frontend liegt im Repo unter `app/static/`; der Installer übernimmt es
direkt. Fehlt es, baut er mit Node.js nach.

## Teststatus

- Backend: `pytest` 50/50 grün; `shellcheck -S warning` sauber
- Mock-Proxmox-Harness: 173/173 (Install, Optionen, Storage-Wahl, Update, Status inkl. onboot-Warnung, DHCP-Hinweis, Uninstall, Fehlerketten)
- **Real auf Proxmox VE 9.1.1 getestet**: Default-Einzeiler ohne Optionen → unprivilegierter
  Debian-12-LXC; Storage-Wahl wählte automatisch `local`, weil der Thin-Pool zu voll war
  (kein Overcommit); Service aktiv, Health OK; **Reboot-Test** (Config + Bilder bleiben);
  `--update` und `--status`; kompletter Web-UI-Durchlauf im Browser mit thingino-RTSP-Kamera
  (Verbindungstest, Bildausschnitt/Keogramm-Spalte, 3 Aufnahmen, Auswertung Keogramm +
  Startrails + Timelapse, Galerie/Download) ohne JS-Fehler.
- **Optionen & Uninstall real**: zweiter CT mit `--id 209 --rootfs 8 --port 8785 --storage local`
  installiert, per `--status` geprüft und mit `--uninstall --yes` rückstandslos gelöscht;
  `--update` auf dem ersten CT aktualisierte Code/Frontend und erhielt Config + Bilder.

## Stolpersteine & Hinweise

- **Nach Host-Neustart nicht erreichbar?** Zwei häufige Ursachen: (1) `onboot` ist
  deaktiviert – `--status --id <CTID>` warnt dann und nennt `pct set <CTID> --onboot 1`;
  (2) die IP kam per DHCP und hat sich geändert – die aktuelle URL steht in `--status`
  (alte URLs zeigen ggf. auf einen anderen Container). Dauerhaft stabil: DHCP-Reservierung
  im Router oder statische IP (`--ip <IP>/24 --gateway <GW>`).
- **Realismus der Kamera**: Eine normale IP-Kamera (z. B. Sonoff B1P/thingino) liefert
  Auto-Belichtung und H.264/JPEG – keine Langzeitbelichtung, kein Fisheye. Nachts sind
  Mond, Wolken, Flugzeuge, helle Sterne/Planeten und helle Satelliten realistisch;
  feine Sternspuren und Meteore nur mit Astro-/Weitwinkelkamera. IR-LEDs ausschalten,
  IR-Cut für Nacht-B&W ggf. abschalten.
- **Keogramm-Spalte** bezieht sich auf den **zugeschnittenen** Frame (im Editor als
  gestrichelte Linie sichtbar).
- **Zuschneiden** passiert vor dem Speichern – gespeichert werden nur die
  zugeschnittenen Bilder (kleinere Daten, schnellere Auswertung).
- **Timelapse** braucht `ffmpeg` (installiert der Installer) und für 1080p ca. 0,6 GB
  RAM; 2 GB RAM im CT sind ausreichend.
- **Zeitzone** wird im Container auf `Europe/Berlin` gesetzt; Sonnenstand kommt aus
  Breite/Länge (nicht aus der Zeitzone).
- **Unprivileged LXC** reicht aus (kein USB, keine Kernel-Module, kein Docker nötig).
- **Storage-Wahl prüft den freien Platz**: Ist der Thin-Pool zu voll (z. B. weniger als
  `--rootfs` GB frei), nimmt der Installer automatisch einen anderen aktiven Storage mit
  genug Platz (z. B. `local`) oder bricht mit Hinweis ab – kein stilles Overcommit.
  Mit `--storage` wird die Wahl erzwungen (Warnung bei zu wenig Platz).
- **Kein Login** in der Web-UI (bewusst, LAN-only). Nicht ins Internet freigeben; die
  RTSP-/Kamera-Zugangsdaten stehen in der Config.
- **Firewall**: Antwortet die UI im Container, aber nicht vom Host, CT-Firewall/Bridge
  prüfen (`pct config <id> | grep -E 'net0|firewall'`).
- **Backup**: Vor Installation/Update Snapshot des Containers bzw. Backup der
  PVE-Konfiguration anlegen.

## Lizenz

MIT – siehe [LICENSE](LICENSE).
