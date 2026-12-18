# GPD Win Mini (G1617-01) SteamOS 触控板方案

适用设备：GPD Win Mini，DMI `product_name=G1617-01`，`sys_vendor=GPD`，触控板 HID `093A:0255`（`HTIX5288:00 093A:0255 Touchpad`）。

整理日期：2026-12-18  
验证环境：SteamOS，InputPlumber `0.78.0`，gamescope `3.16.30.1+`，内核 `7.2.7-valve2-2-neptune-72-g31504582a073`。

## 一键安装 / 更新

SteamOS 上运行这一行命令即可（会自动下载仓库到 `/home/deck/gpd-winmini-touchpad`、备份现有文件、安装配置与助手，并运行验证）：

```bash
curl -fsSL https://raw.githubusercontent.com/Melieahs/gpd-winmini-touchpad/main/install.sh | sudo bash
```

- 重新运行同一行命令即可更新或恢复本方案（SteamOS 更新后也用它）。
- 若仓库已克隆到本地，也可以直接运行：`sudo ./install.sh`。
- 本地运行时可覆盖变量，如 `sudo GPD_TOUCHPAD_DIR=/path/to/dir ./install.sh`、`sudo GPD_TOUCHPAD_REF=v1.0 ./install.sh`。

## 最终方案概述

这个方案**不让 InputPlumber 接管触控板**，触控板始终由内核 `hid-multitouch` 作为独立设备管理：

- 桌面模式：KDE/libinput 直接处理内核触控板，原生移动、手势和轻触点击正常。
- 游戏模式：gamescope 处理移动，但 gamescope 不启用 libinput 的 tap-to-click；因此由一个独立的 systemd 服务 `gpd-touchpad-tap-helper.service` 读取触控板 evdev，仅通过 uinput 注入鼠标按键：
  - 单指轻触：鼠标左键点击
  - 双击后第二下保持并移动：按住左键拖动
  - 双指轻触：鼠标右键点击
  - 双指移动/长按、三指及以上：不触发点击
  - 桌面模式下（未检测到 gamescope）助手空闲，不创建 uinput 设备，不影响 KDE 原生触控板。
- InputPlumber 只保留 Xbox 手柄、键盘、IMU 和 `gpd3` 能力映射，不被停用。

已验证结果：

| 功能 | 状态 |
|---|---|
| 桌面模式光标移动/手势 | 正常（内核原生） |
| 桌面模式轻触点击 | 正常（KDE/libinput） |
| 游戏模式光标移动 | 正常（gamescope/libinput） |
| 游戏模式单指轻触左键 | 正常（独立助手） |
| 游戏模式双击保持拖动 | 正常（独立助手） |
| 游戏模式双指轻触右键 | 正常（独立助手） |
| Xbox 手柄 | 正常（InputPlumber） |
| Steam Input | 正常 |

## 目录结构

```text
gpd-winmini-touchpad/
├── README.md
├── install.sh                              # 一行命令安装/更新入口（下载仓库并调用 apply.sh）
├── config/
│   ├── 50-gpd_winmini.yaml                 # 当前使用的 InputPlumber 配置（不含触控板）
│   └── 50-gpd_winmini.yaml.official-original  # 官方原始备份（含触控板 source/target，仅参考/回滚）
├── helper/
│   └── gpd-touchpad-tap-helper.py          # 独立 evdev → uinput 触控板手势助手
├── systemd/
│   └── gpd-touchpad-tap-helper.service     # 助手 systemd 服务
└── scripts/
    ├── apply.sh                            # 安装/更新后一键恢复本方案（需要 sudo）
    ├── verify.sh                           # 只读检查当前状态（普通用户可运行）
    ├── backup.sh                           # 备份当前系统相关文件（普通用户可运行）
    └── uninstall.sh                        # 移除助手；可选恢复 InputPlumber 配置（需要 sudo）
```

## 系统安装位置

`apply.sh` 会安装/覆盖以下文件：

| 系统路径 | 来源 | 说明 |
|---|---|---|
| `/usr/share/inputplumber/devices/50-gpd_winmini.yaml` | `config/50-gpd_winmini.yaml` | 从官方配置中移除触控板 HIDRAW/evdev source 和 `touchpad` target |
| `/etc/gpd-touchpad-tap-helper.py` | `helper/gpd-touchpad-tap-helper.py` | 独立手势助手，root 运行 |
| `/etc/systemd/system/gpd-touchpad-tap-helper.service` | `systemd/gpd-touchpad-tap-helper.service` | 开机启动，自动检测 gamescope |

