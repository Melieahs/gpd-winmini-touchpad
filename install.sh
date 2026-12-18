#!/bin/bash
# One-line installer/updater for the GPD Win Mini touchpad fix.
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/Melieahs/gpd-winmini-touchpad/main/install.sh | sudo bash
# Local checkout:
#   sudo ./install.sh
set -euo pipefail

REPO_NAME="gpd-winmini-touchpad"
REPO_URL="${GPD_TOUCHPAD_REPO:-https://github.com/Melieahs/${REPO_NAME}}"
REPO_REF="${GPD_TOUCHPAD_REF:-main}"

if [[ "${EUID}" -ne 0 ]]; then
    echo "请使用 sudo 运行：" >&2
    echo "  curl -fsSL https://raw.githubusercontent.com/Melieahs/${REPO_NAME}/main/install.sh | sudo bash" >&2
    exit 1
fi

TARGET_USER="${SUDO_USER:-deck}"
if id "${TARGET_USER}" >/dev/null 2>&1; then
    TARGET_HOME="$(getent passwd "${TARGET_USER}" | cut -d: -f6)"
    TARGET_GROUP="$(id -gn "${TARGET_USER}")"
else
    TARGET_USER="deck"
    TARGET_HOME="/home/deck"
    TARGET_GROUP="deck"
fi
INSTALL_DIR="${GPD_TOUCHPAD_DIR:-${TARGET_HOME}/${REPO_NAME}}"

SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
fi

TMP_DIR=""
cleanup() {
    if [[ -n "${TMP_DIR}" && -d "${TMP_DIR}" ]]; then
        rm -rf "${TMP_DIR}"
    fi
}
trap cleanup EXIT

if [[ -n "${SCRIPT_DIR}" \
        && -f "${SCRIPT_DIR}/config/50-gpd_winmini.yaml" \
        && -f "${SCRIPT_DIR}/helper/gpd-touchpad-tap-helper.py" ]]; then
    echo "== 使用本地仓库：${SCRIPT_DIR} =="
    INSTALL_DIR="${SCRIPT_DIR}"
else
    TMP_DIR="$(mktemp -d)"
    ARCHIVE="${TMP_DIR}/${REPO_NAME}.tar.gz"
    echo "== 下载 ${REPO_URL} (${REPO_REF}) =="
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "${REPO_URL}/archive/${REPO_REF}.tar.gz" -o "${ARCHIVE}"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "${ARCHIVE}" "${REPO_URL}/archive/${REPO_REF}.tar.gz"
    else
        echo "错误：需要 curl 或 wget 才能下载仓库。" >&2
        exit 1
    fi
    tar -xzf "${ARCHIVE}" -C "${TMP_DIR}"
    SRC_DIR="$(find "${TMP_DIR}" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    if [[ -z "${SRC_DIR}" \
            || ! -f "${SRC_DIR}/config/50-gpd_winmini.yaml" \
            || ! -f "${SRC_DIR}/helper/gpd-touchpad-tap-helper.py" ]]; then
        echo "错误：下载的压缩包内容不完整。" >&2
        exit 1
    fi
    echo "== 安装到 ${INSTALL_DIR} =="
    mkdir -p "${INSTALL_DIR}"
    cp -a "${SRC_DIR}/." "${INSTALL_DIR}/"
    if id "${TARGET_USER}" >/dev/null 2>&1; then
        chown -R "${TARGET_USER}:${TARGET_GROUP}" "${INSTALL_DIR}"
    fi
fi

echo "== 应用方案 =="
bash "${INSTALL_DIR}/scripts/apply.sh"

echo
echo "== 运行验证 =="
if ! bash "${INSTALL_DIR}/scripts/verify.sh"; then
    echo "提示：验证存在失败项；如果刚重启服务或刚切换模式，可稍后重新运行：" >&2
    echo "  ${INSTALL_DIR}/scripts/verify.sh" >&2
fi

echo
echo "安装完成。仓库位置：${INSTALL_DIR}"
echo "以后重新运行同一行命令即可更新/恢复；卸载：sudo ${INSTALL_DIR}/scripts/uninstall.sh"
