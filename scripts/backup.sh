#!/bin/bash
# Back up the currently installed configuration/helper files.
# Can be run as the normal user: ./scripts/backup.sh
set -euo pipefail

DEST_ROOT="${1:-${HOME:-/home/deck}/gpd-winmini-touchpad-backups}"
DEST="${DEST_ROOT}/$(date +%Y%m%d-%H%M%S)"
mkdir -p "${DEST}"

copy_if_exists() {
    local src="$1"
    local dst_name="$2"
    if [[ -e "${src}" ]]; then
        cp -a "${src}" "${DEST}/${dst_name}"
        echo "已备份: ${src} -> ${DEST}/${dst_name}"
    else
        echo "不存在，跳过: ${src}"
    fi
}

copy_if_exists "/usr/share/inputplumber/devices/50-gpd_winmini.yaml" "50-gpd_winmini.yaml"
copy_if_exists "/usr/share/inputplumber/devices/50-gpd_winmini.yaml.bak" "50-gpd_winmini.yaml.official-original"
copy_if_exists "/etc/gpd-touchpad-tap-helper.py" "gpd-touchpad-tap-helper.py"
copy_if_exists "/etc/systemd/system/gpd-touchpad-tap-helper.service" "gpd-touchpad-tap-helper.service"
copy_if_exists "${HOME:-/home/deck}/.config/kcminputrc" "kcminputrc"

mkdir -p "${DEST}/inputplumber-devices-d"
if [[ -d /etc/inputplumber/devices.d ]]; then
    shopt -s nullglob
    for f in /etc/inputplumber/devices.d/*.yaml; do
        cp -a "${f}" "${DEST}/inputplumber-devices-d/"
    done
    shopt -u nullglob
fi

{
    echo "date=$(date -Iseconds)"
    echo "hostname=$(uname -n)"
    echo "kernel=$(uname -r)"
    echo "inputplumber=$(inputplumber --version 2>/dev/null || true)"
    echo "gamescope=$(gamescope --version 2>&1 | head -1 || true)"
    echo "steamos_readonly=$(steamos-readonly status 2>/dev/null || true)"
    echo "inputplumber_state=$(systemctl is-active inputplumber 2>/dev/null || true)"
    echo "tap_helper_state=$(systemctl is-active gpd-touchpad-tap-helper.service 2>/dev/null || true)"
    echo "--- md5sums ---"
    find "${DEST}" -maxdepth 2 -type f ! -name manifest.txt -print0 | sort -z | xargs -0 md5sum 2>/dev/null || true
} > "${DEST}/manifest.txt"

echo "备份完成: ${DEST}"
