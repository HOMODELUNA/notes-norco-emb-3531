# EMB-3531 USB 键盘支持（1204）

日期：2026-12-04
板卡：NORCO EMB-3531（RK3399，2 GB LPDDR3，eMMC 14.7 GiB）
起始内核：`6.18.24-emb3531`，`# CONFIG_HID_SUPPORT is not set`（整个 HID 子系统关闭）
目标内核：`6.18.24-emb3531`（同版本串，仅新增 HID 模块，**Image 未改动**）

## 结论

| 项目 | 结果 |
| --- | --- |
| 根因 | 内核 HID 总开关 `CONFIG_HID_SUPPORT` 关闭，`usbhid` 不存在 |
| 修复方式 | 启用 HID 并以模块方式编译，安装后 `modprobe usbhid` |
| 是否重编 Image | 否（HID 全部为 `=m`，Image 保持 2026-12-03 16:10 的原文件） |
| 是否需要重启 | 否，装机后直接 `modprobe` 即可 |
| 键盘绑定 | 成功，两个接口 `Driver=usbhid`，生成 `event0`/`event1`/`event2` |
| 遗留问题 | 键盘仍每 10~30 s 被 Hub 复位一次（`disabled by hub (EMI?)`），见第 6 节 |

一句话：**SATA、Hub、供电都没问题，键盘不能用的唯一原因是这块板子的 headless 内核从来没编过 HID**。补上 `HID_SUPPORT / HID / HID_GENERIC / USB_HID / INPUT_EVDEV` 即通。

---

## 1. 现象与定位

### 1.1 表面现象

- USB3-SATA 转接器正常：`Bus 008` SuperSpeed，`usb-storage` 绑定。
- USB 键盘插在同一 GenesysLogic Hub 的 USB2.0 侧：`lsusb -t` 显示

```
/:  Bus 007.Port 001: ... Driver=xhci-hcd/1p, 480M
    |__ Port 001: Dev 002, Class=Hub, Driver=hub/4p, 480M
        |__ Port 004: Dev 023, Class=Human Interface Device, Driver=[none], 1.5M
        |__ Port 004: Dev 023, Class=Human Interface Device, Driver=[none], 1.5M
```

`usb-devices` 能完整读出键盘描述符（`1a2c:6003 SEMICO USB Keyboard`，`Ver=1.10`，`Spd=1.5`），
但两个 HID 接口都是 `Driver=(none)`，没有 `/dev/input/eventX`，按键无反应。

### 1.2 决定性证据

在板上（`luna-emb`）执行：

```bash
lsmod | grep -i hid
ls -l /sys/bus/usb/drivers/usbhid/
ls /lib/modules/$(uname -r)/kernel/drivers/hid/
zcat /proc/config.gz | grep -iE 'CONFIG_HID|CONFIG_USB_HID|CONFIG_INPUT_EVDEV'
```

输出：

```
（lsmod 无任何 hid 项）
ls: cannot access '/sys/bus/usb/drivers/usbhid/': No such file or directory
ls: cannot access '/lib/modules/6.18.24-emb3531/kernel/drivers/hid/': No such file or directory
# CONFIG_INPUT_EVDEV is not set
# CONFIG_HID_SUPPORT is not set
CONFIG_INPUT=y
```

`HID_SUPPORT` 是 `drivers/hid/Kconfig` 里的 `menuconfig` 总开关，关着时 `HID` / `HID_GENERIC` / `USB_HID` 在配置里根本不出现。所以不是“驱动加载失败”，而是**驱动根本不存在**。

### 1.3 排除项

| 怀疑点 | 结论 |
| --- | --- |
| SATA 适配器 / xHCI 控制器 | 正常，`usb-storage` 在 `Bus 008` 工作 |
| Hub 供电 | Hub 有外接电源，且 4 口 2.0 半边正常枚举键盘 |
| 键盘硬件 | 能读到完整描述符、`bcdUSB=1.10`、配置能设上 |
| 线材 / 信号 | 见第 6 节，是另一个独立问题 |

---

## 2. 内核配置

### 2.1 基线选择

