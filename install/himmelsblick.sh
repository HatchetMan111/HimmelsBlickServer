#!/usr/bin/env bash
# =============================================================================
#  🌌 HimmelsBlick – Proxmox VE One-Click-Installer
#  https://github.com/HatchetMan111/HimmelsBlickServer
#
#  Erstellt einen unprivilegierten LXC-Container (Debian 12) und installiert
#  darin HimmelsBlick: eine leichte Nachthimmel-Kamera-App mit Web-UI.
#
#  Was die App kann:
#    - Kameraquelle: RTSP-Stream (ffmpeg) oder HTTP-Snapshot (JPEG/PNG)
#    - Bildausschnitt, Drehung, Spiegelung und Keogramm-Spalte im Browser einstellen
#    - Aufnahme-Zeitplan nach Sonnenstand (nur nachts oder dauerhaft)
#    - Keogramm, Startrails und Timelapse automatisch nach Sonnenaufgang
#    - Galerie mit Vorschau/Download, manuelle Auswertung, Aufbewahrung/Löschen
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/HimmelsBlickServer/main/install/himmelsblick.sh)"
#
#  Mit Optionen (hinter dem schließenden Anführungszeichen):
#    ... " --id 215 --ip 192.168.1.60/24 --gateway 192.168.1.1
#
#  Update / Status / Deinstall / Debug:
#    ... " --update     |  ... " --status  |  ... " --uninstall  |  ... " --debug
# =============================================================================
# shellcheck disable=SC1111  # deutsche Anführungszeichen („…“) in Ausgaben sind Absicht
set -Eeuo pipefail

APP_NAME="HimmelsBlick"
APP_SLUG="himmelsblick"
REPO_OWNER="HatchetMan111"
REPO_NAME="HimmelsBlickServer"
REPO_BRANCH="main"
REPO_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}"
UPSTREAM_TARBALL_URL="https://codeload.github.com/${REPO_OWNER}/${REPO_NAME}/tar.gz/refs/heads/${REPO_BRANCH}"
# shellcheck disable=SC2016  # Absicht: Literal, das zum Ausgeben gedacht ist
ONE_LINER='bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/HimmelsBlickServer/main/install/himmelsblick.sh)"'
INSTALLER_VERSION="1.0.1"

APP_ROOT="/opt/himmelsblick"
APP_DATA="/var/lib/himmelsblick"
APP_USER="himmelsblick"
ENV_FILE="/etc/himmelsblick/himmelsblick.env"
SERVICE_NAME="himmelsblick"
PORT_DEFAULT="8784"
NODE_MAJOR="22"

# ── Defaults (per Option überschreibbar) ───────────────────────────────────
PORT="$PORT_DEFAULT"
CT_ID=""
CT_HOSTNAME="$APP_SLUG"
CT_STORAGE=""
CT_ROOTFS="16"
CT_CORES="2"
CT_MEMORY="2048"
CT_SWAP="1024"
CT_BRIDGE="vmbr0"
CT_IP=""
CT_GATEWAY=""
CT_PASSWORD=""
CT_SSHKEY=""
CT_IPV4=""
TEMPLATE_VOLID=""
UPDATE=false
UNINSTALL=false
STATUS_CHECK=false
ASSUME_YES=false
DEBUG=false
CURRENT_STAGE="Initialisierung"
TMP_DIR=""
ERROR_REPORTED=0

# ── Ausgabe ────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  GN=$'\033[1;32m'
  YW=$'\033[1;33m'
  RD=$'\033[1;31m'
  BL=$'\033[1;34m'
  CY=$'\033[1;36m'
  BOLD=$'\033[1m'
  NC=$'\033[0m'
else
  GN=""
  YW=""
  RD=""
  BL=""
  CY=""
  BOLD=""
  NC=""
fi

info() { printf '%b[INFO]%b %s\n' "$BL" "$NC" "$*"; }
ok() { printf '%b[ OK ]%b %s\n' "$GN" "$NC" "$*"; }
warn() { printf '%b[WARN]%b %s\n' "$YW" "$NC" "$*"; }
err() { printf '%b[FAIL]%b %s\n' "$RD" "$NC" "$*" >&2; }
header() { printf '\n%b%b== %s ==%b\n' "$BOLD" "$CY" "$*" "$NC"; }
die() {
  err "$*"
  exit 1
}

diagnose() {
  local id="${CT_ID:-}"
  if [[ -n "$id" ]] && pct status "$id" >/dev/null 2>&1; then
    err "---- Diagnose Container ${id} ----"
    pct exec "$id" -- systemctl status "${SERVICE_NAME}" --no-pager -l 2>&1 | tail -n 20 || true
    pct exec "$id" -- journalctl -u "${SERVICE_NAME}" -n 40 --no-pager 2>&1 || true
    pct exec "$id" -- tail -n 30 /var/log/himmelsblick-setup.log 2>&1 || true
  fi
}

