#!/usr/bin/env bash
# Pasang agent NIMS untuk VIRTUAL MESIN (VM / LXC).
#
# Profil ini tidak memakai IPMI/BMC dan tidak memindai disk fisik, karena VM
# tidak punya akses ke keduanya. Yang dipantau: CPU, RAM, disk, jaringan, dan
# service yang berjalan di dalam VM.
#
# Pakai:
#   curl -fsSL https://raw.githubusercontent.com/triharta/Hetrixagent/main/install-nims-vm.sh \
#     | sudo bash -s -- <KODE> [SID] [SERVICES]
#
# KODE     = kode instalasi pendek (HETRIX_INSTALL_CODE di server/.env), mis.
#            "gmdp-proxmox". Token ingest diisi otomatis lewat penukaran kode.
#            Token penuh atau URL ingest juga masih diterima.
# SID      = nama VM di dashboard (default: hostname)
# SERVICES = service yang dipantau, dipisah koma (maks 10),
#            mis. "ssh,nginx,mysql,pm2-root"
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

echo "Profil: VM (tanpa IPMI, fokus resource + service)"
PROFILE=vm bash "$TMP" "$@"

echo
echo "Catatan profil VM:"
echo "  IPMI/BMC dan drive health dimatikan karena VM tidak punya akses hardware."
echo "  Isi SERVICES agar service di dalam VM ikut dipantau, contoh:"
echo "    ... | sudo bash -s -- <KODE> <SID> ssh,nginx,mysql"