注意：不要在 `/etc/inputplumber/devices.d/` 再放一份 GPD WinMini 的 YAML，否则可能生成重复 CompositeDevice。`apply.sh` 会把检测到的重复/覆盖配置移到本次备份目录的 `duplicates/` 下。

## SteamOS 更新后的处理

SteamOS 系统更新可能覆盖或替换 `/usr` 下的文件，尤其是：

- `/usr/share/inputplumber/devices/50-gpd_winmini.yaml`：属于软件包文件，更新后很可能恢复为官方带触控板 source 的版本；
- 官方更新后可能重新出现触控板配置或隐藏规则；
- `/etc` 下的助手脚本和 systemd 服务通常位于 SteamOS 的 `/etc` 覆盖层中，一般会保留，但更新后仍建议统一重跑一次脚本确认。

### 更新前（推荐）

运行备份脚本，保存当前可用状态：

```bash
cd /home/deck/gpd-winmini-touchpad
./scripts/backup.sh
```

备份默认保存在 `/home/deck/gpd-winmini-touchpad-backups/<时间戳>/`，包含：

- 当前 InputPlumber 配置
- 官方 `.bak` 配置
- 独立助手脚本和 systemd 服务
- KDE 触控板设置 `kcminputrc`
- `/etc/inputplumber/devices.d/` 中现有 YAML
- 系统版本、服务状态和 md5 清单 `manifest.txt`

### 更新后（恢复本方案）

更新完成并进入系统后运行：

```bash
cd /home/deck/gpd-winmini-touchpad
sudo ./scripts/apply.sh
./scripts/verify.sh
```

`apply.sh` 会：

1. 备份当前系统中的旧文件到 `/home/deck/gpd-winmini-touchpad-backups/<时间戳>/`
2. 检查并移走 `/etc/inputplumber/devices.d/` 中匹配 `G1617-01` 或文件名含 `gpd_winmini` 的重复 YAML
3. 暂时执行 `steamos-readonly disable`，安装配置、助手和 systemd 服务，再恢复 `steamos-readonly enable`（脚本退出时会自动恢复只读）
4. 重启 `inputplumber` 和 `gpd-touchpad-tap-helper.service`
5. 对 `HTIX5288` 触控板的 evdev/hidraw 节点触发 udev 并确保权限不是 `000`
6. 打印服务状态和备份位置

如果系统提示 `steamos-readonly` 状态异常，可以手动执行：

```bash
steamos-readonly status
sudo steamos-readonly enable
```

### 只读根文件系统说明

SteamOS 默认启用只读保护。`apply.sh` 使用 `steamos-readonly disable` / `enable` 包裹安装，并通过 `trap` 确保异常退出时也会尝试恢复 `enable`。脚本不会停用 InputPlumber，只是正常 `systemctl restart`，重启期间手柄会短暂重新枚举。

## 独立助手行为说明

助手文件：`helper/gpd-touchpad-tap-helper.py`

- 仅在 `/proc` 中检测到 `gamescope` / `gamescope-wl` 进程时打开触控板 evdev；
- 触控板节点通过 sysfs 名称匹配 `HTIX5288` + `Touchpad` 自动查找，不固定依赖 `event9` 编号；
- 桌面模式自动关闭触控板 fd 和 uinput 设备，保持空闲；
- 游戏模式通过 uinput 创建名为 `GPD Win Mini Tap Helper` 的鼠标设备，只发送 `BTN_LEFT` / `BTN_RIGHT`；
- 手势参数（在脚本顶部）：

```python
CLICK_DELAY = 0.150          # 单指轻触最大时长
RELEASE_DELAY = 0.180        # 第一次轻触按压保持时间（使双击第二下延续为拖动）
DOUBLE_TAP_DELAY = 0.350     # 第一次轻触后允许开始双击拖动的时间窗口
TWO_FINGER_TAP_DELAY = 0.250 # 双指轻触右键最大时长
RIGHT_RELEASE_DELAY = 0.050  # 右键按下到释放的时间
TAP_DISTANCE_NORM = 100.0 / 2559.0 # 轻触最大移动距离（按坐标范围缩放）
```

修改参数后需要重新运行 `sudo ./scripts/apply.sh` 才会更新 `/etc` 中的助手并重启服务。

