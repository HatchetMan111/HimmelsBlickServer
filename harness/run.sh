#!/usr/bin/env bash
# =============================================================================
#  🧪 HimmelsBlickServer – Mock-Harness
#  Testet install/himmelsblick.sh End-to-End gegen gemockte Proxmox-Umgebung:
#   - `unshare -rm` mappt den Harness-User auf root (EUID-Prüfung des Scripts)
#   - pct/pveam/pvesm/pvesh/qm/curl/apt-get/systemctl/useradd/chown/python3 … als Mocks
#   - Inner-Script läuft ECHT im Mock-Root (Download + tar + Dateien + Unit + Env)
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
# =============================================================================
set -u

PROJ="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$PROJ/install/himmelsblick.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }

MK=$(mktemp -d /tmp/himmelsblick-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
trap 'if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi' EXIT
HS="$MK/state"
HOSTBIN="$MK/bin-host"
INNERBIN="$MK/bin-inner"
CASES="$MK/cases"
mkdir -p "$HS" "$HOSTBIN" "$INNERBIN" "$CASES" "$MK/etc" "$MK/var/log" "$MK/root" "$MK/tmp" \
         "$MK/opt" "$MK/var/lib" "$MK/home"

CT_IP="10.120.5.42"
PASSED=0
FAILED=0
CUR_NAME=""
CUR_DIR=""

pass() { PASSED=$((PASSED + 1)); echo "  ✔ $CUR_NAME – $1"; }
fail() {
  FAILED=$((FAILED + 1))
  echo "  ✘ $CUR_NAME – $1"
  [[ -n "${2:-}" ]] && echo "      ↳ $2"
}
t() { CUR_NAME="$1"; CUR_DIR=$(mktemp -d "$CASES/case.XXXXXX"); }

# ── Fixture-Tarball aus dem echten Repo bauen (wie codeload) ───────────────
tar -czf "$MK/fixture-src.tar.gz" --owner=0 --group=0 --numeric-owner \
  --exclude='./.git' --exclude='./web/node_modules' --exclude='./harness' \
  --exclude='./.pytest_cache' --exclude='*/__pycache__' --exclude='./web/dist' \
  --transform 's|^\.|HimmelsBlickServer-main|' -C "$PROJ" . 2>/dev/null
if ! tar -tzf "$MK/fixture-src.tar.gz" | grep -q 'HimmelsBlickServer-main/app/main.py'; then
  echo "✘ Fixture-Tarball unvollständig (app/main.py fehlt)"
  exit 1
fi

# ── Assertions ─────────────────────────────────────────────────────────────
assert_exit() {
  local want="$1" got="$2"
  if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"; else fail "exit=$got, erwartet $want"; fi
}
assert_out() {
  if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"
  else fail "Ausgabe enthält NICHT: $1"; fi
}
assert_no_out() {
  if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"
  else pass "Ausgabe enthält nicht: $1"; fi
}
assert_calls() {
  local want="$1" needle="$2" got
  got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
  if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"
  else fail "Calls <$want: $needle (ist $got)"; fi
}
assert_no_calls() {
  local needle="$1" got
  got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
  if [[ "$got" -eq 0 ]]; then pass "Keine Calls: $needle"; else fail "Calls vorhanden (sollte 0): $needle (ist $got)"; fi
}
assert_dir() {
  if [[ -d "$1" ]]; then pass "Ordner: ${1#"$MK"}"; else fail "Ordner fehlt: ${1#"$MK"}"; fi
}
assert_file() {
  if [[ -f "$1" ]]; then pass "Datei: ${1#"$MK"}"; else fail "Datei fehlt: ${1#"$MK"}"; fi
}
assert_no_file() {
  if [[ -e "$1" || -L "$1" ]]; then fail "Datei existiert (sollte nicht): ${1#"$MK"}"; else pass "Datei existiert nicht: ${1#"$MK"}"; fi
}
assert_fcontains() {
  if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält: $2"
  else fail "$(basename "$1") enthält NICHT: $2"; fi
}
assert_fregex() {
  if [[ -f "$1" ]] && /bin/grep -qE -- "$2" "$1"; then pass "$(basename "$1") matcht: $2"
  else fail "$(basename "$1") matcht NICHT: $2"; fi
}
assert_no_fcontains() {
  if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail "$(basename "$1") enthält (sollte nicht): $2"
  else pass "$(basename "$1") enthält nicht: $2"; fi
}

# ── Echte Binaries in die Fakebins verlinken ───────────────────────────────
realbin() {
  local p
  p=$(command -v "$1" 2>/dev/null || true)
  if [[ "$p" == /* ]]; then echo "$p"; else return 1; fi
}
link_real() {
  local dest="$1" b p
  shift
  for b in "$@"; do
    p=$(realbin "$b" || true)
    [[ -n "$p" ]] && ln -sf "$p" "$dest/$b"
  done
}
link_real "$HOSTBIN" bash sh env awk sed grep cut head tail tr od seq cat mv cp rm mkdir chmod \
  dirname basename sort uniq readlink date ls touch stat id hostname sha256sum install wc tar gzip openssl
link_real "$INNERBIN" bash sh env awk sed grep cut head tail tr cat mv cp rm mkdir chmod \
  dirname basename sort uniq ls touch readlink stat openssl wc ln base64 sha256sum install \
  mktemp tar gzip tee seq
ln -sf /usr/bin/test "$INNERBIN/test" 2>/dev/null || true
[[ -x /bin/cat ]] && ln -sf /bin/cat "$INNERBIN/cat"
[[ -x /bin/grep ]] && ln -sf /bin/grep "$INNERBIN/grep"
[[ -x /bin/sed ]] && ln -sf /bin/sed "$INNERBIN/sed"

# ── Mock-Binaries: Host ────────────────────────────────────────────────────
cat >"$MK/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat >"$MK/mock-uname" <<'EOF'
#!/usr/bin/env bash
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-m" ]]; then cat "$HS/host_arch" 2>/dev/null || echo x86_64; else echo Linux; fi
EOF

cat >"$MK/mock-pct" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?HARNESS_STATE fehlt}"
MK="$(dirname "$HS")"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"
id="${2:-}"
[[ $# -gt 0 ]] && shift
[[ $# -gt 0 ]] && shift

rewrite_path() {
  local a="$1"
  a="${a//\/opt\/himmelsblick/@@MK@@/opt/himmelsblick}"
  a="${a//\/var\/lib\/himmelsblick/@@MK@@/var/lib/himmelsblick}"
  a="${a//\/var\/log\//@@MK@@/var/log/}"
  a="${a//\/etc\//@@MK@@/etc/}"
  a="${a//\/tmp\//@@MK@@/tmp/}"
  a="${a//\/root\//@@MK@@/root/}"
  a="${a//@@MK@@/$MK}"
  printf '%s' "$a"
}

case "$cmd" in
  list)
    printf 'VMID       Status     Lock         Name\n'
    /bin/cat "$HS/ct_list" 2>/dev/null || true
    exit 0 ;;
  status)
    f="$HS/ct_${id}.status"
    [[ -f "$f" ]] || exit 2
    echo "status: $(cat "$f")"
    exit 0 ;;
  create)
    if [[ -f "$HS/fail_create" ]]; then echo "mock: create fehlgeschlagen" >&2; exit 255; fi
    tmpl="${1:-}"
    [[ $# -gt 0 ]] && shift
    tmpl_base="${tmpl##*/}"
    if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
      echo "mock: Template $tmpl nicht vorhanden" >&2
      exit 2
    fi
    { echo "TEMPLATE=$tmpl"; echo "ARGS=$*"; } > "$HS/ct_${id}.create"
    hostname="ct-$id"
    prev=""
    for a in "$@"; do
      if [[ "$prev" == "--hostname" ]]; then hostname="$a"; fi
      prev="$a"
    done
    echo "$id running $hostname" >> "$HS/ct_list"
    echo "running" > "$HS/ct_${id}.status"
    echo "$hostname" > "$HS/ct_${id}.hostname"
    exit 0 ;;
  start)
    [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
    echo "running" > "$HS/ct_${id}.status"
    hn=$(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo "ct-$id")
    /bin/sed -i "s|^$id .*|$id running $hn|" "$HS/ct_list" 2>/dev/null || true
    exit 0 ;;
  stop)
    [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
    echo "stopped" > "$HS/ct_${id}.status"
    hn=$(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo "ct-$id")
    /bin/sed -i "s|^$id .*|$id stopped $hn|" "$HS/ct_list" 2>/dev/null || true
    exit 0 ;;
  destroy)
    /bin/sed -i "/^$id /d" "$HS/ct_list" 2>/dev/null || true
    rm -f "$HS/ct_${id}.status" "$HS/ct_${id}.create" "$HS/ct_${id}.hostname"
    exit 0 ;;
  config)
    [[ -f "$HS/ct_${id}.create" ]] || exit 2
    args=$(/bin/sed -n 's/^ARGS=//p' "$HS/ct_${id}.create")
    hn=$(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo "ct-$id")
    get_opt() {
      local key=$1 prev=""
      for a in $args; do
        if [[ "$prev" == "$key" ]]; then printf '%s' "$a"; return; fi
        prev="$a"
      done
    }
    cores=$(get_opt --cores)
    mem=$(get_opt --memory)
    swap=$(get_opt --swap)
    rootfs_arg=$(get_opt --rootfs)
    onboot=$(get_opt --onboot)
    net0=$(get_opt --net0)
    echo "hostname: $hn"
    echo "cores: ${cores:-1}"
    echo "memory: ${mem:-512}"
    echo "swap: ${swap:-0}"
    echo "rootfs: ${rootfs_arg%%:*}:vm-${id}-disk-0,size=${rootfs_arg##*:}G"
    echo "net0: ${net0:-name=eth0,bridge=vmbr0,ip=dhcp}"
    echo "onboot: ${onboot:-0}"
    exit 0 ;;
  push)
    src="${1:-}"
    dst="${2:-}"
    dst2=$(rewrite_path "$dst")
    mkdir -p "$(dirname "$dst2")"
    /bin/sed -e "s|/opt/himmelsblick|@@MK@@/opt/himmelsblick|g" \
      -e "s|/var/lib/himmelsblick|@@MK@@/var/lib/himmelsblick|g" \
      -e "s|/var/log/|@@MK@@/var/log/|g" \
      -e "s|/etc/|@@MK@@/etc/|g" \
      -e "s|/tmp/|@@MK@@/tmp/|g" \
      -e "s|/root/|@@MK@@/root/|g" \
      -e "s|@@MK@@|$MK|g" "$src" > "$dst2"
    exit 0 ;;
  exec)
    if [[ "${1:-}" == "--" ]]; then shift; fi
    if [[ "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
      echo "mock: CT $id läuft nicht" >&2
      exit 255
    fi
    INNERBIN="$MK/bin-inner"
    envs=()
    if [[ "${1:-}" == "env" ]]; then
      shift
      while [[ $# -gt 0 && "$1" == *=* ]]; do
        envs+=("$1")
        shift
      done
    fi
    newargs=()
    for a in "$@"; do newargs+=("$(rewrite_path "$a")"); done
    newenvs=()
    for a in ${envs[@]+"${envs[@]}"}; do
      key="${a%%=*}"
      val="${a#*=}"
      newenvs+=("${key}=$(rewrite_path "$val")")
    done
    exec env -i PATH="$INNERBIN" HARNESS_STATE="$HS" MKROOT="$MK" \
      HOME=/root TERM=dumb LANG=C.UTF-8 \
      ${newenvs[@]+"${newenvs[@]}"} "${newargs[@]}" ;;
  enter | rollback | clone | resume | suspend | reboot | snapshot | delvolume | mount | resize | move | reindex | set)
    exit 0 ;;
  *)
    echo "mock-pct: unbekannter Befehl $cmd" >&2
    exit 1 ;;
esac
EOF

cat >"$MK/mock-pveam" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
sub="${1:-}"
shift || true
case "$sub" in
  available)
    if [[ -f "$HS/only13" ]]; then
      echo "system          debian-13-standard_13.2-1_amd64.tar.zst  123456789"
      echo "system          debian-13-standard_13.2-1_arm64.tar.zst  123456789"
    else
      echo "system          debian-13-standard_13.2-1_amd64.tar.zst  123456789"
      echo "system          debian-13-standard_13.2-1_arm64.tar.zst  123456789"
      echo "system          debian-12-standard_12.7-1_amd64.tar.zst  123456789"
      echo "system          debian-12-standard_12.7-1_arm64.tar.zst  123456789"
    fi
    exit 0 ;;
  download)
    tpl="${2:-}"
    mkdir -p "$HS/templates"
    touch "$HS/templates/$(basename "$tpl")"
    exit 0 ;;
  list)
    for f in "$HS"/templates/*; do
      [[ -e "$f" ]] && echo "local:vztmpl/$(basename "$f") 100.00MB"
    done
    exit 0 ;;
  update) exit 0 ;;
esac
exit 0
EOF

cat >"$MK/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
if [[ "${1:-}" == "status" ]]; then
  printf 'Name             Type     Status           Total            Used       Available        %%\n'
  /bin/cat "$HS/storages" 2>/dev/null || true
fi
exit 0
EOF

cat >"$MK/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
if [[ "${1:-}" == "get" && "${2:-}" == "/cluster/nextid" ]]; then
  cat "$HS/nextid" 2>/dev/null || echo 200
fi
exit 0
EOF

cat >"$MK/mock-qm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "qm $*" >> "$HS/calls.log"
if [[ "${1:-}" == "status" && -n "${2:-}" && -f "$HS/vm_$2" ]]; then
  echo "status: running"
  exit 0
fi
exit 2
EOF

cat >"$MK/mock-curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "curl $*" >> "$HS/calls.log"
out=""
wfmt=""
url=""
fail=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) out="${2:-}"; shift 2 ;;
    -w) wfmt="${2:-}"; shift 2 ;;
    --max-time | --retry | --connect-timeout | --retry-delay) shift 2 ;;
    -*)
      [[ "$1" == *f* ]] && fail=1
      shift ;;
    *)
      url="$1"
      shift ;;
  esac
done

if [[ "$url" == *codeload.github.com* ]]; then
  if [[ -n "$out" && "$out" != "/dev/null" ]]; then
    mkdir -p "$(dirname "$out")"
    cp "$MK/fixture-src.tar.gz" "$out"
  fi
  exit 0
fi

if [[ "$url" == *"/health"* ]]; then
  if [[ -n "${MKROOT:-}" ]]; then failflag="$HS/fail_health"; else failflag="$HS/fail_host_health"; fi
  if [[ -f "$failflag" ]]; then
    [[ -n "$wfmt" ]] && printf '000'
    exit 7
  fi
  if [[ -n "$wfmt" ]]; then
    if [[ "$wfmt" == *http_code* ]]; then printf '200'; else printf '%s' "$wfmt"; fi
  fi
  exit 0
fi

if [[ "$url" == *nodesource.com* ]]; then
  [[ -n "$out" ]] && printf '#!/bin/bash\nexit 0\n' > "$out"
  exit 0
fi
exit 0
EOF

# ── Mock-Binaries: Container-Inneres ────────────────────────────────────────
cat >"$MK/mock-apt-get" <<'EOF'
#!/usr/bin/env bash
HS="${HARNESS_STATE:?}"
echo "apt-get $*" >> "$HS/calls.log"
exit 0
EOF

cat >"$MK/mock-systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "systemctl $*" >> "$HS/calls.log"
cmd="${1:-}"
shift || true
case "$cmd" in
  daemon-reload) exit 0 ;;
  enable)
    if [[ ! -f "$MK/etc/systemd/system/himmelsblick.service" ]]; then
      echo "mock: himmelsblick.service fehlt" >&2
      exit 1
    fi
    touch "$HS/service_enabled"
    exit 0 ;;
  restart)
    if [[ -f "$HS/fail_service" ]]; then echo "mock: restart fehlgeschlagen" >&2; exit 1; fi
    touch "$HS/service_active"
    exit 0 ;;
  is-active)
    quiet=0
    [[ "${1:-}" == "--quiet" ]] && quiet=1
    if [[ -f "$HS/service_active" ]]; then
      [[ $quiet -eq 0 ]] && echo active
      exit 0
    fi
    [[ $quiet -eq 0 ]] && echo inactive
    exit 3 ;;
  status)
    echo "● himmelsblick.service - HimmelsBlick (mock)"
    echo "   Active: active (running)"
    exit 0 ;;
esac
exit 0
EOF

cat >"$MK/mock-journalctl" <<'EOF'
#!/usr/bin/env bash
echo "Mar 17 03:00:00 himmelsblick mock-journal: testeintrag"
exit 0
EOF

cat >"$MK/mock-id" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-u" && -n "${2:-}" ]]; then
  if [[ -f "$HS/users/$2" ]]; then echo 999; exit 0; fi
  exit 1
fi
echo 0
exit 0
EOF

cat >"$MK/mock-useradd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "useradd $*" >> "$HS/calls.log"
mkdir -p "$HS/users"
last="${!#}"
touch "$HS/users/$last"
exit 0
EOF

cat >"$MK/mock-chown" <<'EOF'
#!/usr/bin/env bash
HS="${HARNESS_STATE:?}"
echo "chown $*" >> "$HS/calls.log"
exit 0
EOF

cat >"$MK/mock-timedatectl" <<'EOF'
#!/usr/bin/env bash
HS="${HARNESS_STATE:?}"
echo "timedatectl $*" >> "$HS/calls.log"
exit 0
EOF

cat >"$MK/mock-ip" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "ip $*" >> "$HS/calls.log"
if [[ "$*" == *"addr"* ]]; then
  ip=$(cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42)
  echo "2: eth0    inet ${ip}/24 brd 10.120.5.255 scope global eth0"
fi
exit 0
EOF

cat >"$MK/mock-getent" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ -f "$HS/fail_dns" ]]; then exit 2; fi
if [[ "${1:-}" == "hosts" ]]; then echo "140.82.121.4 ${2:-github.com}"; exit 0; fi
exit 2
EOF

cat >"$MK/mock-python3" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "python3 $*" >> "$HS/calls.log"
if [[ "${1:-}" == "-m" && "${2:-}" == "venv" && -n "${3:-}" ]]; then
  mkdir -p "$3/bin"
  cat > "$3/bin/python" <<'STUB'
#!/bin/sh
echo "venv-python $*" >> "${HARNESS_STATE:-/dev/null}/calls.log"
exit 0
STUB
  cat > "$3/bin/pip" <<'STUB'
#!/bin/sh
echo "venv-pip $*" >> "${HARNESS_STATE:-/dev/null}/calls.log"
exit 0
STUB
  chmod +x "$3/bin/python" "$3/bin/pip"
fi
exit 0
EOF

cat >"$MK/mock-npm" <<'EOF'
#!/usr/bin/env bash
HS="${HARNESS_STATE:?}"
echo "npm $*" >> "$HS/calls.log"
exit 0
EOF

cat >"$MK/mock-node" <<'EOF'
#!/usr/bin/env bash
echo "v22.0.0"
EOF

chmod +x "$MK"/mock-* 2>/dev/null

# ── Zustand ────────────────────────────────────────────────────────────────
reset_state() {
  rm -rf "$HS" "${MK:?}/etc" "${MK:?}/var" "${MK:?}/opt" "${MK:?}/root" "${MK:?}/tmp"
  mkdir -p "$HS/templates" "$HS/users" \
    "$MK/etc/systemd/system" "$MK/etc/himmelsblick" \
    "$MK/var/log" "$MK/var/lib" "$MK/root" "$MK/tmp" "$MK/opt"
  : > "$HS/calls.log"
  : > "$HS/ct_list"
  echo "200" > "$HS/nextid"
  echo "x86_64" > "$HS/host_arch"
  echo "$CT_IP" > "$HS/ct_ip"
  cat > "$HS/storages" <<'EOF'
local            dir      active   71126168   28403180   39064236   39.93%
local-lvm        lvmthin  active  165195776   50619260  114576516   30.64%
EOF
}

# Host-Mocks
for m in pct pveam pvesm pvesh qm curl sleep uname; do
  ln -sf "$MK/mock-$m" "$HOSTBIN/$m"
done
# Inner-Mocks
for m in apt-get systemctl journalctl id useradd chown timedatectl ip getent curl \
  python3 npm node sleep; do
  ln -sf "$MK/mock-$m" "$INNERBIN/$m"
done

seed_ct() { # <id> [port]
  local id="$1" port="${2:-8784}"
  reset_state
  echo "$id running himmelsblick" >> "$HS/ct_list"
  echo "running" > "$HS/ct_$id.status"
  echo "himmelsblick" > "$HS/ct_$id.hostname"
  cat > "$HS/ct_$id.create" <<EOF
TEMPLATE=local:vztmpl/debian-12-standard_12.7-1_amd64.tar.zst
ARGS=--hostname himmelsblick --cores 2 --memory 2048 --swap 1024 --rootfs local-lvm:16 --net0 name=eth0,bridge=vmbr0,ip=dhcp --unprivileged 1 --features nesting=1,keyctl=1 --onboot 1 --start 1
EOF
  mkdir -p "$MK/opt/himmelsblick/app" "$MK/var/lib/himmelsblick" "$MK/etc/himmelsblick"
  echo '{"alt":"config"}' > "$MK/var/lib/himmelsblick/config.json"
  cat > "$MK/etc/himmelsblick/himmelsblick.env" <<EOF
HIMMELSBLICK_PORT=$port
HIMMELSBLICK_DATA=/var/lib/himmelsblick
EOF
  touch "$HS/service_active" "$HS/service_enabled" "$HS/users/himmelsblick"
  touch "$HS/templates/debian-12-standard_12.7-1_amd64.tar.zst"
}

# ── Runner ─────────────────────────────────────────────────────────────────
run_installer() {
  (
    unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      bash "$SCRIPT" "$@" > "$CUR_DIR/out.log" 2>&1 </dev/null
  )
  echo $?
}
run_installer_bash_c() {
  (
    unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      bash -c "$(cat "$SCRIPT")" "$@" > "$CUR_DIR/out.log" 2>&1 </dev/null
  )
  echo $?
}

echo "════════════════════════════════════════════════════════════"
echo " 🧪 HimmelsBlickServer Harness – $(date +%H:%M:%S)"
echo "════════════════════════════════════════════════════════════"

# ════════════════ A. Argumente & Validierung ════════════════
t "--help"
reset_state
ec=$(run_installer --help)
assert_exit 0 "$ec"
assert_out "HimmelsBlick – Proxmox-Installer"
assert_out "--update"
assert_out "--uninstall"
assert_out "--status"
assert_out "--ip"
assert_out "--port"

t "bash -c Muster: Option landet in \$0"
reset_state
ec=$(run_installer_bash_c --help)
assert_exit 0 "$ec"
assert_out "--uninstall"

t "Unbekannte Option"
reset_state
ec=$(run_installer --schnulli)
assert_exit 1 "$ec"
assert_out "Unbekannte Option: --schnulli"

t "Ungültiger Port"
reset_state
ec=$(run_installer --port 70000)
assert_exit 1 "$ec"
assert_out "Ungültiger Port"

t "Ungültige IP / Gateway / Hostname"
reset_state
ec=$(run_installer --ip 999.1.1.1/24)
assert_exit 1 "$ec"
assert_out "Ungültige --ip"
ec=$(run_installer --gateway 999.1.1.1)
assert_exit 1 "$ec"
assert_out "Ungültiges --gateway"
ec=$(run_installer --hostname "Bad_Name")
assert_exit 1 "$ec"
assert_out "Ungültiger Hostname"
ec=$(run_installer --cores 0)
assert_exit 1 "$ec"
assert_out "Werte zu klein"
ec=$(run_installer --id abc)
assert_exit 1 "$ec"
assert_out "CT-ID muss numerisch"

# ════════════════ B. Install happy path ════════════════
t "Install (Defaults, DHCP, Thin-Pool)"
reset_state
ec=$(run_installer)
assert_exit 0 "$ec"
assert_out "Nächste freie CT-ID: 200"
assert_out "Storage automatisch gewählt: local-lvm (Thin-Pool,"
assert_out "Template: local:vztmpl/debian-12-standard_12.7-1_amd64.tar.zst"
assert_out "Container-IP: 10.120.5.42"
assert_out "App-Installation im Container abgeschlossen"
assert_out "Service himmelsblick läuft"
assert_out "API antwortet im Container (HTTP 200 auf /health)"
assert_out "Web-UI vorhanden"
assert_out "Startet automatisch beim Host-Boot (onboot: 1)."
assert_out "Vom Host erreichbar: http://10.120.5.42:8784 (HTTP 200)"
assert_out "IP per DHCP"
assert_out "Aktuelle URL jederzeit"
assert_out "Web-UI:     http://10.120.5.42:8784"
assert_out "pct enter 200"
assert_calls 1 "pct create 200"
assert_calls 1 "pct push 200"
assert_calls 1 "python3 -m venv"
assert_file "$HS/ct_200.create"
assert_fcontains "$HS/ct_200.create" "--hostname himmelsblick"
assert_fcontains "$HS/ct_200.create" "--cores 2"
assert_fcontains "$HS/ct_200.create" "--memory 2048"
assert_fcontains "$HS/ct_200.create" "--swap 1024"
assert_fcontains "$HS/ct_200.create" "--rootfs local-lvm:16"
assert_fcontains "$HS/ct_200.create" "--unprivileged 1"
assert_fcontains "$HS/ct_200.create" "--features nesting=1,keyctl=1"
assert_fcontains "$HS/ct_200.create" "--onboot 1"
assert_fcontains "$HS/ct_200.create" "--start 1"
assert_fcontains "$HS/ct_200.create" "ip=dhcp"
assert_fregex "$HS/ct_200.create" "--password [A-Za-z0-9]+"
assert_file "$MK/opt/himmelsblick/app/main.py"
assert_file "$MK/opt/himmelsblick/app/requirements.txt"
assert_file "$MK/opt/himmelsblick/app/static/index.html"
assert_file "$MK/opt/himmelsblick/web/package.json"
assert_file "$MK/opt/himmelsblick/.venv/bin/python"
assert_file "$MK/etc/himmelsblick/himmelsblick.env"
assert_fcontains "$MK/etc/himmelsblick/himmelsblick.env" "HIMMELSBLICK_PORT=8784"
assert_fregex "$MK/etc/himmelsblick/himmelsblick.env" "HIMMELSBLICK_DATA=.*/var/lib/himmelsblick"
assert_file "$MK/etc/systemd/system/himmelsblick.service"
assert_no_fcontains "$MK/etc/systemd/system/himmelsblick.service" "__APP_DIR__"
assert_fcontains "$MK/etc/systemd/system/himmelsblick.service" "EnvironmentFile=/etc/himmelsblick/himmelsblick.env"
assert_fcontains "$MK/etc/systemd/system/himmelsblick.service" "uvicorn app.main:app --host 0.0.0.0 --port \${HIMMELSBLICK_PORT}"
assert_fcontains "$MK/etc/systemd/system/himmelsblick.service" "User=himmelsblick"
assert_file "$MK/etc/resolv.conf"
assert_fcontains "$MK/etc/resolv.conf" "nameserver 1.1.1.1"
assert_file "$MK/etc/dhcp/dhclient-enter-hooks.d/no-dns"
assert_dir "$MK/var/lib/himmelsblick"
assert_file "$HS/service_enabled"
assert_file "$HS/service_active"
assert_file "$HS/users/himmelsblick"
assert_fcontains "$HS/ct_200.status" "running"
assert_no_file "$MK/opt/himmelsblick/web/node_modules"