基线用**当前运行内核对应的构建树配置** `kernel-out/.config`（2026-12-03 15:19），
而不是仓库里更旧的 `host-build-out/config-6.18.24-emb3531`（2026-11-23）。
这样 `LOCALVERSION`、`SMP`、`PREEMPT`、`MODULE_UNLOAD` 都不变，vermagic 与原内核一致。

先备份：

```bash
cp -a /mnt/raid/src/test-img/kernel-out/.config \
      /mnt/raid/src/test-img/kernel-out/.config.bak-20261203-165014
```

### 2.2 修改配置

```bash
cd /mnt/raid/src/test-img/kernel/linux-6.18.24

./scripts/config --file /mnt/raid/src/test-img/kernel-out/.config \
  -e HID_SUPPORT -m HID -m HID_GENERIC -m USB_HID -m INPUT_EVDEV

make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     O=/mnt/raid/src/test-img/kernel-out olddefconfig
```

最终生效的关键项：

| 选项 | 值 | 作用 |
| --- | --- | --- |
| `CONFIG_HID_SUPPORT` | `y` | **根因所在**，HID 子系统总开关 |
| `CONFIG_HID` | `m` | HID 总线核心（`hid.ko`） |
| `CONFIG_HID_GENERIC` | `m` | 通用 HID 驱动（`hid-generic.ko`），键盘/鼠标靠它 |
| `CONFIG_USB_HID` | `m` | USB HID 传输层（`usbhid.ko`） |
| `CONFIG_INPUT_EVDEV` | `m` | `/dev/input/eventX`（`evdev.ko`） |

`CONFIG_INPUT=y` 原本就有，不用改。未启用 `CONFIG_USB_HIDDEV`（raw hiddev 不需要）。

> 注意：只把 `HID` / `USB_HID` 设成 `y/m` 而 `HID_SUPPORT` 仍是 `n` 是无效的，
> 必须先过 `HID_SUPPORT` 这道门。

---

## 3. 编译

板上已装 `aarch64-linux-gnu-gcc`，沿用交叉工具链前缀（与构建脚本一致）：

```bash
cd /mnt/raid/src/test-img/kernel/linux-6.18.24

export ARCH=arm64
export CROSS_COMPILE=aarch64-linux-gnu-
export TMPDIR=/var/tmp          # 避免编译临时目录问题

make O=/mnt/raid/src/test-img/kernel-out -j"$(nproc)" modules
```

只编 `modules`，不编 `Image`。产物：

| 文件 | 大小 | 说明 |
| --- | --- | --- |
| `drivers/hid/hid.ko` | 335,848 B | HID 核心 |
| `drivers/hid/hid-generic.ko` | 7,448 B | 通用 HID |
| `drivers/hid/usbhid/usbhid.ko` | 40,784 B | USB HID 传输层 |
| `drivers/input/evdev.ko` | 26,080 B | 输入事件接口 |

vermagic 校验（与运行内核一致）：

```
vermagic: 6.18.24-emb3531 SMP preempt mod_unload aarch64
```

`CONFIG_MODVERSIONS is not set`，所以没有符号 CRC 问题，模块可直接插入当前 Image。
`kernel-out/arch/arm64/boot/Image` 时间戳仍为 2026-12-03 16:10，**确实没有重编 Image**。

---

## 4. 安装与加载

```bash
cd /mnt/raid/src/test-img/kernel/linux-6.18.24

sudo make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
  O=/mnt/raid/src/test-img/kernel-out \
  INSTALL_MOD_PATH=/ modules_install

sudo /sbin/depmod -a 6.18.24-emb3531

sudo /sbin/modprobe -v usbhid
sudo /sbin/modprobe -v evdev
```

安装后的文件：

```
/lib/modules/6.18.24-emb3531/kernel/drivers/hid/hid.ko
/lib/modules/6.18.24-emb3531/kernel/drivers/hid/hid-generic.ko
/lib/modules/6.18.24-emb3531/kernel/drivers/hid/usbhid/usbhid.ko
/lib/modules/6.18.24-emb3531/kernel/drivers/input/evdev.ko
```

