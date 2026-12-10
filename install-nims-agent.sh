#!/usr/bin/env bash
# Pasang agent HetrixTools yang mengirim ke NIMS (self-hosted ingest).
#
# Pakai (satu perintah, tanpa menyimpan file):
#   curl -fsSL https://raw.githubusercontent.com/triharta/Hetrixagent/main/install-nims-agent.sh \
#     | sudo bash -s -- <TOKEN> [SID]
#
# Atau dari file lokal:
#   sudo bash install-nims-agent.sh <TOKEN> [SID]
#
# TOKEN = HETRIX_INGEST_TOKEN di server/.env. Bisa juga lewat env:
#   sudo HETRIX_INGEST_TOKEN=xxx bash install-nims-agent.sh
set -euo pipefail

# Argumen pertama boleh token saja, atau URL ingest lengkap (kompatibel lama).
ARG1="${1:-${HETRIX_INGEST_TOKEN:-}}"
SID="${2:-$(hostname -s 2>/dev/null || echo server)}"
BRANCH="${BRANCH:-master}"
ETC_DIR="${ETC_DIR:-/etc/hetrixtools}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
# Sumber file: repo agent yang sudah diedit (default), fallback ke repo resmi.
SELF_REPO="${SELF_REPO:-https://raw.githubusercontent.com/triharta/Hetrixagent/main}"
RAW="https://raw.githubusercontent.com/hetrixtools/agent/${BRANCH}"
AGENT_URL="${AGENT_URL:-$SELF_REPO/hetrixtools_agent.sh}"
CFG_URL="${CFG_URL:-$SELF_REPO/hetrixtools.cfg}"
# Ganti kalau NIMS pindah domain.
BASE_URL="${BASE_URL:-https://ops.projektobi.my.id}"

if [ -z "$ARG1" ]; then
	echo "ERROR: token ingest wajib diisi." >&2
	echo "Contoh: curl -fsSL <url-installer> | sudo bash -s -- <TOKEN> [SID]" >&2
	exit 1
fi
case "$ARG1" in
	http://*|https://*) ENDPOINT="$ARG1" ;;
	*) ENDPOINT="${BASE_URL%/}/api/hetrix/ingest/$ARG1" ;;
esac
if [ "$(id -u)" -ne 0 ]; then
	echo "ERROR: jalankan sebagai root (sudo)." >&2
	exit 1
fi
for bin in wget gzip base64; do
	command -v "$bin" >/dev/null 2>&1 || { echo "ERROR: '$bin' tidak ada. Pasang dulu." >&2; exit 1; }
done

echo "[1/6] Unduh agent..."
mkdir -p "$ETC_DIR"
wget -qO "$ETC_DIR/hetrixtools_agent.sh" "$AGENT_URL"
wget -qO "$ETC_DIR/hetrixtools.cfg" "$CFG_URL"

echo "[2/6] Patch endpoint di skrip agent..."
# Agent resmi menulis URL tujuan langsung di dua baris wget (tanpa variabel
# Endpoint), jadi skripnya harus ditambal. Tanpa ini data tetap terkirim ke
# sm.hetrixtools.net walaupun cfg berisi Endpoint.
AGENT="$ETC_DIR/hetrixtools_agent.sh"
if grep -qF "$ENDPOINT" "$AGENT"; then
	echo "      agent sudah menunjuk ke endpoint ini, tidak perlu patch."
elif grep -q 'sm\.hetrixtools\.net' "$AGENT"; then
	sed -i "s|https://sm\.hetrixtools\.net/v2/|$ENDPOINT|g" "$AGENT"
	grep -qF "$ENDPOINT" "$AGENT" || { echo "ERROR: patch endpoint gagal." >&2; exit 1; }
	echo "      endpoint ditambal."
else
	echo "ERROR: tidak menemukan URL kirim di $AGENT." >&2
	echo "       Set AGENT_URL ke agent yang sudah diedit, atau periksa format agent." >&2
	exit 1
fi