# ════════════════ C. Optionen & statische IP ════════════════
t "Install mit Optionen (statische IP, custom Port/Ressourcen)"
reset_state
ec=$(run_installer --id 215 --hostname himmelstor --ip 192.168.178.60/24 --gateway 192.168.178.1 \
  --cores 4 --memory 4096 --rootfs 24 --port 8790 --storage local)
assert_exit 0 "$ec"
assert_out "Storage: local (aus --storage)"
assert_out "Web-UI:     http://10.120.5.42:8790"
assert_no_out "IP per DHCP"
assert_file "$HS/ct_215.create"
assert_fcontains "$HS/ct_215.create" "--hostname himmelstor"
assert_fcontains "$HS/ct_215.create" "--cores 4"
assert_fcontains "$HS/ct_215.create" "--memory 4096"
assert_fcontains "$HS/ct_215.create" "--rootfs local:24"
assert_fcontains "$HS/ct_215.create" "ip=192.168.178.60/24,gw=192.168.178.1"
assert_fcontains "$MK/etc/himmelsblick/himmelsblick.env" "HIMMELSBLICK_PORT=8790"
assert_calls 1 "http://10.120.5.42:8790/health"

t "Install: belegte CT-ID"
reset_state
echo running > "$HS/ct_215.status"
ec=$(run_installer --id 215)
assert_exit 1 "$ec"
assert_out "bereits belegt"