## 验证与排查

### 检查状态

```bash
cd /home/deck/gpd-winmini-touchpad
./scripts/verify.sh
```

重点检查：

- InputPlumber 配置不包含 `093A` / `0255` / `HTIX5288`，不包含 `touchpad` target；
- InputPlumber 源设备不包含 `/dev/hidraw3`、`/dev/input/event8`、`/dev/input/event9`；
- `inputplumber` 和 `gpd-touchpad-tap-helper.service` 均 `active`；
- 游戏模式下存在 `GPD Win Mini Tap Helper` uinput 设备；
- `steamos-readonly status` 为 `enabled`。

### 查看日志

```bash
journalctl -u gpd-touchpad-tap-helper.service -b --no-pager | tail -80
journalctl -u inputplumber -b --no-pager | tail -80
```

助手运行时日志包含 `touch start`、`drag start`、`BTN_LEFT press/release`、`BTN_RIGHT press/release`、`multi-finger touch -> suppress` 等，便于确认手势状态机。如果不需要详细日志，可以把脚本中的 `logging.basicConfig(level=logging.INFO)` 改为 `logging.WARNING` 后重新运行 `apply.sh`。

### 常见问题

1. **游戏模式没有点击**  
   确认 `gpd-touchpad-tap-helper.service` 为 `active`，并且当前处于 gamescope 模式；查看日志是否有 `Opened /dev/input/eventX (HTIX5288:00 093A:0255 Touchpad), created uinput device`。

2. **触控板节点权限为 `000`**  
   通常是之前 InputPlumber 接管触控板留下的隐藏状态。重新运行 `sudo ./scripts/apply.sh`，脚本会触发 udev 并恢复权限；也可以直接重启设备。

3. **InputPlumber 更新后重新出现触控板行为/桌面异常**  
   说明官方配置被恢复，运行 `sudo ./scripts/apply.sh` 重新写入本方案配置。

4. **`/etc/inputplumber/devices.d/` 有重复配置**  
   运行 `verify.sh` 会提示；`apply.sh` 会把匹配 `G1617-01` 或文件名含 `gpd_winmini` 的 YAML 移到备份目录的 `duplicates/` 下，然后重新安装主配置。

5. **只想临时移除独立助手**  
   运行：

```bash
sudo /home/deck/gpd-winmini-touchpad/scripts/uninstall.sh
```

   这不会改动 InputPlumber 配置，触控板仍然保持独立内核设备；桌面模式正常，游戏模式将只剩光标移动。

6. **卸载并恢复某个 InputPlumber 配置备份**

```bash
sudo /home/deck/gpd-winmini-touchpad/scripts/uninstall.sh \
  --restore-config /home/deck/gpd-winmini-touchpad-backups/<时间戳>/50-gpd_winmini.yaml
```

   如需恢复到官方原始带触控板配置，可指定：

```bash
sudo /home/deck/gpd-winmini-touchpad/scripts/uninstall.sh \
  --restore-config /home/deck/gpd-winmini-touchpad/config/50-gpd_winmini.yaml.official-original
```

## 为什么不用原始 InputPlumber 触控板配置

官方 `50-gpd_winmini.yaml` 通过 HIDRAW source 让 InputPlumber 驱动 `093A:0255`，并在内部实现 tap-to-click。但该驱动只跟踪单指，接管后桌面模式失去内核原生多指/手势行为，且之前需要额外 blocked evdev 隐藏内核节点。最终采用“让触控板完全脱离 InputPlumber + 游戏模式独立按键助手”的方式，两边互不干扰。

gamescope 3.16.30.1+ 没有调用 `libinput_device_config_tap_set_enabled`，其 `touch_click_mode` / `--default-touch-mode` 只作用于触摸屏触摸事件，不适用于触控板，因此需要独立助手提供轻触点击。

## 已知限制

- 助手依赖 `python3` 的 `evdev` 模块（当前 SteamOS 已自带；`apply.sh` 会检查）。
- 助手只在检测到 `gamescope` 进程时工作；如果未来 SteamOS 修改游戏会话进程名，需要同步调整 `gamescope_running()`。
- 当前实现支持单指轻触、双击保持拖动、双指轻触右键；单指长按后直接拖动不是当前默认手势。
- InputPlumber 和 SteamOS 升级可能改变内部行为；升级后先运行 `verify.sh`，必要时更新本包中的配置和助手脚本。