`modules.dep` 依赖关系：

```
kernel/drivers/hid/hid-generic.ko: kernel/drivers/hid/hid.ko
kernel/drivers/hid/usbhid/usbhid.ko: kernel/drivers/hid/hid.ko
kernel/drivers/input/evdev.ko:
```

`modules.alias` 已生成，插键盘时可由 udev/kmod 自动加载：

```
alias usb:v*p*d*c*dsc*dp*ic03isc*ip*in* usbhid
```

加载后：

```
hid                    200704  2 usbhid,hid_generic
usbhid                  24576  0
hid_generic             12288  0
evdev                   20480  3
```

---

## 5. 验证

### 5.1 USB 绑定

```
/:  Bus 007.Port 001: ... Driver=xhci-hcd/1p, 480M
    |__ Port 001: Dev 002, Class=Hub, Driver=hub/4p, 480M
        |__ Port 004: Dev 100, If 0, Class=Human Interface Device, Driver=usbhid, 1.5M
        |__ Port 004: Dev 100, If 1, Class=Human Interface Device, Driver=usbhid, 1.5M
```

### 5.2 输入设备

```
$ cat /proc/bus/input/devices
I: Bus=0003 Vendor=1a2c Product=6003 Version=0110
N: Name="SEMICO USB Keyboard"
H: Handlers=sysrq kbd leds event0

I: Bus=0003 Vendor=1a2c Product=6003 Version=0110
N: Name="SEMICO USB Keyboard Consumer Control"
H: Handlers=kbd event1

I: Bus=0003 Vendor=1a2c Product=6003 Version=0110
N: Name="SEMICO USB Keyboard System Control"
H: Handlers=kbd event2
```

`/dev/input/by-id/`：

```
usb-SEMICO_USB_Keyboard-event-if01 -> ../event1
usb-SEMICO_USB_Keyboard-event-kbd  -> ../event0
```

### 5.3 dmesg

```
input: SEMICO USB Keyboard as /devices/platform/usb@fe900000/fe900000.usb/xhci-hcd.3.auto/usb7/7-1/7-1.4/7-1.4:1.0/.../input/input66
hid-generic 0003:1A2C:6003.002D: input: USB HID v1.10 Keyboard [SEMICO USB Keyboard] on usb-xhci-hcd.3.auto-1.4/input0
input: SEMICO USB Keyboard Consumer Control as .../input67
input: SEMICO USB Keyboard System Control as .../input68
hid-generic 0003:1A2C:6003.002E: input: USB HID v1.10 Device [SEMICO USB Keyboard] on usb-xhci-hcd.3.auto-1.4/input1
```

键盘在 `event0` 上可正常出键码。

---

## 6. 遗留问题：键盘仍周期性掉线

HID 绑定后键盘“能用”，但 `dmesg` 显示它仍每 10~30 s 被复位一次，设备号持续增长（已到 100）：

```
usb 7-1-port4: disabled by hub (EMI?), re-enabling...
usb 7-1.4: USB disconnect, device number 99
usb 7-1.4: new low-speed USB device number 100 using xhci-hcd
input: SEMICO USB Keyboard as .../input66
...
```

即：**每次复位后 usbhid 重新绑定，键盘在两次复位之间可用，但会周期性失去响应**。
这是与“缺驱动”独立的第二个问题，尚未解决。

已知条件：

| 项 | 值 |
| --- | --- |
| 控制器 | `xhci-hcd.3.auto`（`usb@fe900000` 的第二路 xHCI） |
| Hub | GenesysLogic `05e3:0610` USB2.0 Hub（MTT），带外接电源 |
| 键盘 | `1a2c:6003` SEMICO，low-speed 1.5 Mbps，`MxPwr=100mA` |
| 同一 Hub 的 3.0 侧 | `05e3:0612`，SATA `152d:a562` 正常 |
| 早前日志 | 还出现过 `error -71`、`Device not responding to setup address` |

怀疑方向（按概率）：

1. 该 Genesys 2.0 Hub 的 TT 对低速设备兼容性差；
2. xHCI 控制器 2.0 侧对低速设备经 Hub 的枚举不稳；
3. 键盘自身/线材问题。

