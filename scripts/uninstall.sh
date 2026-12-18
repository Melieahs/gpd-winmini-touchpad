#!/bin/bash
# Remove the standalone helper service. Optionally restore an InputPlumber config.
# Usage: sudo ./scripts/uninstall.sh [--restore-config /path/to/50-gpd_winmini.yaml]
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
    echo "请使用 sudo 运行：sudo $0" >&2
    exit 1
fi

RESTORE_CONFIG=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --restore-config)
            [[ $# -ge 2 ]] || { echo "--restore-config 需要文件路径" >&2; exit 1; }
            RESTORE_CONFIG="$2"
            shift 2
            ;;
        -h|--help)
            echo "用法: sudo $0 [--restore-config /path/to/50-gpd_winmini.yaml]"
            echo "不带参数时仅移除独立轻击助手，不改动 InputPlumber 配置。"
            echo "带 --restore-config 时同时恢复指定的 InputPlumber 配置文件。"
            exit 0
            ;;
        *)
            echo "未知参数：$1" >&2
            exit 1
            ;;
    esac
done

if [[ -n "${RESTORE_CONFIG}" && ! -f "${RESTORE_CONFIG}" ]]; then
    echo "找不到要恢复的配置：${RESTORE_CONFIG}" >&2
    exit 1
fi

echo "== 移除独立触控板助手 =="
systemctl disable --now gpd-touchpad-tap-helper.service 2>/dev/null || true
rm -f /etc/systemd/system/gpd-touchpad-tap-helper.service
rm -f /etc/gpd-touchpad-tap-helper.py
systemctl daemon-reload

if [[ -n "${RESTORE_CONFIG}" ]]; then
    echo "== 恢复 InputPlumber 配置：${RESTORE_CONFIG} =="
    trap 'steamos-readonly enable >/dev/null 2>&1 || true' EXIT
    steamos-readonly disable >/dev/null 2>&1 || true
    install -o root -g root -m 644 "${RESTORE_CONFIG}" /usr/share/inputplumber/devices/50-gpd_winmini.yaml
    systemctl restart inputplumber
    sleep 2
    steamos-readonly enable >/dev/null 2>&1 || true
    trap - EXIT
fi

echo "== 完成 =="
echo "InputPlumber: $(systemctl is-active inputplumber 2>/dev/null || true)"
echo "助手服务: $(systemctl is-active gpd-touchpad-tap-helper.service 2>/dev/null || true)"
