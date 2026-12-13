#!/usr/bin/env bash
# Pasang agent HetrixTools yang mengirim ke NIMS (self-hosted ingest).
#
# Pakai (satu perintah, tanpa menyimpan file):
#   curl -fsSL https://raw.githubusercontent.com/triharta/Hetrixagent/main/install-nims-agent.sh \
#     | sudo bash -s -- <KODE> [SID] [SERVICES]
#
# <KODE> boleh salah satu dari:
#   - kode instalasi pendek (HETRIX_INSTALL_CODE di server/.env), mis. "gmdp-proxmox".
#     Skrip menukarnya ke token ingest lewat /api/hetrix/install-code/<KODE>,
#     jadi token 48 karakter tidak perlu diingat atau ditempel.
#   - token ingest penuh (HETRIX_INGEST_TOKEN), kompatibel dengan cara lama.
#   - URL ingest lengkap (http/https), untuk pemakaian lanjutan.
#
# Atau dari file lokal:
#   sudo bash install-nims-agent.sh <KODE> [SID] [SERVICES]
#
# SID      = nama server di dashboard (default: hostname)
# SERVICES = daftar service untuk CheckServices, dipisah koma (maks 10),
#            mis. "ssh,cron,systemd-journald,pm2-root". Kalau dikosongkan,
#            nilai CheckServices yang sudah ada di cfg akan dipertahankan.
#            Hanya dipakai profil vm; profil proxmox selalu mengosongkannya.
# PROFILE  = proxmox | vm (default: vm). Biasanya tidak perlu diisi manual:
#            install-nims-proxmox.sh dan install-nims-vm.sh sudah menyetelnya.
#              proxmox = host Proxmox, IPMI/BMC aktif, drive health + RAID aktif
#              vm      = virtual machine, tanpa IPMI, fokus service + resource
set -euo pipefail

# Argumen pertama boleh kode instalasi, token, atau URL ingest lengkap.
ARG1="${1:-${HETRIX_INGEST_TOKEN:-}}"
SID="${2:-$(hostname -s 2>/dev/null || echo server)}"
SERVICES="${3:-${SERVICES:-}}"
PROFILE="${PROFILE:-vm}"
BRANCH="${BRANCH:-master}"
ETC_DIR="${ETC_DIR:-/etc/hetrixtools}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
# Sumber file: repo agent yang sudah diedit (default), fallback ke repo resmi.
SELF_REPO="${SELF_REPO:-https://raw.githubusercontent.com/triharta/Hetrixagent/main}"
RAW="https://raw.githubusercontent.com/hetrixtools/agent/${BRANCH}"
AGENT_URL="${AGENT_URL:-$SELF_REPO/hetrixtools_agent.sh}"
CFG_URL="${CFG_URL:-$SELF_REPO/hetrixtools.cfg}"
SELFUPDATE_URL="${SELFUPDATE_URL:-$SELF_REPO/hetrixtools_selfupdate.sh}"
# Ganti kalau NIMS pindah domain.
BASE_URL="${BASE_URL:-https://ops.gmdp.net.id}"

case "$PROFILE" in
	proxmox|vm) ;;
	*)
		echo "ERROR: PROFILE harus 'proxmox' atau 'vm' (diberikan: $PROFILE)." >&2
		exit 1
		;;
esac

# Samakan dengan normalisasi di agent: hanya karakter yang diizinkan, buang
# entri kosong/duplikat, dan batasi maksimal 10 service.
normalize_service_names() {
	local raw=$1
	local out=""
	local name
	local count=0
	local -a names
	IFS=',' read -r -a names <<<"$raw"
	for name in "${names[@]}"; do
		# Trim spasi di ujung saja; spasi di tengah tetap ditolak seperti di agent.
		name="${name#"${name%%[![:space:]]*}"}"
		name="${name%"${name##*[![:space:]]}"}"
		[ -n "$name" ] || continue
		case "$name" in
			*[!A-Za-z0-9_.@:+-]*) continue ;;
		esac
		case ",$out," in
			*",$name,"*) continue ;;
		esac
		if [ "$count" -ge 10 ]; then
			break
		fi
		out="${out:+$out,}$name"
		count=$((count + 1))
	done
	printf '%s' "$out"
}