t "Install: belegte VM-ID"
reset_state
touch "$HS/vm_216"
ec=$(run_installer --id 216)
assert_exit 1 "$ec"
assert_out "bereits belegt"

t "Install: bestehender Container mit gleichem Hostnamen"
reset_state
seed_ct 200
ec=$(run_installer)
assert_exit 1 "$ec"
assert_out "existiert bereits"
assert_out "--update --id 200"
assert_no_calls "pct create"

t "Install: Template nur Debian 13 verfügbar"
reset_state
touch "$HS/only13"
ec=$(run_installer)
assert_exit 0 "$ec"
assert_out "Template: local:vztmpl/debian-13-standard_13.2-1_amd64.tar.zst"

t "Install: kein Thin-Pool → dir-Fallback mit Warnung"
reset_state
cat > "$HS/storages" <<'EOF'
local            dir      active   71126168   28403180   39064236   39.93%
EOF
ec=$(run_installer)
assert_exit 0 "$ec"
assert_out "Kein Thin-Pool mit 16 GB frei – nutze 'local' (dir, 37.3 GB frei)"
assert_fcontains "$HS/ct_200.create" "--rootfs local:16"

t "Install: Thin-Pool zu klein (wie ProxSmartHome) → local statt Overcommit"
reset_state
cat > "$HS/storages" <<'EOF'
local            dir      active   71126168   28403180   39064236   39.93%
local-lvm        lvmthin  active  165195776  156192606    9003169   94.55%
EOF
ec=$(run_installer)
assert_exit 0 "$ec"
assert_out "Kein Thin-Pool mit 16 GB frei – nutze 'local' (dir, 37.3 GB frei)"
assert_fcontains "$HS/ct_200.create" "--rootfs local:16"
assert_no_out "Storage automatisch gewählt: local-lvm"

