#!/usr/bin/env bash
# Pasang agent NIMS untuk HOST PROXMOX (bare metal).
#
# Profil ini menyalakan IPMI/BMC, drive health (smartctl), dan software RAID,
# karena host Proxmox punya akses langsung ke hardware. Service tidak dipantau:
# host Proxmox tidak menjalankan service aplikasi, jadi CheckServices selalu
# dikosongkan.
#
# Pakai:
#   curl -fsSL https://raw.githubusercontent.com/triharta/Hetrixagent/main/install-nims-proxmox.sh \
#     | sudo bash -s -- <KODE> [SID]
#
# KODE = kode instalasi pendek (HETRIX_INSTALL_CODE di server/.env), mis.
#        "gmdp-proxmox". Token ingest diisi otomatis lewat penukaran kode.
#        Token penuh atau URL ingest juga masih diterima.
# SID  = nama host di dashboard (default: hostname)
#
# Butuh: ipmitool (untuk BMC) dan smartmontools (untuk drive health).
# Installer tidak memasangnya; kalau belum ada, panel IPMI/drive health kosong
# dan agent tetap jalan normal.
set -euo pipefail

SELF_REPO="${SELF_REPO:-https://raw.githubusercontent.com/triharta/Hetrixagent/main}"
INSTALLER_URL="${INSTALLER_URL:-$SELF_REPO/install-nims-agent.sh}"

if [ "$(id -u)" -ne 0 ]; then
	echo "ERROR: jalankan sebagai root (sudo)." >&2
	exit 1
fi

TMP=$(mktemp) || exit 1
trap 'rm -f "$TMP"' EXIT

if command -v curl >/dev/null 2>&1; then
	curl -fsSL --max-time 60 "$INSTALLER_URL" -o "$TMP"
else
	wget -q -T 60 -O "$TMP" "$INSTALLER_URL"
fi

if ! bash -n "$TMP" 2>/dev/null; then
	echo "ERROR: installer tidak valid (gagal unduh atau rusak)." >&2
	exit 1
fi

echo "Profil: PROXMOX (IPMI + drive health + RAID aktif, tanpa service)"
# Argumen ketiga (service) sengaja tidak diteruskan: profil Proxmox tidak
# memantau service.
PROFILE=proxmox bash "$TMP" "${1:-}" "${2:-}"

echo
echo "Catatan profil Proxmox:"
for bin in ipmitool smartctl; do
	if command -v "$bin" >/dev/null 2>&1; then
		echo "  $bin : terpasang"
	else
		echo "  $bin : BELUM terpasang (panel terkait akan kosong)"
	fi
done
echo "  Pasang bila perlu: apt install -y ipmitool smartmontools"