if [ -z "$ARG1" ]; then
	echo "ERROR: kode instalasi (atau token) wajib diisi." >&2
	echo "Contoh: curl -fsSL <url-installer> | sudo bash -s -- <KODE> [SID] [SERVICES]" >&2
	exit 1
fi
if [ "$(id -u)" -ne 0 ]; then
	echo "ERROR: jalankan sebagai root (sudo)." >&2
	exit 1
fi
for bin in wget gzip base64; do
	command -v "$bin" >/dev/null 2>&1 || { echo "ERROR: '$bin' tidak ada. Pasang dulu." >&2; exit 1; }
done

# Ambil body HTTP ke file $2 dan set HTTP_STATUS. curl dipakai kalau ada karena
# lebih mudah dibaca statusnya; wget butuh -S (tanpa -q) agar header tercetak.
HTTP_STATUS=""
fetch_body() {
	local url=$1
	local out=$2
	if command -v curl >/dev/null 2>&1; then
		HTTP_STATUS=$(curl -sS --max-time 20 -o "$out" -w '%{http_code}' "$url" 2>/dev/null || true)
	else
		HTTP_STATUS=$(wget -S -O "$out" -T 20 "$url" 2>&1 | sed -n 's/.*HTTP\/[0-9.]* \([0-9]\{3\}\).*/\1/p' | tail -n 1)
	fi
	HTTP_STATUS=${HTTP_STATUS:-000}
}

# Token 48 karakter hex tidak mungkin jadi kode instalasi, jadi lewati penukaran.
looks_like_token() {
	case "$1" in
		*[!0-9a-fA-F]*) return 1 ;;
	esac
	[ "${#1}" -ge 32 ]
}

# Kode instalasi selalu pendek; argumen sepanjang ini lebih mungkin token.
looks_like_secret() {
	[ "${#1}" -ge 32 ]
}

# Tukar kode instalasi pendek jadi token ingest.
#   - token penuh / URL: langsung dipakai (kompatibel dengan cara lama)
#   - kode ditolak server (401): berhenti, jangan menebak
#   - endpoint belum ada / jaringan gagal: anggap argumen token langsung
resolve_token() {
	local code=$1
	local body_file body token
	if looks_like_token "$code"; then
		printf '%s' "$code"
		return 0
	fi
	body_file=$(mktemp) || exit 1
	fetch_body "${BASE_URL%/}/api/hetrix/install-code/$code" "$body_file"
	body=$(cat "$body_file" 2>/dev/null || true)
	rm -f "$body_file"
	case "$HTTP_STATUS" in
		200)
			token=$(printf '%s' "$body" | sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
			if [ -n "$token" ]; then
				echo "      kode instalasi '$code' ditukar jadi token." >&2
				printf '%s' "$token"
				return 0
			fi
			echo "ERROR: server menjawab 200 tapi token tidak ada di respons." >&2
			exit 1
			;;
		401)
			# Token non-hex tidak dikenali looks_like_token, jadi bisa sampai di
			# sini. Panjang >= 32 karakter diperlakukan sebagai token; uji kirim
			# di langkah [4/7] yang menentukan valid atau tidak.
			if looks_like_secret "$code"; then
				echo "      PERINGATAN: bukan kode instalasi; dicoba sebagai token langsung." >&2
				printf '%s' "$code"
				return 0
			fi
			echo "ERROR: kode instalasi '$code' ditolak server." >&2
			echo "       Cek HETRIX_INSTALL_CODE di server/.env, atau pakai token penuh." >&2
			exit 1
			;;
		429)
			echo "ERROR: terlalu banyak percobaan kode instalasi. Tunggu 15 menit." >&2
			exit 1
			;;
		503)
			echo "ERROR: server belum menyiapkan kode instalasi (HETRIX_INSTALL_CODE kosong)." >&2
			echo "       Isi di server/.env, atau pakai token penuh." >&2
			exit 1
			;;
	esac
	echo "      PERINGATAN: penukaran kode gagal (status $HTTP_STATUS); dicoba sebagai token langsung." >&2
	printf '%s' "$code"
}

