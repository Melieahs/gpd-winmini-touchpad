#!/bin/bash
# Apply/re-apply the GPD Win Mini touchpad configuration and standalone helper.
# Run as root: sudo ./scripts/apply.sh
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
    echo "请使用 sudo 运行：sudo $0" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

IP_CONFIG="/usr/share/inputplumber/devices/50-gpd_winmini.yaml"
HELPER_DST="/etc/gpd-touchpad-tap-helper.py"
UNIT_DST="/etc/systemd/system/gpd-touchpad-tap-helper.service"

TARGET_USER="${SUDO_USER:-deck}"
if id "${TARGET_USER}" >/dev/null 2>&1; then
    TARGET_HOME="$(getent passwd "${TARGET_USER}" | cut -d: -f6)"
    TARGET_GROUP="$(id -gn "${TARGET_USER}")"
else
    TARGET_USER="deck"
    TARGET_HOME="/home/deck"
    TARGET_GROUP="deck"
fi

BACKUP_ROOT="${TARGET_HOME}/gpd-winmini-touchpad-backups"
BACKUP_DIR="${BACKUP_ROOT}/$(date +%Y%m%d-%H%M%S)"

if ! python3 -c 'import evdev' >/dev/null 2>&1; then
    echo "错误：python3 缺少 evdev 模块，无法运行独立轻击助手。" >&2
    exit 1
fi

echo "== 备份当前系统文件 =="
mkdir -p "${BACKUP_DIR}/previous" "${BACKUP_DIR}/duplicates"
[[ -f "${IP_CONFIG}" ]] && cp -a "${IP_CONFIG}" "${BACKUP_DIR}/previous/50-gpd_winmini.yaml"
[[ -f "${HELPER_DST}" ]] && cp -a "${HELPER_DST}" "${BACKUP_DIR}/previous/gpd-touchpad-tap-helper.py"
[[ -f "${UNIT_DST}" ]] && cp -a "${UNIT_DST}" "${BACKUP_DIR}/previous/gpd-touchpad-tap-helper.service"
{
    echo "date=$(date -Iseconds)"
    echo "hostname=$(uname -n)"
    echo "kernel=$(uname -r)"
    echo "inputplumber=$(inputplumber --version 2>/dev/null || true)"
    echo "gamescope=$(gamescope --version 2>&1 | head -1 || true)"
    echo "steamos_readonly=$(steamos-readonly status 2>/dev/null || true)"
} > "${BACKUP_DIR}/manifest.txt"
echo "备份目录：${BACKUP_DIR}"

echo "== 检查并移走重复的 GPD WinMini 配置 =="
if [[ -d /etc/inputplumber/devices.d ]]; then
    shopt -s nullglob
    for f in /etc/inputplumber/devices.d/*.yaml; do
        base="$(basename "${f}")"
        if grep -q 'G1617-01' "${f}" 2>/dev/null || [[ "${base}" == *gpd_winmini* ]]; then
            echo "发现重复/覆盖配置：${f} -> 移动到备份目录 duplicates/"
            mv "${f}" "${BACKUP_DIR}/duplicates/${base}"
        fi
    done
    shopt -u nullglob
fi

READONLY_CHANGED=0
restore_readonly() {
    if [[ "${READONLY_CHANGED}" -eq 1 ]]; then
        steamos-readonly enable >/dev/null 2>&1 || true
    fi
}
trap restore_readonly EXIT

if command -v steamos-readonly >/dev/null 2>&1; then
    steamos-readonly disable >/dev/null 2>&1 || true
    READONLY_CHANGED=1
fi

echo "== 安装 InputPlumber 配置与独立触控板助手 =="
install -o root -g root -m 644 "${ROOT_DIR}/config/50-gpd_winmini.yaml" "${IP_CONFIG}"
install -o root -g root -m 755 "${ROOT_DIR}/helper/gpd-touchpad-tap-helper.py" "${HELPER_DST}"
install -o root -g root -m 644 "${ROOT_DIR}/systemd/gpd-touchpad-tap-helper.service" "${UNIT_DST}"

if id "${TARGET_USER}" >/dev/null 2>&1; then
    chown -R "${TARGET_USER}:${TARGET_GROUP}" "${BACKUP_ROOT}" 2>/dev/null || true
fi

systemctl daemon-reload
systemctl enable gpd-touchpad-tap-helper.service >/dev/null
systemctl restart gpd-touchpad-tap-helper.service
systemctl restart inputplumber
sleep 2

echo "== 触发 udev，恢复独立触控板设备权限 =="
for n in /sys/class/input/event*; do
    [[ -r "${n}/device/name" ]] || continue
    name="$(cat "${n}/device/name" 2>/dev/null || true)"
    if [[ "${name}" == *"HTIX5288"* && "${name}" == *"Touchpad"* ]]; then
        udevadm trigger --action=change "${n}" >/dev/null 2>&1 || true
        dev="/dev/input/$(basename "${n}")"
        if [[ -e "${dev}" ]]; then
            chown root:input "${dev}" 2>/dev/null || true
            chmod 660 "${dev}" 2>/dev/null || true
        fi
    fi
done
for h in /sys/class/hidraw/hidraw*; do
    [[ -r "${h}/device/uevent" ]] || continue
    if grep -qi '093A' "${h}/device/uevent" && grep -qi '0255' "${h}/device/uevent"; then
        udevadm trigger --action=change "${h}" >/dev/null 2>&1 || true
        dev="/dev/$(basename "${h}")"
        if [[ -e "${dev}" ]]; then
            chown root:input "${dev}" 2>/dev/null || true
            chmod 660 "${dev}" 2>/dev/null || true
        fi
    fi
done
udevadm settle >/dev/null 2>&1 || true

steamos-readonly enable >/dev/null 2>&1 || true
READONLY_CHANGED=0
trap - EXIT

sleep 1
echo "== 完成 =="
echo "InputPlumber: $(systemctl is-active inputplumber 2>/dev/null || true)"
echo "独立轻击助手: $(systemctl is-active gpd-touchpad-tap-helper.service 2>/dev/null || true)"
echo "备份目录: ${BACKUP_DIR}"
echo "提示：请运行 scripts/verify.sh 进行完整检查；重启/切换模式后测试桌面与游戏模式。"