on_error() {
  local ec=$1 line=$2 cmd=$3
  if ((ERROR_REPORTED == 1)); then
    return
  fi
  ERROR_REPORTED=1
  {
    echo ""
    echo -e "${RD}==================== FEHLER ====================${NC}"
    printf 'Exit-Code : %s\n' "$ec"
    printf 'Zeile     : %s\n' "$line"
    printf 'Befehl    : %s\n' "$cmd"
    printf 'Phase     : %s\n' "$CURRENT_STAGE"
    printf 'CTID      : %s\n' "${CT_ID:-<noch nicht gesetzt>}"
    echo -e "${RD}================================================${NC}"
  } >&2
  diagnose >&2 || true
  echo "Voller Trace: Skript mit --debug erneut starten." >&2
  exit 1
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

cleanup() {
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

# ── Hilfe ──────────────────────────────────────────────────────────────────
print_help() {
  cat <<EOF
🌌  HimmelsBlick – Proxmox-Installer

Erstellt einen unprivilegierten LXC (Debian 12) und installiert HimmelsBlick:
Kamera-Aufnahme (RTSP oder HTTP-Snapshot) nach Sonnenstand, Bildausschnitt-
Editor, Keogramm, Startrails, Timelapse und Galerie – alles offline im LXC.

Installation:   ${ONE_LINER}

Optionen (hinter dem schließenden Anführungszeichen anhängen, z. B. ... " --id 215):
  --id ID          Container-ID (Default: nächste freie ab 200)
  --hostname NAME  Container-Hostname (Default: himmelsblick)
  --storage NAME   Storage für rootfs (Default: erster Thin-Pool, z. B. local-lvm)
  --rootfs GB      Disk-Größe (Default: 16 – ca. 2 Wochen Bilder bei 30 s/1080p)
  --cores N        vCPUs (Default: 2)
  --memory MB      RAM (Default: 2048)
  --swap MB        Swap (Default: 1024)
  --bridge BR      Netzwerk-Bridge (Default: vmbr0)
  --ip CIDR        Statt DHCP, z. B. 192.168.1.60/24 (+ --gateway 192.168.1.1)
  --gateway GW     Gateway für statische IP
  --password PW    Root-Passwort im CT (Default: automatisch generiert)
  --sshkey PFAD    Public-Key-Datei oder URL – SSH-Key-Login als root im CT
  --port PORT      Web-UI-Port im Container (Default: ${PORT_DEFAULT})
  --yes / -y       Rückfragen überspringen (z. B. bei --uninstall)
  --update         App im bestehenden Container aktualisieren (Daten bleiben)
  --uninstall      Container stoppen und löschen (inkl. Daten; fragt nach)
  --status         Status anzeigen
  --debug          Vollständiges bash -x-Trace

  Modus: Install (Default) / --update / --uninstall / --status
EOF
}

# ── Argumente ──────────────────────────────────────────────────────────────
parse_args() {
  # Grube (bash -c): `bash -c "$(wget -qLO - URL)" --id 5` belegt das ERSTE
  # Argument nach dem Script-String mit $0, nicht $1 – Optionen würden sonst
  # still geschluckt. Fallback: beginnt $0 mit "-", ist es eine Option.
  local args=("$@")
  if [[ "$0" == -* ]]; then
    args=("$0" "$@")
  fi
  local i=0
  while [[ $i -lt ${#args[@]} ]]; do
    case "${args[$i]}" in
      --id) CT_ID="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --hostname) CT_HOSTNAME="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --storage) CT_STORAGE="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --rootfs) CT_ROOTFS="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --cores) CT_CORES="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --memory) CT_MEMORY="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --swap) CT_SWAP="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --bridge) CT_BRIDGE="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --ip) CT_IP="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --gateway) CT_GATEWAY="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --password) CT_PASSWORD="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --sshkey) CT_SSHKEY="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --port) PORT="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --yes | -y) ASSUME_YES=true; i=$((i + 1)) ;;
      --update) UPDATE=true; i=$((i + 1)) ;;
      --uninstall) UNINSTALL=true; i=$((i + 1)) ;;
      --status) STATUS_CHECK=true; i=$((i + 1)) ;;
      --debug) DEBUG=true; i=$((i + 1)) ;;
      --help | -h) print_help; exit 0 ;;
      *) die "Unbekannte Option: ${args[$i]}  (--help zeigt alle Optionen)" ;;
    esac
  done
  validate_inputs
}

validate_inputs() {
  if ! [[ "$PORT" =~ ^[0-9]+$ ]] || ((PORT < 1 || PORT > 65535)); then
    die "Ungültiger Port: '$PORT' (1–65535 erwartet)."
  fi
  local name val
  for name in CT_CORES CT_MEMORY CT_SWAP CT_ROOTFS; do
    val="${!name}"
    if ! [[ "$val" =~ ^[0-9]+$ ]]; then
      die "Ungültiger Wert für ${name}: '${val}' (Zahl erwartet)."
    fi
  done
  if ((CT_CORES < 1 || CT_MEMORY < 256 || CT_ROOTFS < 4)); then
    die "Werte zu klein: mindestens 1 vCPU, 256 MB RAM, 4 GB Disk."
  fi
  if ! [[ "$CT_HOSTNAME" =~ ^[a-z0-9][a-z0-9-]{0,61}[a-z0-9]$ ]]; then
    die "Ungültiger Hostname: '${CT_HOSTNAME}' (nur a–z, 0–9, Bindestriche)."
  fi
  if [[ -n "$CT_ID" ]] && ! [[ "$CT_ID" =~ ^[0-9]+$ ]]; then
    die "CT-ID muss numerisch sein: '$CT_ID'"
  fi
  local octet='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
  local ip_re="^${octet}\.${octet}\.${octet}\.${octet}/(3[0-2]|[12]?[0-9])$"
  local gw_re="^${octet}\.${octet}\.${octet}\.${octet}$"
  if [[ -n "$CT_IP" ]] && ! [[ "$CT_IP" =~ $ip_re ]]; then
    die "Ungültige --ip: '${CT_IP}' (CIDR erwartet, z. B. 192.168.1.60/24)."
  fi
  if [[ -n "$CT_GATEWAY" ]] && ! [[ "$CT_GATEWAY" =~ $gw_re ]]; then
    die "Ungültiges --gateway: '${CT_GATEWAY}' (IPv4 erwartet)."
  fi
}