case "$ARG1" in
	http://*|https://*) ENDPOINT="$ARG1" ;;
	*)
		TOKEN=$(resolve_token "$ARG1")
		ENDPOINT="${BASE_URL%/}/api/hetrix/ingest/$TOKEN"
		;;
esac

echo "[1/7] Unduh agent..."
mkdir -p "$ETC_DIR"
# Simpan CheckServices lama: cfg di bawah ini ditimpa utuh dari repo.
PREV_SERVICES=""
if [ -f "$ETC_DIR/hetrixtools.cfg" ]; then
	PREV_SERVICES=$(sed -n 's/^CheckServices="\{0,1\}\([^"]*\)"\{0,1\}[[:space:]]*$/\1/p' "$ETC_DIR/hetrixtools.cfg" | head -n 1)
fi
wget -qO "$ETC_DIR/hetrixtools_agent.sh" "$AGENT_URL"
wget -qO "$ETC_DIR/hetrixtools.cfg" "$CFG_URL"

echo "[2/7] Patch endpoint di skrip agent..."
# Agent resmi menulis URL tujuan langsung di dua baris wget (tanpa variabel
# Endpoint), jadi skripnya harus ditambal. Agent versi repo ini sudah membaca
# Endpoint dari cfg, jadi tidak perlu ditambal sama sekali.
AGENT="$ETC_DIR/hetrixtools_agent.sh"
if grep -qF "$ENDPOINT" "$AGENT"; then
	echo "      agent sudah menunjuk ke endpoint ini, tidak perlu patch."
elif grep -q '"\$Endpoint"' "$AGENT"; then
	echo "      agent membaca Endpoint dari cfg, tidak perlu patch."
elif grep -q 'sm\.hetrixtools\.net' "$AGENT"; then
	sed -i "s|https://sm\.hetrixtools\.net/v2/|$ENDPOINT|g" "$AGENT"
	grep -qF "$ENDPOINT" "$AGENT" || { echo "ERROR: patch endpoint gagal." >&2; exit 1; }
	echo "      endpoint ditambal."
else
	echo "ERROR: tidak menemukan URL kirim di $AGENT." >&2
	echo "       Set AGENT_URL ke agent yang sudah diedit, atau periksa format agent." >&2
	exit 1
fi

echo "[3/7] Tulis konfigurasi..."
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
# CheckServices hanya relevan untuk VM. Host Proxmox tidak menjalankan service
# aplikasi (hanya service bawaan Proxmox), jadi di profil itu selalu dikosongkan
# supaya tidak ada baris "service down" palsu saat pveproxy restart.
if [ "$PROFILE" = "proxmox" ]; then
	WANT_SERVICES=""
	if grep -q '^CheckServices=' "$ETC_DIR/hetrixtools.cfg"; then
		sed -i 's|^CheckServices=.*|CheckServices=""|' "$ETC_DIR/hetrixtools.cfg"
	else
		printf 'CheckServices=""\n' >>"$ETC_DIR/hetrixtools.cfg"
	fi
	echo "      CheckServices: <kosong> (profil Proxmox tidak memantau service)"
else
	# CheckServices: argumen ke-3 menang, kalau kosong pakai nilai cfg sebelumnya.
	WANT_SERVICES=$(normalize_service_names "${SERVICES:-$PREV_SERVICES}")
	if [ -n "$WANT_SERVICES" ]; then
		if grep -q '^CheckServices=' "$ETC_DIR/hetrixtools.cfg"; then
			sed -i "s|^CheckServices=.*|CheckServices=\"$WANT_SERVICES\"|" "$ETC_DIR/hetrixtools.cfg"
		else
			printf 'CheckServices="%s"\n' "$WANT_SERVICES" >>"$ETC_DIR/hetrixtools.cfg"
		fi
		echo "      CheckServices: $WANT_SERVICES"
	fi