echo "[3/6] Tulis konfigurasi..."
if grep -q '^SID=' "$ETC_DIR/hetrixtools.cfg"; then
	sed -i "s|^SID=.*|SID=\"$SID\"|" "$ETC_DIR/hetrixtools.cfg"
else
	printf 'SID="%s"\n' "$SID" >>"$ETC_DIR/hetrixtools.cfg"
fi
# Endpoint di cfg tidak dibaca agent resmi, tapi diisi supaya jelas saat dibaca manual.
if grep -q '^Endpoint=' "$ETC_DIR/hetrixtools.cfg"; then
	sed -i "s|^Endpoint=.*|Endpoint=\"$ENDPOINT\"|" "$ETC_DIR/hetrixtools.cfg"
fi
# Sertifikat hanya diverifikasi untuk HTTPS.
case "$ENDPOINT" in
	https://*) sed -i 's/^SecuredConnection=.*/SecuredConnection=1/' "$ETC_DIR/hetrixtools.cfg" ;;
	*) sed -i 's/^SecuredConnection=.*/SecuredConnection=0/' "$ETC_DIR/hetrixtools.cfg" ;;
esac
chmod 700 "$ETC_DIR" "$ETC_DIR/hetrixtools_agent.sh"
chmod 600 "$ETC_DIR/hetrixtools.cfg"

echo "[4/6] Uji kirim sekali..."
if ! bash "$ETC_DIR/hetrixtools_agent.sh"; then
	echo "ERROR: agent gagal jalan. Cek: bash -x $ETC_DIR/hetrixtools_agent.sh" >&2
	exit 1
fi
# wget treats 401 as an auth failure and hides the body, so prefer curl here.
if command -v curl >/dev/null 2>&1; then
	RESPONSE=$(curl -sS --max-time 20 --data-binary "@$ETC_DIR/hetrixtools_agent.log" "$ENDPOINT" 2>/dev/null || true)
else
	RESPONSE=$(wget -qO- --post-file="$ETC_DIR/hetrixtools_agent.log" "$ENDPOINT" 2>/dev/null || true)
fi
case "$RESPONSE" in
	*'"success":true'*) echo "      OK: $RESPONSE" ;;
	*) echo "ERROR: endpoint menolak. Respons: ${RESPONSE:-<kosong>}" >&2
	   echo "       401 = token salah, 400 = SID kosong, 503 = token belum di-set di server." >&2
	   exit 1 ;;
esac

echo "[5/6] Pasang systemd timer (tiap menit)..."
if ! command -v systemctl >/dev/null 2>&1; then
	echo "      systemctl tidak ada; pakai cron manual:" >&2
	echo "      echo '* * * * * root bash $ETC_DIR/hetrixtools_agent.sh >> $ETC_DIR/hetrixtools_cron.log 2>&1' >/etc/cron.d/hetrixtools" >&2
	exit 0
fi
cat >"$SYSTEMD_DIR/hetrixtools_agent.service" <<EOF
[Unit]
Description=HetrixTools Server Monitoring Agent (NIMS)

[Service]
Type=oneshot
ExecStart=/bin/bash $ETC_DIR/hetrixtools_agent.sh
EOF
cat >"$SYSTEMD_DIR/hetrixtools_agent.timer" <<EOF
[Unit]
Description=Jalankan agent HetrixTools tiap menit

[Timer]
OnCalendar=*:0/1
AccuracySec=1s
Persistent=false
Unit=hetrixtools_agent.service

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable hetrixtools_agent.timer >/dev/null 2>&1
systemctl restart hetrixtools_agent.timer
if ! systemctl is-active --quiet hetrixtools_agent.timer; then
	echo "ERROR: timer gagal aktif. Cek: systemctl status hetrixtools_agent.timer" >&2
	exit 1
fi

echo "[6/6] Selesai."
echo "  SID      : $SID"
echo "  Endpoint : $ENDPOINT"
echo
systemctl list-timers hetrixtools_agent.timer --no-pager || true
echo
echo "  Log      : journalctl -u hetrixtools_agent.service -n 20 --no-pager"