t "Install: kein Storage hat genug Platz → Abbruch mit Hinweis"
reset_state
cat > "$HS/storages" <<'EOF'
local            dir      active   71126168   28403180    5000000   90.00%
local-lvm        lvmthin  active  165195776  156192606    9003169   94.55%
EOF
ec=$(run_installer)
assert_exit 1 "$ec"
assert_out "Kein Storage hat 16 GB frei"
assert_out "größter: local-lvm mit 8.6 GB"
assert_no_calls "pct create"

t "Install: --storage mit zu wenig Platz → Warnung, aber kein Abbruch"
reset_state
cat > "$HS/storages" <<'EOF'
local            dir      active   71126168   28403180   39064236   39.93%
local-lvm        lvmthin  active  165195776  156192606    9003169   94.55%
EOF
ec=$(run_installer --storage local-lvm)
assert_exit 0 "$ec"
assert_out "Overcommit möglich"
assert_fcontains "$HS/ct_200.create" "--rootfs local-lvm:16"

t "Install: SSH-Key wird hinterlegt"
reset_state
echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItest phil@test" > "$MK/testkey.pub"
ec=$(run_installer --sshkey "$MK/testkey.pub" --id 201)
assert_exit 0 "$ec"
assert_file "$MK/root/.ssh/authorized_keys"
assert_fcontains "$MK/root/.ssh/authorized_keys" "phil@test"
assert_out "SSH-Key für root im Container hinterlegt"