fi
# Profile menentukan fitur berat mana yang dinyalakan. Host Proxmox punya BMC
# dan disk fisik, VM tidak: di VM ipmitool/smartctl hampir selalu kosong dan
# hanya membuang waktu tiap menit.
set_cfg_key() {
	local key=$1
	local value=$2
	if grep -q "^${key}=" "$ETC_DIR/hetrixtools.cfg"; then
		sed -i "s|^${key}=.*|${key}=${value}|" "$ETC_DIR/hetrixtools.cfg"
	else
		printf '%s=%s\n' "$key" "$value" >>"$ETC_DIR/hetrixtools.cfg"
	fi
}
if [ "$PROFILE" = "proxmox" ]; then
	set_cfg_key CheckIPMI 1
	set_cfg_key CheckDriveHealth 1
	set_cfg_key CheckSoftRAID 1
	set_cfg_key RunningProcesses 0
else
	set_cfg_key CheckIPMI 0
	set_cfg_key CheckDriveHealth 0
	set_cfg_key CheckSoftRAID 0
fi
echo "      Profile : $PROFILE"
chmod 700 "$ETC_DIR" "$ETC_DIR/hetrixtools_agent.sh"
chmod 600 "$ETC_DIR/hetrixtools.cfg"

echo "[4/7] Uji kirim sekali..."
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

echo "[5/7] Pasang systemd timer (tiap menit)..."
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

echo "[6/7] Pasang pembaruan otomatis dari GitHub..."
# Cukup push ke GitHub; tiap server menarik versi baru sendiri lewat timer ini.
# Config lokal tidak pernah ditimpa, hanya key baru yang ditambahkan.
if wget -qO "$ETC_DIR/hetrixtools_selfupdate.sh" "$SELFUPDATE_URL"; then
	chmod 700 "$ETC_DIR/hetrixtools_selfupdate.sh"
	cat >"$SYSTEMD_DIR/hetrixtools_update.service" <<EOF
[Unit]
Description=Perbarui agent HetrixTools NIMS dari GitHub

[Service]
Type=oneshot
ExecStart=/bin/bash $ETC_DIR/hetrixtools_selfupdate.sh
EOF
	cat >"$SYSTEMD_DIR/hetrixtools_update.timer" <<EOF
[Unit]
Description=Cek pembaruan agent HetrixTools tiap hari

[Timer]
OnCalendar=daily
RandomizedDelaySec=30m
Persistent=true
Unit=hetrixtools_update.service

[Install]
WantedBy=timers.target
EOF
	systemctl daemon-reload
	systemctl enable hetrixtools_update.timer >/dev/null 2>&1
	systemctl restart hetrixtools_update.timer
	if systemctl is-active --quiet hetrixtools_update.timer; then
		echo "      update otomatis aktif (timer harian)."
	else
		echo "      PERINGATAN: timer update gagal aktif; jalankan manual: bash $ETC_DIR/hetrixtools_selfupdate.sh" >&2
	fi
else
	echo "      PERINGATAN: gagal mengunduh selfupdate; update manual belum tersedia." >&2
fi

echo "[7/7] Selesai."
echo "  SID      : $SID"
echo "  Profile  : $PROFILE"
# Endpoint memuat token; tampilkan tersamar supaya tidak bocor ke log terminal.
echo "  Endpoint : $(printf '%s' "$ENDPOINT" | sed 's|\(/ingest/\).*|\1***|')"
echo "  Services : ${WANT_SERVICES:-<kosong>}"
systemctl list-timers hetrixtools_agent.timer hetrixtools_update.timer --no-pager || true
echo
echo "  Log      : journalctl -u hetrixtools_agent.service -n 20 --no-pager"
echo "  Update   : tail -n 20 $ETC_DIR/update.log"