# ── Host-Hilfsfunktionen ───────────────────────────────────────────────────
require_root() {
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    die "Bitte als root ausführen (Proxmox-Shell oder sudo -i)."
  fi
  if ! command -v pct >/dev/null 2>&1; then
    die "pct nicht gefunden – das Script muss auf einem Proxmox-VE-Host laufen."
  fi
}

find_free_id() {
  local id
  id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
  if ! [[ "$id" =~ ^[0-9]+$ ]]; then
    id=200
  fi
  if ((id < 200)); then
    id=200
  fi
  while pct status "$id" >/dev/null 2>&1 || qm status "$id" >/dev/null 2>&1; do
    id=$((id + 1))
  done
  printf '%s\n' "$id"
}

find_ct_id() {
  if [[ -n "$CT_ID" ]]; then
    if pct status "$CT_ID" >/dev/null 2>&1; then
      printf '%s\n' "$CT_ID"
      return 0
    fi
    return 1
  fi
  local id hn
  while read -r id; do
    [[ -z "$id" ]] && continue
    hn=$(pct config "$id" 2>/dev/null | awk -F': ' '/^hostname:/ {print $2; exit}' || true)
    if [[ "$hn" == "$CT_HOSTNAME" ]]; then
      printf '%s\n' "$id"
      return 0
    fi
  done < <(pct list 2>/dev/null | awk 'NR>1 {print $1}')
  return 1
}

validate_ctid_free() {
  local id=$1
  if ! [[ "$id" =~ ^[0-9]+$ ]]; then
    die "CT-ID muss numerisch sein: '$id'"
  fi
  if ((id < 100 || id > 999999999)); then
    die "CT-ID muss zwischen 100 und 999999999 liegen: $id"
  fi
  if pct status "$id" >/dev/null 2>&1 || qm status "$id" >/dev/null 2>&1; then
    die "ID $id ist bereits belegt (CT oder VM). Bitte --id <frei> angeben oder --update nutzen."
  fi
}

kib_to_gb() {
  awk -v k="${1:-0}" 'BEGIN { printf "%.1f", k / 1048576 }'
}

select_storage() {
  CURRENT_STAGE="Storage-Auswahl"
  local rows name type avail need_kib chosen="" chosen_type="" chosen_avail=0 best_name="" best_avail=-1
  rows=$(pvesm status --content rootdir 2>/dev/null | awk 'NR>1 && $3=="active" {print $1, $2, $(NF-1)}')
  if [[ -z "$rows" ]]; then
    die "Kein Storage mit rootdir-Unterstützung gefunden (pvesm status --content rootdir)."
  fi
  need_kib=$((CT_ROOTFS * 1024 * 1024))

  if [[ -n "$CT_STORAGE" ]]; then
    if ! awk '{print $1}' <<<"$rows" | grep -qx "$CT_STORAGE"; then
      die "Storage '${CT_STORAGE}' existiert nicht oder unterstützt kein rootdir."
    fi
    avail=$(awk -v n="$CT_STORAGE" '$1==n {print $3; exit}' <<<"$rows")
    if [[ "$avail" =~ ^[0-9]+$ ]] && ((avail < need_kib)); then
      warn "Storage '${CT_STORAGE}' hat nur $(kib_to_gb "$avail") GB frei (benötigt ${CT_ROOTFS} GB) – Overcommit möglich!"
    fi
    ok "Storage: ${CT_STORAGE} (aus --storage)"
    return
  fi

  # 1) Thin-Pool mit genug freiem Platz (lvmthin/zfspool/btrfs)
  while read -r name type avail; do
    [[ -z "$name" ]] && continue
    [[ "$avail" =~ ^[0-9]+$ ]] || continue
    case "$type" in
      lvmthin | zfspool | btrfs)
        if ((avail >= need_kib)); then
          chosen="$name"
          chosen_type="$type"
          chosen_avail="$avail"
          break
        fi
        ;;
    esac
  done <<<"$rows"

  # 2) Sonst: dir/lvm mit genug Platz (z. B. 'local')
  if [[ -z "$chosen" ]]; then
    while read -r name type avail; do
      [[ -z "$name" ]] && continue
      [[ "$avail" =~ ^[0-9]+$ ]] || continue
      case "$type" in
        dir | lvm)
          if ((avail >= need_kib)); then
            chosen="$name"
            chosen_type="$type"
            chosen_avail="$avail"
            break
          fi
          ;;
      esac
    done <<<"$rows"
  fi

  # 3) Nichts hat genug Platz → größten nennen und abbrechen (kein Overcommit)
  if [[ -z "$chosen" ]]; then
    while read -r name type avail; do
      [[ -z "$name" ]] && continue
      [[ "$avail" =~ ^[0-9]+$ ]] || continue
      if ((avail > best_avail)); then
        best_name="$name"
        best_avail="$avail"
      fi
    done <<<"$rows"
    if [[ -n "$best_name" ]]; then
      die "Kein Storage hat ${CT_ROOTFS} GB frei (größter: ${best_name} mit $(kib_to_gb "$best_avail") GB). Bitte --rootfs verkleinern oder --storage angeben."
    fi
    die "Kein Storage mit rootdir-Unterstützung gefunden (pvesm status --content rootdir)."
  fi

  CT_STORAGE="$chosen"
  case "$chosen_type" in
    lvmthin | zfspool | btrfs)
      info "Storage automatisch gewählt: ${CT_STORAGE} (Thin-Pool, $(kib_to_gb "$chosen_avail") GB frei)"
      ok "Storage: ${CT_STORAGE}"
      ;;
    *)
      warn "Kein Thin-Pool mit ${CT_ROOTFS} GB frei – nutze '${CT_STORAGE}' (${chosen_type}, $(kib_to_gb "$chosen_avail") GB frei)."
      ok "Storage: ${CT_STORAGE}"
      ;;
  esac
}