t "Install: Host nicht erreichbar → nur Warnung"
reset_state
touch "$HS/fail_host_health"
ec=$(run_installer)
assert_exit 0 "$ec"
assert_out "vom Proxmox-Host aber HTTP 000"
assert_out "Web-UI:     http://10.120.5.42:8784"

# ════════════════ D. Update / Status ════════════════
t "Update (per --id) behält Daten"
seed_ct 200
ec=$(run_installer --update --id 200)
assert_exit 0 "$ec"
assert_out "Aktualisiere HimmelsBlick"
assert_out "App-Installation im Container abgeschlossen"
assert_out "Update abgeschlossen."
assert_out "Web-UI:     http://10.120.5.42:8784"
assert_file "$MK/var/lib/himmelsblick/config.json"
assert_calls 1 "pct push 200"
assert_calls 1 "pct exec 200"

t "Update (Hostname-Suche) mit abweichendem Port"
seed_ct 205 8795
ec=$(run_installer --update)
assert_exit 0 "$ec"
assert_out "Port 8795"
assert_out "Web-UI:     http://10.120.5.42:8795"
assert_fcontains "$MK/etc/himmelsblick/himmelsblick.env" "HIMMELSBLICK_PORT=8795"

t "Update: Container gestoppt → wird gestartet"
seed_ct 207
echo stopped > "$HS/ct_207.status"
sed -i 's/^207 .*/207 stopped himmelsblick/' "$HS/ct_list"
ec=$(run_installer --update --id 207)
assert_exit 0 "$ec"
assert_out "Starte Container 207"
assert_calls 1 "pct start 207"
assert_fcontains "$HS/ct_207.status" "running"

