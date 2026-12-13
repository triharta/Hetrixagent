#!/usr/bin/env bash
# Perbarui agent HetrixTools NIMS dari GitHub tanpa menyentuh konfigurasi lokal.
#
# Dipasang oleh installer dan dijalankan otomatis oleh systemd timer harian:
#   systemctl list-timers hetrixtools_update.timer
#
# Manual:
#   sudo bash /etc/hetrixtools/hetrixtools_selfupdate.sh
#
# Yang diperbarui : hetrixtools_agent.sh
# Yang ditambah   : key baru di hetrixtools.cfg (nilai lama tidak pernah ditimpa)
# Log             : /etc/hetrixtools/update.log
#
# Alur kerja: cukup push perubahan ke GitHub, semua server menariknya sendiri.
set -uo pipefail

ETC_DIR="${ETC_DIR:-/etc/hetrixtools}"
SELF_REPO="${SELF_REPO:-https://raw.githubusercontent.com/triharta/Hetrixagent/main}"
AGENT_URL="${AGENT_URL:-$SELF_REPO/hetrixtools_agent.sh}"
CFG_URL="${CFG_URL:-$SELF_REPO/hetrixtools.cfg}"
LOG_FILE="${LOG_FILE:-$ETC_DIR/update.log}"

AGENT="$ETC_DIR/hetrixtools_agent.sh"
CFG="$ETC_DIR/hetrixtools.cfg"

log() {
	printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG_FILE" 2>/dev/null || true
}

download() {
	local url=$1
	local dest=$2
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL --max-time 30 "$url" -o "$dest" 2>/dev/null
	elif command -v wget >/dev/null 2>&1; then
		wget -q -T 30 -O "$dest" "$url" 2>/dev/null
	else
		return 1
	fi
}

# Tambahkan key dari template yang belum ada di cfg lokal. Nilai yang sudah ada
# tidak pernah diubah, jadi SID, Endpoint, dan CheckServices tetap aman.
merge_cfg() {
	local template=$1
	local target=$2
	local line key block="" added=""

	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in
			''|'#'*)
				block="$block$line"$'\n'
				continue
				;;
			*=*)
				key=${line%%=*}
				block="$block$line"$'\n'
				if ! grep -q "^${key}=" "$target" 2>/dev/null; then
					printf '%s' "$block" >>"$target"
					added="$added $key"
				fi
				block=""
				;;
			*)
				block="$block$line"$'\n'
				;;
		esac
	done <"$template"

	printf '%s' "$added"
}

if [ ! -f "$AGENT" ]; then
	log "agent tidak ditemukan di $AGENT, lewati"
	exit 0
fi

TMP_AGENT=$(mktemp) || exit 0
TMP_CFG=$(mktemp) || exit 0
trap 'rm -f "$TMP_AGENT" "$TMP_CFG"' EXIT

if ! download "$AGENT_URL" "$TMP_AGENT" || [ ! -s "$TMP_AGENT" ]; then
	log "gagal mengunduh agent (offline?), versi lama tetap dipakai"
	exit 0
fi

# Jangan pernah memasang skrip yang tidak bisa diparse atau bukan agent kita.
if ! bash -n "$TMP_AGENT" 2>/dev/null; then
	log "agent baru gagal validasi sintaks, pembaruan dibatalkan"
	exit 0
fi
if ! grep -q 'hetrixtools_agent.log' "$TMP_AGENT"; then
	log "agent baru tidak dikenali, pembaruan dibatalkan"
	exit 0
fi

if cmp -s "$TMP_AGENT" "$AGENT"; then
	log "agent sudah versi terbaru"
else
	cp -p "$AGENT" "$AGENT.bak" 2>/dev/null || true
	if ! cp "$TMP_AGENT" "$AGENT.new"; then
		log "gagal menulis agent baru"
		exit 0
	fi
	chmod 700 "$AGENT.new"
	# mv dalam satu filesystem bersifat atomik, jadi agent yang sedang jalan
	# tidak pernah membaca file setengah tertulis.
	mv -f "$AGENT.new" "$AGENT"
	log "agent diperbarui (backup: $AGENT.bak)"
fi

if download "$CFG_URL" "$TMP_CFG" && [ -s "$TMP_CFG" ] && [ -f "$CFG" ]; then
	ADDED=$(merge_cfg "$TMP_CFG" "$CFG")
	if [ -n "$ADDED" ]; then
		log "cfg: key baru ditambahkan:$ADDED"
	fi
fi

exit 0