host_arch() {
  case "$(uname -m)" in
    x86_64 | amd64) echo "amd64" ;;
    aarch64 | arm64) echo "arm64" ;;
    *) echo "amd64" ;;
  esac
}

ensure_template() {
  CURRENT_STAGE="Template"
  local arch tpl="" ver
  arch=$(host_arch)
  info "Aktualisiere Template-Liste (pveam update) …"
  pveam update >/dev/null 2>&1 || warn "pveam update fehlgeschlagen – versuche es trotzdem."
  for ver in 12 13; do
    tpl=$(pveam available --section system 2>/dev/null \
      | awk -v p="^debian-${ver}-standard_" -v a="_${arch}\\.tar\\.zst$" '$2 ~ p && $2 ~ a {print $2}' \
      | sort -V | tail -n1)
    if [[ -n "$tpl" ]]; then
      break
    fi
  done
  if [[ -z "$tpl" ]]; then
    die "Kein Debian-Template (12/13, ${arch}) verfügbar. Prüfe: pveam available --section system | grep debian"
  fi
  if ! pveam list local 2>/dev/null | awk '{print $1}' | grep -qF "/${tpl}"; then
    info "Lade Template ${tpl} …"
    if ! pveam download local "$tpl" >/dev/null 2>&1; then
      die "Template-Download fehlgeschlagen: ${tpl}"
    fi
  fi
  TEMPLATE_VOLID=$(pveam list local 2>/dev/null | awk '{print $1}' | grep -F "$tpl" | head -n1 || true)
  if [[ -z "$TEMPLATE_VOLID" ]]; then
    die "Template ${tpl} wurde nicht in 'local' gefunden."
  fi
  ok "Template: ${TEMPLATE_VOLID}"
}

get_ct_ip() {
  local id=$1
  pct exec "$id" -- ip -4 -o addr show dev eth0 2>/dev/null \
    | awk '{print $4}' | cut -d/ -f1 | head -n1 || true
}

wait_for_ct() {
  CURRENT_STAGE="Container-Start"
  local i ip
  for ((i = 1; i <= 60; i++)); do
    if pct status "$CT_ID" 2>/dev/null | grep -q running; then
      break
    fi
    sleep 1
  done
  if ! pct status "$CT_ID" 2>/dev/null | grep -q running; then
    die "Container ${CT_ID} läuft nach 60 s nicht."
  fi
  ip=""
  for ((i = 1; i <= 90; i++)); do
    ip=$(get_ct_ip "$CT_ID")
    if [[ -n "$ip" ]]; then
      break
    fi
    sleep 1
  done
  if [[ -z "$ip" ]]; then
    pct exec "$CT_ID" -- ip addr || true
    die "Container ${CT_ID} hat keine IPv4-Adresse erhalten."
  fi
  CT_IPV4="$ip"
  for ((i = 1; i <= 30; i++)); do
    if pct exec "$CT_ID" -- getent hosts github.com >/dev/null 2>&1; then
      break
    fi
    if ((i == 30)); then
      die "Kein DNS im Container (getent hosts github.com schlägt fehl) – /etc/resolv.conf prüfen."
    fi
    sleep 1
  done
  ok "Container-IP: ${CT_IPV4}"
}

create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net0="name=eth0,bridge=${CT_BRIDGE}"
  if [[ -n "$CT_IP" ]]; then
    net0+=",ip=${CT_IP}"
    if [[ -n "$CT_GATEWAY" ]]; then
      net0+=",gw=${CT_GATEWAY}"
    fi
  else
    net0+=",ip=dhcp"
  fi
  local -a args=(
    "$CT_ID" "$TEMPLATE_VOLID"
    --hostname "$CT_HOSTNAME"
    --cores "$CT_CORES"
    --memory "$CT_MEMORY"
    --swap "$CT_SWAP"
    --rootfs "${CT_STORAGE}:${CT_ROOTFS}"
    --net0 "$net0"
    --unprivileged 1
    --features "nesting=1,keyctl=1"
    --onboot 1
    --start 1
    --description "${APP_NAME} - ${REPO_URL}"
  )
  if [[ -n "$CT_PASSWORD" ]]; then
    args+=(--password "$CT_PASSWORD")
  fi
  info "Erzeuge Container ${CT_ID} (${CT_CORES} vCPU, ${CT_MEMORY} MB RAM, ${CT_ROOTFS} GB auf ${CT_STORAGE}) …"
  pct create "${args[@]}" >/dev/null
  ok "Container ${CT_ID} erstellt und gestartet."
}

