#!/usr/bin/env bash
# Copot agent HetrixTools (NIMS self-hosted ingest) dari server ini.
#
# Pakai (satu perintah):
#   curl -fsSL https://raw.githubusercontent.com/triharta/Hetrixagent/main/uninstall-nims-agent.sh | sudo bash
#   curl -fsSL https://raw.githubusercontent.com/triharta/Hetrixagent/main/uninstall-nims-agent.sh | sudo bash -s -- --keep-config
set -euo pipefail

ETC_DIR="${ETC_DIR:-/etc/hetrixtools}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
CRON_FILE="${CRON_FILE:-/etc/cron.d/hetrixtools}"
KEEP_CONFIG=0

for arg in "$@"; do
	case "$arg" in
		--keep-config) KEEP_CONFIG=1 ;;
		-h|--help)
			sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'
			exit 0
			;;
		*) echo "ERROR: argumen tidak dikenal: $arg" >&2; exit 1 ;;
	esac
done

if [ "$(id -u)" -ne 0 ]; then
	echo "ERROR: jalankan sebagai root (sudo)." >&2
	exit 1
fi

echo "[1/4] Hentikan systemd timer..."
if command -v systemctl >/dev/null 2>&1; then
	systemctl disable --now hetrixtools_agent.timer >/dev/null 2>&1 || true
	systemctl stop hetrixtools_agent.service >/dev/null 2>&1 || true
	systemctl disable --now hetrixtools_update.timer >/dev/null 2>&1 || true
	systemctl stop hetrixtools_update.service >/dev/null 2>&1 || true
	rm -f "$SYSTEMD_DIR/hetrixtools_agent.timer" "$SYSTEMD_DIR/hetrixtools_agent.service"
	rm -f "$SYSTEMD_DIR/hetrixtools_update.timer" "$SYSTEMD_DIR/hetrixtools_update.service"
	systemctl daemon-reload >/dev/null 2>&1 || true
	systemctl reset-failed hetrixtools_agent.service >/dev/null 2>&1 || true
	systemctl reset-failed hetrixtools_update.service >/dev/null 2>&1 || true
	echo "      unit dihapus."
else
	echo "      systemctl tidak ada, dilewati."
fi

echo "[2/4] Hapus cron..."
if [ -f "$CRON_FILE" ]; then
	rm -f "$CRON_FILE"
	echo "      $CRON_FILE dihapus."
else
	echo "      tidak ada cron."
fi
# Sisa entri dari installer resmi (crontab user), kalau pernah dipakai.
for u in root hetrixtools; do
	if crontab -u "$u" -l >/dev/null 2>&1; then
		crontab -u "$u" -l 2>/dev/null | grep -v 'hetrixtools_agent.sh' | crontab -u "$u" - 2>/dev/null || true
	fi
done

echo "[3/4] Hentikan proses agent yang masih jalan..."
# Cocokkan path lengkap dan lewati shell ini + induknya, supaya pgrep tidak
# membunuh proses yang menjalankan uninstaller.
for pid in $(pgrep -f "$ETC_DIR/hetrixtools_agent\.sh" 2>/dev/null || true); do
	[ "$pid" = "$$" ] && continue
	[ "$pid" = "$PPID" ] && continue
	kill "$pid" 2>/dev/null || true
done

echo "[4/4] Hapus file agent..."
if [ "$KEEP_CONFIG" -eq 1 ]; then
	rm -f "$ETC_DIR/hetrixtools_agent.sh" "$ETC_DIR/hetrixtools_agent.log" "$ETC_DIR/debug.log" "$ETC_DIR/hetrixtools_cron.log"
	echo "      skrip dihapus, config dipertahankan di $ETC_DIR."
else
	rm -rf "$ETC_DIR"
	echo "      $ETC_DIR dihapus."
fi

echo "Selesai. Agent tidak lagi mengirim data ke NIMS."
echo "Hapus juga server dari UI Server Monitor kalau datanya tidak diperlukan."