t "Update: kein Container gefunden"
reset_state
ec=$(run_installer --update --id 299)
assert_exit 1 "$ec"
assert_out "Kein Container gefunden"

t "Status"
seed_ct 200
ec=$(run_installer --status --id 200)
assert_exit 0 "$ec"
assert_out "Status HimmelsBlick (CT 200)"
assert_out "Service : active"
assert_out "Web-UI  : http://10.120.5.42:8784"
assert_out "Health HTTP 200"
assert_fcontains "$HS/ct_200.create" "himmelsblick"

t "Status: onboot 0 warnt vor fehlendem Autostart"
seed_ct 200
sed -i 's/--onboot 1/--onboot 0/' "$HS/ct_200.create"
ec=$(run_installer --status --id 200)
assert_exit 0 "$ec"
assert_out "onboot ist deaktiviert"
assert_out "pct set 200 --onboot 1"

# ════════════════ E. Deinstallation ════════════════
t "Uninstall ohne --yes bricht ab (kein TTY)"
seed_ct 200
ec=$(run_installer --uninstall --id 200)
assert_exit 1 "$ec"
assert_out "Abgebrochen"
assert_file "$HS/ct_200.status"
assert_no_calls "pct destroy"

t "Uninstall mit --yes löscht Container"
seed_ct 200
ec=$(run_installer --uninstall --id 200 --yes)
assert_exit 0 "$ec"
assert_out "wurde gestoppt und gelöscht"
assert_no_file "$HS/ct_200.status"
assert_calls 1 "pct stop 200"
assert_calls 1 "pct destroy 200 --purge"