后续可做的对比实验（用 `dmesg -w` 观察）：

1. 键盘直插 xHCI 根端口（`Bus 007` 根 hub 只有 1 口）；
2. 键盘插到 `Bus 002` 的 `1a40:0101 USB 2.0 Hub [MTT]`（现挂 RTL8188EU，工作正常）；
3. 键盘插板载 EHCI/OHCI 口；
4. 同一键盘插别的电脑；
5. 内核参数 `usbcore.autosuspend=-1 usbcore.old_scheme_first=1`。

---

## 7. 开机持久化

当前只做到“本次开机可用”：

- 模块已装进 `/lib/modules/6.18.24-emb3531`，`depmod` 已生成 alias；
- 插拔键盘时 udev/kmod 可自动 `modprobe usbhid`；
- **但尚未写 `/etc/modules-load.d/`**，冷启动时是否自动加载取决于 udev 是否处理键盘这项。

建议补上（已验证可用后）：

```bash
printf '%s\n' hid_generic usbhid evdev | sudo tee /etc/modules-load.d/usbhid.conf
```

更彻底的做法是把这 5 项改为 built-in（`=y`），重编 `Image modules dtbs`，
再按现有 `l` 标签方式安装并重启：

```bash
./scripts/config --file /mnt/raid/src/test-img/kernel-out/.config \
  -e HID_SUPPORT -e HID -e HID_GENERIC -e USB_HID -e INPUT_EVDEV
make ARCH=arm64 O=/mnt/raid/src/test-img/kernel-out -j"$(nproc)" Image modules dtbs
```

> 运行中的 Image 里仍然是 `# CONFIG_HID_SUPPORT is not set`（`zcat /proc/config.gz` 可证），
> 现在能工作完全靠外部 `.ko`。以后若重编 Image，**务必确认 `kernel-out/.config` 里这几项没被覆盖**。

---

## 8. 踩坑记录

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `Driver=(none)` 但设备描述符完整 | 内核没编 HID，不是绑定失败 | 看 `/proc/config.gz` 的 `HID_SUPPORT` |
| 只设 `CONFIG_HID=y` 无效 | `HID_SUPPORT` 总开关仍是 `n`，选项不出现 | 必须同时 `-e HID_SUPPORT` |
| `cat /sys/bus/usb/drivers/usbhid/` 无输出 | 对目录 `cat` 报 `Is a directory` 且被 `2>/dev/null` 吞掉 | 用 `ls -l` |
| 在一台机器上查不到问题 | 命令误跑在另一台桌面机 `luna-desktop-debian` 上 | 确认 `hostname` 是 `luna-emb` |
| `host-build-kernel.sh config` 无法用 | 引用的 `emb3531-headless-sdk/patches/kernel/emb3531_headless_defconfig` 不存在 | 直接改 `kernel-out/.config`，不要跑 `config` 子命令 |
| 基线配置该用哪份 | `host-build-out/config-6.18.24-emb3531` 较旧（BTRFS 是模块，现运行是内置） | 用 `kernel-out/.config`（产出运行内核的那份） |

---

## 附录：本次改动清单

| 路径 | 改动 |
| --- | --- |
| `kernel-out/.config` | `HID_SUPPORT=y`、`HID=m`、`HID_GENERIC=m`、`USB_HID=m`、`INPUT_EVDEV=m` |
| `kernel-out/.config.bak-20261203-165014` | 修改前备份 |
| `kernel-out/drivers/hid/{hid,hid-generic}.ko` | 新编 |
| `kernel-out/drivers/hid/usbhid/usbhid.ko` | 新编 |
| `kernel-out/drivers/input/evdev.ko` | 新编 |
| `/lib/modules/6.18.24-emb3531/kernel/drivers/hid/*` | 已安装 |
| `/lib/modules/6.18.24-emb3531/kernel/drivers/input/evdev.ko` | 已安装 |
| `kernel-out/arch/arm64/boot/Image` | **未改动**（2026-12-03 16:10） |