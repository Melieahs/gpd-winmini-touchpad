#!/bin/bash
# Read-only verification for GPD Win Mini touchpad configuration.
# Can be run as the normal user: ./scripts/verify.sh
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

IP_CONFIG="/usr/share/inputplumber/devices/50-gpd_winmini.yaml"
PACKAGE_CONFIG="${ROOT_DIR}/config/50-gpd_winmini.yaml"
HELPER_UNIT="gpd-touchpad-tap-helper.service"
FAIL=0

pass() { echo "  [OK]   $*"; }
warn() { echo "  [WARN] $*"; }
fail() { echo "  [FAIL] $*"; FAIL=1; }

echo "== 1. InputPlumber 配置 =="
if [[ -f "${IP_CONFIG}" ]]; then
    if grep -qE '093A|0255|HTIX5288' "${IP_CONFIG}"; then
        fail "当前配置仍包含触控板 source 或相关条目"
    else
        pass "当前配置不包含触控板来源"
    fi
    if grep -qE '^[[:space:]]*-[[:space:]]*touchpad[[:space:]]*$' "${IP_CONFIG}"; then
        fail "当前配置仍包含 touchpad target"
    else
        pass "当前配置不包含 touchpad target"
    fi
    if cmp -s "${IP_CONFIG}" "${PACKAGE_CONFIG}"; then
        pass "当前配置与压缩包内备份配置一致"
    else
        warn "当前配置与压缩包内备份配置不同（SteamOS 更新后可能被覆盖，可重新运行 apply.sh）"
    fi
else
    fail "缺少 ${IP_CONFIG}"
fi

echo "== 2. 重复配置检查 =="
DUP_FOUND=0
if [[ -d /etc/inputplumber/devices.d ]]; then
    shopt -s nullglob
    for f in /etc/inputplumber/devices.d/*.yaml; do
        if grep -q 'G1617-01' "${f}" 2>/dev/null || [[ "$(basename "${f}")" == *gpd_winmini* ]]; then
            fail "发现可能导致重复 CompositeDevice 的配置：${f}"
            DUP_FOUND=1
        fi
    done
    shopt -u nullglob
fi
[[ "${DUP_FOUND}" -eq 0 ]] && pass "未发现重复的 GPD WinMini 覆盖配置"

echo "== 3. 服务状态 =="
if systemctl is-active --quiet inputplumber; then
    pass "inputplumber 正在运行"
else
    fail "inputplumber 未运行"
fi
if systemctl is-active --quiet "${HELPER_UNIT}"; then
    pass "${HELPER_UNIT} 正在运行"
else
    fail "${HELPER_UNIT} 未运行"
fi

echo "== 4. InputPlumber 是否仍不接管触控板 =="
PATHS="$(busctl --system get-property org.shadowblip.InputPlumber \
    /org/shadowblip/InputPlumber/CompositeDevice0 \
    org.shadowblip.Input.CompositeDevice SourceDevicePaths 2>/dev/null || true)"
if [[ -n "${PATHS}" ]]; then
    if [[ "${PATHS}" == *"/dev/hidraw3"* || "${PATHS}" == *"/dev/input/event8"* || "${PATHS}" == *"/dev/input/event9"* ]]; then
        fail "InputPlumber 源设备中出现了触控板设备：${PATHS}"
    else
        pass "InputPlumber 源设备未包含触控板：${PATHS}"
    fi
else
    warn "无法读取 InputPlumber SourceDevicePaths（可能服务刚重启）"
fi

echo "== 5. 独立触控板设备节点 =="
FOUND_TP=0
for n in /sys/class/input/event*; do
    [[ -r "${n}/device/name" ]] || continue
    name="$(cat "${n}/device/name" 2>/dev/null || true)"
    if [[ "${name}" == *"HTIX5288"* && "${name}" == *"Touchpad"* ]]; then
        FOUND_TP=1
        dev="/dev/input/$(basename "${n}")"
        perm="$(stat -c '%a' "${dev}" 2>/dev/null || echo missing)"
        if [[ "${perm}" == "0" || "${perm}" == "000" || "${perm}" == "missing" ]]; then
            fail "${dev} 权限异常：${perm}（可重新运行 apply.sh 或重启）"
        else
            pass "${dev} 存在，权限 ${perm}，名称：${name}"
        fi
    fi
done
[[ "${FOUND_TP}" -eq 0 ]] && fail "未找到 HTIX5288 Touchpad evdev 设备"

for h in /sys/class/hidraw/hidraw*; do
    [[ -r "${h}/device/uevent" ]] || continue
    if grep -qi '093A' "${h}/device/uevent" && grep -qi '0255' "${h}/device/uevent"; then
        dev="/dev/$(basename "${h}")"
        perm="$(stat -c '%a' "${dev}" 2>/dev/null || echo missing)"
        if [[ "${perm}" == "0" || "${perm}" == "000" || "${perm}" == "missing" ]]; then
            fail "${dev} 权限异常：${perm}"
        else
            pass "${dev} 存在，权限 ${perm}"
        fi
    fi
done

echo "== 6. 游戏模式助手状态 =="
GAMESCOPE_RUNNING=0
for c in /proc/[0-9]*/cmdline; do
    [[ -r "${c}" ]] || continue
    argv0="$(tr '\0' '\n' < "${c}" 2>/dev/null | head -n1 || true)"
    if [[ "$(basename "${argv0}")" == "gamescope" || "$(basename "${argv0}")" == "gamescope-wl" ]]; then
        GAMESCOPE_RUNNING=1
        break
    fi
done

if [[ "${GAMESCOPE_RUNNING}" -eq 1 ]]; then
    pass "检测到 gamescope 正在运行"
    if grep -q 'GPD Win Mini Tap Helper' /proc/bus/input/devices 2>/dev/null; then
        pass "已创建 uinput 设备：GPD Win Mini Tap Helper"
    else
        fail "未发现 GPD Win Mini Tap Helper uinput 设备（查看服务日志）"
    fi
    echo "  最近助手日志："
    journalctl -u "${HELPER_UNIT}" -b --no-pager 2>/dev/null | grep -E 'Opened /dev/input|Game mode active|Desktop mode active|BTN_LEFT|BTN_RIGHT|drag start' | tail -n 6 | sed 's/^/    /'
else
    pass "当前不是 gamescope 游戏模式；助手处于空闲状态属于正常情况"
fi

echo "== 7. 只读状态 =="
RO_STATUS="$(steamos-readonly status 2>/dev/null || echo unknown)"
if [[ "${RO_STATUS}" == "enabled" ]]; then
    pass "steamos-readonly status: enabled"
else
    warn "steamos-readonly status: ${RO_STATUS}（正常情况下应为 enabled）"
fi

echo
if [[ "${FAIL}" -eq 0 ]]; then
    echo "验证结果：全部关键项通过"
elif [[ "${FAIL}" -eq 1 ]]; then
    echo "验证结果：存在失败项，请查看上面的 [FAIL]"
fi
exit "${FAIL}"