install_sshkey() {
  if [[ -z "$CT_SSHKEY" ]]; then
    return 0
  fi
  local keyfile="$CT_SSHKEY"
  if [[ "$CT_SSHKEY" == http://* || "$CT_SSHKEY" == https://* ]]; then
    keyfile="$TMP_DIR/authorized_key"
    if ! curl -fsSL --max-time 20 "$CT_SSHKEY" -o "$keyfile"; then
      die "SSH-Key konnte nicht geladen werden: ${CT_SSHKEY}"
    fi
  fi
  if [[ ! -f "$keyfile" ]]; then
    die "SSH-Key-Datei nicht gefunden: ${keyfile}"
  fi
  pct exec "$CT_ID" -- mkdir -p /root/.ssh
  pct push "$CT_ID" "$keyfile" /root/.ssh/authorized_keys
  pct exec "$CT_ID" -- chmod 700 /root/.ssh
  pct exec "$CT_ID" -- chmod 600 /root/.ssh/authorized_keys
  ok "SSH-Key für root im Container hinterlegt."
}

# ── In-Container-Setup (idempotent, auch für --update) ─────────────────────
write_inner_script() {
  cat >"$TMP_DIR/setup-inner.sh" <<'INNEREOF'
#!/usr/bin/env bash
# =============================================================================
# HimmelsBlick – In-Container-Setup (idempotent – auch für --update)
# Variablen via env: APP_PORT APP_USER APP_ROOT APP_DATA ENV_FILE TARBALL_URL
#                    HOST_DNS NODE_MAJOR
# =============================================================================
set -Eeuo pipefail
trap 'echo "✘ Setup-Fehler: exit $? in Zeile $LINENO: $BASH_COMMAND" >&2' ERR
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

err() { echo "✘ $*" >&2; }
die() { err "$*"; exit 1; }

: "${APP_PORT:?APP_PORT fehlt (env)}"
: "${APP_USER:?APP_USER fehlt (env)}"
: "${APP_ROOT:?APP_ROOT fehlt (env)}"
: "${APP_DATA:?APP_DATA fehlt (env)}"
: "${ENV_FILE:?ENV_FILE fehlt (env)}"
: "${TARBALL_URL:?TARBALL_URL fehlt (env)}"
: "${HOST_DNS:?HOST_DNS fehlt (env)}"
NODE_MAJOR="${NODE_MAJOR:-22}"

echo ">>> DNS fest eintragen (DHCP-DNS ist im LAN unzuverlässig) …"
mkdir -p /etc/dhcp/dhclient-enter-hooks.d
printf '# HimmelsBlick: resolv.conf nicht von DHCP überschreiben lassen\nmake_resolv_conf() { :; }\n' \
  > /etc/dhcp/dhclient-enter-hooks.d/no-dns
printf 'domain home.arpa\nsearch home.arpa\nnameserver %s\nnameserver 1.1.1.1\nnameserver 9.9.9.9\n' \
  "${HOST_DNS}" > /etc/resolv.conf

echo ">>> Zeitzone Europe/Berlin setzen …"
timedatectl set-timezone Europe/Berlin >/dev/null 2>&1 || true
echo "Europe/Berlin" > /etc/timezone

echo ">>> Pakete installieren (Python 3, ffmpeg, curl) …"
apt-get update -qq
apt-get install -y -qq ca-certificates curl tar python3 python3-venv python3-pip ffmpeg >/dev/null

echo ">>> App-Code laden (${TARBALL_URL}) …"
curl -fsSL --retry 3 --connect-timeout 15 "${TARBALL_URL}" -o /tmp/himmelsblick-src.tar.gz
rm -rf /tmp/himmelsblick-src && mkdir -p /tmp/himmelsblick-src
tar --no-same-owner -xzf /tmp/himmelsblick-src.tar.gz -C /tmp/himmelsblick-src --strip-components=1
[ -f /tmp/himmelsblick-src/app/main.py ] || die "Unerwartete Repo-Struktur: app/main.py fehlt im Tarball."
[ -f /tmp/himmelsblick-src/deploy/himmelsblick.service ] || die "Unerwartete Repo-Struktur: deploy/himmelsblick.service fehlt."

echo ">>> Code nach ${APP_ROOT} kopieren …"
mkdir -p "${APP_ROOT}"
rm -rf "${APP_ROOT}/app" "${APP_ROOT}/web" "${APP_ROOT}/deploy"
cp -a /tmp/himmelsblick-src/app "${APP_ROOT}/app"
cp -a /tmp/himmelsblick-src/web "${APP_ROOT}/web"
cp -a /tmp/himmelsblick-src/deploy "${APP_ROOT}/deploy"
rm -rf "${APP_ROOT}/app/__pycache__" "${APP_ROOT}/web/node_modules" "${APP_ROOT}/web/dist"

echo ">>> Python-Umgebung anlegen …"
python3 -m venv "${APP_ROOT}/.venv"
"${APP_ROOT}/.venv/bin/pip" install --quiet --upgrade pip
"${APP_ROOT}/.venv/bin/pip" install --quiet -r "${APP_ROOT}/app/requirements.txt"

if [ -f "${APP_ROOT}/app/static/index.html" ]; then
  echo ">>> Vorgebautes Frontend übernehmen (app/static)."
else
  echo ">>> Kein fertiges Frontend – baue mit Node.js ${NODE_MAJOR} …"
  NODE_MAJOR_INSTALLED=""
  if command -v node >/dev/null 2>&1; then
    NODE_MAJOR_INSTALLED="$(node -v | sed 's/^v//' | cut -d. -f1)"
  fi
  if [ -z "${NODE_MAJOR_INSTALLED}" ] || [ "${NODE_MAJOR_INSTALLED}" -lt 18 ]; then
    curl -fsSL --retry 3 "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" -o /tmp/nodesource-setup.sh
    bash /tmp/nodesource-setup.sh >/dev/null
    apt-get install -y -qq nodejs >/dev/null
  fi
  cd "${APP_ROOT}/web"
  if [ -f package-lock.json ]; then
    npm ci --no-audit --no-fund --loglevel=error
  else
    npm install --no-audit --no-fund --loglevel=error
  fi
  npm run build
  [ -f "${APP_ROOT}/app/static/index.html" ] || die "Frontend-Build fehlgeschlagen: app/static/index.html fehlt."
fi

echo ">>> Dienstbenutzer + Rechte …"
if ! id -u "${APP_USER}" >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin "${APP_USER}"
fi
mkdir -p "${APP_DATA}"
chown -R "${APP_USER}:${APP_USER}" "${APP_ROOT}" "${APP_DATA}"

echo ">>> Konfiguration + systemd-Service …"
mkdir -p "$(dirname "${ENV_FILE}")"
cat > "${ENV_FILE}" <<ENVEOF
HIMMELSBLICK_PORT=${APP_PORT}
HIMMELSBLICK_DATA=${APP_DATA}
PYTHONUNBUFFERED=1
ENVEOF
chmod 640 "${ENV_FILE}"
sed "s|__APP_DIR__|${APP_ROOT}|g" "${APP_ROOT}/deploy/himmelsblick.service" > /etc/systemd/system/himmelsblick.service
systemctl daemon-reload
systemctl enable himmelsblick >/dev/null
systemctl restart himmelsblick

echo ">>> Healthcheck auf Port ${APP_PORT} …"
HEALTH_OK=""
for _ in $(seq 1 30); do
  if curl -fsS --max-time 2 "http://127.0.0.1:${APP_PORT}/health" >/dev/null 2>&1; then
    HEALTH_OK=1
    break
  fi
  sleep 1
done
if [ -z "${HEALTH_OK}" ]; then
  err "HimmelsBlick antwortet nicht auf Port ${APP_PORT}. Letzte Logs:"
  journalctl -u himmelsblick --no-pager 2>/dev/null | tail -n 30 >&2 || true
  exit 1
fi
echo "✔ HimmelsBlick ist aktiv (Port ${APP_PORT})."
INNEREOF
  chmod +x "$TMP_DIR/setup-inner.sh"
}

run_inner_setup() {
  CURRENT_STAGE="App-Installation"
  local host_dns
  host_dns=$(awk '/^nameserver/ {print $2; exit}' /etc/resolv.conf 2>/dev/null || true)
  if [[ -z "$host_dns" ]]; then
    host_dns="1.1.1.1"
  fi
  write_inner_script
  info "Kopiere Setup-Script in den Container und starte die Installation …"
  pct push "$CT_ID" "$TMP_DIR/setup-inner.sh" /tmp/setup-inner.sh
  pct exec "$CT_ID" -- env \
    APP_PORT="$PORT" APP_USER="$APP_USER" APP_ROOT="$APP_ROOT" APP_DATA="$APP_DATA" \
    ENV_FILE="$ENV_FILE" TARBALL_URL="$UPSTREAM_TARBALL_URL" HOST_DNS="$host_dns" \
    NODE_MAJOR="$NODE_MAJOR" \
    bash -c 'set -o pipefail; bash /tmp/setup-inner.sh 2>&1 | tee /var/log/himmelsblick-setup.log'
  ok "App-Installation im Container abgeschlossen."
}

# ── Verifikation ───────────────────────────────────────────────────────────
verify_installation() {
  CURRENT_STAGE="Verifikation"
  header "✅ Verifikation"
  local ct_id="$1" tries=0 code="" svc_code="$CT_IPV4"
  for ((tries = 1; tries <= 30; tries++)); do
    if pct exec "$ct_id" -- systemctl is-active --quiet "${SERVICE_NAME}" 2>/dev/null; then
      break
    fi
    if ((tries == 30)); then
      diagnose
      die "Service ${SERVICE_NAME} läuft nicht. Debug: pct exec ${ct_id} -- journalctl -u ${SERVICE_NAME} -e"
    fi
    sleep 1
  done
  ok "Service ${SERVICE_NAME} läuft."

  tries=0
  while true; do
    code=$(pct exec "$ct_id" -- curl -s -o /dev/null --max-time 3 -w '%{http_code}' \
      "http://127.0.0.1:${PORT}/health" 2>/dev/null || true)
    if [[ "$code" == "200" ]]; then
      break
    fi
    tries=$((tries + 1))
    if ((tries >= 30)); then
      diagnose
      die "Web-UI antwortet nicht (letzter HTTP-Code: ${code:-000}) auf Port ${PORT}."
    fi
    sleep 1
  done
  ok "API antwortet im Container (HTTP 200 auf /health)."

  if ! pct exec "$ct_id" -- test -f "${APP_ROOT}/app/static/index.html" 2>/dev/null; then
    die "Web-UI fehlt: ${APP_ROOT}/app/static/index.html nicht gefunden."
  fi
  ok "Web-UI vorhanden (${APP_ROOT}/app/static/index.html)."

  if pct config "$ct_id" 2>/dev/null | grep -q '^onboot: 1'; then
    ok "Startet automatisch beim Host-Boot (onboot: 1)."
  else
    warn "onboot ist nicht aktiv – der Container startet nach Host-Neustart evtl. nicht automatisch."
    info "Aktivieren mit: pct set ${ct_id} --onboot 1"
  fi

  svc_code=$(get_ct_ip "$ct_id")
  if [[ -n "$svc_code" ]]; then
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${svc_code}:${PORT}/health" || true)
    if [[ "$code" == "200" ]]; then
      ok "Vom Host erreichbar: http://${svc_code}:${PORT} (HTTP 200)"
    else
      warn "Im Container OK, vom Proxmox-Host aber HTTP ${code:-000} über http://${svc_code}:${PORT}."
      info "Prüfe CT-Firewall (pct config ${ct_id} | grep -E 'net0|firewall') und Bridge-Setup."
    fi
  fi
}

# ── Zusammenfassung ────────────────────────────────────────────────────────
print_summary() {
  header "🌌 ${APP_NAME} ist bereit!"
  local ip="${CT_IPV4:-}"
  if [[ -z "$ip" ]]; then
    ip="<IP-ADRESSE>"
  fi
  echo ""
  echo -e "  ${GN}${BOLD}============================================================${NC}"
  echo -e "  ${GN}  🌐 Web-UI:     http://${ip}:${PORT}${NC}"
  echo -e "  ${GN}  🐚 Terminal:   pct enter ${CT_ID}${NC}"
  if [[ -n "$CT_PASSWORD" ]]; then
    echo -e "  ${GN}  🔑 Root-PW:    ${CT_PASSWORD}${NC}"
  fi
  echo -e "  ${GN}  📦 Installer:  v${INSTALLER_VERSION}${NC}"
  echo -e "  ${GN}${BOLD}============================================================${NC}"
  echo ""
  if [[ -z "$CT_IP" ]]; then
    echo -e "  ${CY}Hinweis:${NC} IP per DHCP – kann sich nach Router-/Host-Neustart ändern."
    echo "           Aktuelle URL jederzeit: ${ONE_LINER} --status --id ${CT_ID}"
    echo "           Dauerhaft fest: DHCP-Reservierung im Router oder Neuinstallation"
    echo "           mit --ip <IP>/24 --gateway <GATEWAY>."
    echo ""
  fi
  echo -e "  ${CY}So geht's los:${NC}"
  echo "  1. http://${ip}:${PORT} öffnen"
  echo "  2. Einstellungen → Kameraquelle eintragen, z. B.:"
  echo "       RTSP (thingino):      rtsp://thingino:thingino@<kamera-ip>:554/ch0"
  echo "       Snapshot (generisch): http://<kamera-ip>/snapshot.jpg  (falls JPEG-URL verfügbar)"
  echo "       go2rtc:               http://<go2rtc>:1984/api/frame.jpeg?src=<stream>"
  echo "  3. Reiter „Bildausschnitt“: drehen/spiegeln, Ausschnitt auf den Himmel ziehen,"
  echo "     Keogramm-Spalte setzen, speichern („Verbindung testen“ zeigt das Kamerabild)."
  echo "  4. Nachts nimmt HimmelsBlick automatisch auf; morgens entstehen Keogramm,"
  echo "     Startrails und Timelapse in der Galerie."
  echo ""
  echo -e "  ${CY}Nützliche Befehle:${NC}"
  echo "  Status:     ${ONE_LINER} --status --id ${CT_ID}"
  echo "  Update:     ${ONE_LINER} --update --id ${CT_ID}"
  echo "  Deinstall:  ${ONE_LINER} --uninstall --id ${CT_ID}"
  echo "  Logs:       pct exec ${CT_ID} -- journalctl -u ${SERVICE_NAME} -f"
  echo ""
}

# ── Install / Update / Uninstall / Status ──────────────────────────────────
do_install() {
  require_root
  header "🌌 Installiere ${APP_NAME} (LXC)"
  info "Installer-Version: v${INSTALLER_VERSION}"

  local existing
  if [[ -z "$CT_ID" ]]; then
    existing=$(find_ct_id || true)
    if [[ -n "$existing" ]]; then
      die "Container ${existing} (Hostname '${CT_HOSTNAME}') existiert bereits.
  Update:  ${ONE_LINER} --update --id ${existing}
  Status:  ${ONE_LINER} --status --id ${existing}"
    fi
    CT_ID=$(find_free_id)
    info "Nächste freie CT-ID: ${CT_ID}"
  fi
  validate_ctid_free "$CT_ID"

  if [[ -z "$CT_PASSWORD" ]]; then
    CT_PASSWORD=$(openssl rand -base64 12 2>/dev/null | tr -d '/+=' | cut -c1-14 || true)
    if [[ -z "$CT_PASSWORD" ]]; then
      CT_PASSWORD="himmelsblick-$(date +%s)"
    fi
  fi

  select_storage
  ensure_template
  create_container
  wait_for_ct
  install_sshkey
  run_inner_setup
  verify_installation "$CT_ID"
  print_summary
}

do_update() {
  require_root
  header "🔄 Update ${APP_NAME}"
  local id existing_port
  id=$(find_ct_id || true)
  if [[ -z "$id" ]]; then
    die "Kein Container gefunden (Hostname '${CT_HOSTNAME}'). Bitte --id <CTID> angeben."
  fi
  CT_ID="$id"
  CURRENT_STAGE="Update"
  if ! pct status "$CT_ID" 2>/dev/null | grep -q running; then
    info "Starte Container ${CT_ID} …"
    pct start "$CT_ID" >/dev/null
  fi
  wait_for_ct
  existing_port=$(pct exec "$CT_ID" -- sh -c "sed -n 's/^HIMMELSBLICK_PORT=//p' '${ENV_FILE}' 2>/dev/null | head -n1" 2>/dev/null | tr -d '\r' || true)
  if [[ "$existing_port" =~ ^[0-9]+$ ]]; then
    PORT="$existing_port"
  fi
  info "Aktualisiere ${APP_NAME} aus ${REPO_URL} (Branch ${REPO_BRANCH}), Port ${PORT} …"
  run_inner_setup
  verify_installation "$CT_ID"
  print_summary
  ok "Update abgeschlossen."
}

do_uninstall() {
  require_root
  header "🗑️  Deinstalliere ${APP_NAME}"
  local id answer=""
  id=$(find_ct_id || true)
  if [[ -z "$id" ]]; then
    die "Kein Container gefunden (Hostname '${CT_HOSTNAME}'). Bitte --id <CTID> angeben."
  fi
  CT_ID="$id"
  if ! $ASSUME_YES; then
    if [[ -t 0 ]]; then
      read -r -p "Container ${CT_ID} (${CT_HOSTNAME}) inkl. Bilder/Daten wirklich stoppen und löschen? [j/N]: " answer
    fi
    if [[ ! "$answer" =~ ^[jJyY]$ ]]; then
      die "Abgebrochen – nichts gelöscht. (Ohne Rückfrage mit --yes.)"
    fi
  fi
  CURRENT_STAGE="Deinstallation"
  pct stop "$CT_ID" >/dev/null 2>&1 || true
  if ! pct destroy "$CT_ID" --purge >/dev/null 2>&1; then
    die "Container ${CT_ID} konnte nicht gelöscht werden."
  fi
  ok "Container ${CT_ID} wurde gestoppt und gelöscht (inkl. Bilder/Config im Container)."
}

do_status() {
  require_root
  local id svc ip code existing_port
  id=$(find_ct_id || true)
  if [[ -z "$id" ]]; then
    die "Kein Container gefunden (Hostname '${CT_HOSTNAME}'). Bitte --id <CTID> angeben."
  fi
  CT_ID="$id"
  header "📊 Status ${APP_NAME} (CT ${CT_ID})"
  pct status "$CT_ID" || true
  pct config "$CT_ID" 2>/dev/null | awk -F': ' '/^(hostname|cores|memory|swap|rootfs|onboot|net0):/ {print "  " $0}' || true
  if ! pct config "$CT_ID" 2>/dev/null | grep -q '^onboot: 1'; then
    warn "onboot ist deaktiviert – Container startet nach Host-Neustart nicht automatisch (pct set ${CT_ID} --onboot 1)."
  fi
  if pct status "$CT_ID" 2>/dev/null | grep -q running; then
    svc=$(pct exec "$CT_ID" -- systemctl is-active "${SERVICE_NAME}" 2>/dev/null | head -n1 || true)
    echo "  Service : ${svc:-unbekannt}"
    existing_port=$(pct exec "$CT_ID" -- sh -c "sed -n 's/^HIMMELSBLICK_PORT=//p' '${ENV_FILE}' 2>/dev/null | head -n1" 2>/dev/null | tr -d '\r' || true)
    if [[ "$existing_port" =~ ^[0-9]+$ ]]; then
      PORT="$existing_port"
    fi
    ip=$(get_ct_ip "$CT_ID" || true)
    if [[ -n "$ip" ]]; then
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${ip}:${PORT}/health" || true)
      echo "  Web-UI  : http://${ip}:${PORT}  (Health HTTP ${code:-000})"
    fi
  else
    warn "Container läuft nicht (pct start ${CT_ID})."
  fi
}

main() {
  parse_args "$@"
  TMP_DIR=$(mktemp -d /tmp/himmelsblick-installer.XXXXXX)
  if $DEBUG; then
    set -x
  fi
  if $STATUS_CHECK; then
    do_status
    exit 0
  fi
  if $UNINSTALL; then
    do_uninstall
    exit 0
  fi
  if $UPDATE; then
    do_update
    exit 0
  fi
  do_install
}

main "$@"