t "Uninstall: unbekannter Container"
reset_state
ec=$(run_installer --uninstall --id 299 --yes)
assert_exit 1 "$ec"
assert_out "Kein Container gefunden"

# ════════════════ F. Fehlerketten ════════════════
t "Fehlerkette: pct create schlägt fehl"
reset_state
touch "$HS/fail_create"
ec=$(run_installer --id 220)
assert_exit 1 "$ec"
assert_out "FEHLER"
assert_out "Phase     : Container-Erstellung"
assert_out "CTID      : 220"
assert_no_out "ist bereit!"
assert_out "Voller Trace: Skript mit --debug erneut starten."

t "Fehlerkette: Inner-Healthcheck schlägt fehl"
reset_state
touch "$HS/fail_health"
ec=$(run_installer --id 221)
assert_exit 1 "$ec"
assert_out "HimmelsBlick antwortet nicht"
assert_out "Phase     : App-Installation"
assert_out "Diagnose Container 221"
assert_out "mock-journal: testeintrag"
assert_out "Letzte Logs:"

t "Fehlerkette: Service-Restart schlägt fehl"
reset_state
touch "$HS/fail_service"
ec=$(run_installer --id 222)
assert_exit 1 "$ec"
assert_out "FEHLER"
assert_out "Phase     : App-Installation"

t "Fehlerkette: kein DNS im Container"
reset_state
touch "$HS/fail_dns"
ec=$(run_installer --id 223)
assert_exit 1 "$ec"
assert_out "Kein DNS im Container"

echo
echo "════════════════════════════════════════════════════════════"
echo " Ergebnis: $PASSED bestanden, $FAILED fehlgeschlagen"
echo "════════════════════════════════════════════════════════════"
[[ "$FAILED" -eq 0 ]]
