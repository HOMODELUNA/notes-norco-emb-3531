#!/bin/bash
# install-hdmi-kernel.sh —— 把新编内核 + HDMI 设备树 + 模块装到 eMMC
#
# 用法：
#   sudo ./install-hdmi-kernel.sh             # 只安装，default 仍为 l6（安全）
#   sudo ./install-hdmi-kernel.sh --boot-new  # 安装并把 default 切到 l7（重启进新内核）
#
# 前置：/mnt/p3 已挂载（mmcblk2p3 = 原 /boot 分区），kernel-out 编译完成
set -euo pipefail

REPO=/mnt/raid/src/test-img
OUT=$REPO/kernel-out
KDIR=$REPO/kernel/linux-6.18.24
BOOT=/mnt/p3
VER=6.18.24-emb3531
TS=$(date +%Y%m%d-%H%M%S)
BACKUP=/mnt/raid/backup/hdmi-$TS
NEWIMG=$BOOT/Image-emb3531-hdmi
NEWDTB=$BOOT/dtb/rk3399-emb3531-hdmi.dtb
CONF=$BOOT/extlinux/extlinux.conf

die(){ echo "错误: $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "请用 sudo 运行"
[ -f "$OUT/arch/arm64/boot/Image" ] || die "缺少 $OUT/arch/arm64/boot/Image"
[ -f "$REPO/host-build-out/rk3399-emb3531-hdmi.dtb" ] || die "缺少 HDMI dtb"
[ -f "$CONF" ] || die "缺少 $CONF"
mountpoint -q "$BOOT" || die "$BOOT 未挂载（应为 /dev/mmcblk2p3）"

echo "== 1/6 备份到 $BACKUP"
mkdir -p "$BACKUP"
for f in "$BOOT/Image-emb3531-btrfs" "$BOOT/dtb/rk3399-emb3531.dtb" "$CONF"; do
	[ -e "$f" ] && cp -a "$f" "$BACKUP/"
done
tar czf "$BACKUP/modules-$VER.tar.gz" -C /lib/modules "$VER"
echo "   现有 Image/dtb/extlinux + 模块已备份"

echo "== 2/6 腾出 boot 分区空间"
# boot 分区仅 55M，已用 36M。移除被 l6(btrfs 内置版) 取代的旧 Image-emb3531，
# 并把 l2..l5 的 linux 指向 btrfs 版（内核相同，差异只在 btrfs 内置/模块）
if [ -f "$BOOT/Image-emb3531" ]; then
	mv "$BOOT/Image-emb3531" "$BACKUP/Image-emb3531"
	sed -i 's#^linux /Image-emb3531$#linux /Image-emb3531-btrfs#' "$CONF"
	echo "   已移走 Image-emb3531，l2..l5 改指向 Image-emb3531-btrfs"
fi
df -h "$BOOT" | tail -1

echo "== 3/6 安装模块到 /lib/modules/$VER"
make -C "$KDIR" ARCH=arm64 O="$OUT" INSTALL_MOD_PATH=/ modules_install
depmod -a "$VER"
echo "   模块数: $(find /lib/modules/$VER -name '*.ko' | wc -l)"
/sbin/modinfo -F vermagic "/lib/modules/$VER/kernel/drivers/gpu/drm/panfrost/panfrost.ko" 2>/dev/null || true

echo "== 4/6 安装 Image 与 HDMI dtb"
install -m 644 "$OUT/arch/arm64/boot/Image" "$NEWIMG"
install -m 644 "$REPO/host-build-out/rk3399-emb3531-hdmi.dtb" "$NEWDTB"
ls -l "$NEWIMG" "$NEWDTB"

echo "== 5/6 追加 extlinux 条目 l7"
if grep -q '^label l7$' "$CONF"; then
	echo "   l7 已存在，跳过"
else
	cat >> "$CONF" <<'EOF'

label l7
 menu label Linux 6.18.24-emb3531 + DRM/HDMI (vopb + dw-hdmi) + panfrost
 linux /Image-emb3531-hdmi
 fdt /dtb/rk3399-emb3531-hdmi.dtb
 append root=/dev/mmcblk2p4 rootwait rw console=ttyS2,115200 console=tty0 net.ifnames=0 earlycon=uart8250,mmio32,0xff1a0000
EOF
	echo "   已写入 l7"
fi

echo "== 6/6 default 设置"
if [ "${1:-}" = "--boot-new" ]; then
	sed -i 's/^default .*/default l7/' "$CONF"
	echo "   default -> l7，重启即进新内核"
else
	echo "   $(grep '^default' "$CONF")（未改动）"
	echo "   要用新内核： sudo sed -i 's/^default .*/default l7/' $CONF"
	echo "   回滚：      sudo sed -i 's/^default .*/default l6/' $CONF"
fi

sync
echo
echo "完成。备份目录：$BACKUP"
echo "boot 分区："; df -h "$BOOT" | tail -1
echo "extlinux 当前条目："; grep -E '^(default|label| linux| fdt)' "$CONF"