#!/usr/bin/env bash
# QemuDroid8-Go —— 在普通 Linux 主机（QEMU system-aarch64 6.2）上用 `virt` 机器
# 启动裁剪后的 Android 8.1 Go 镜像（已验证的真实启动脚本）。
#
# 已验证结果（2026-12-20，qemu-system-aarch64 6.2.0，2 vCPU / 1024M）：
#   - 内核 3.18.94+ 正常启动
#   - init 首阶段：通过 DT fstab 挂载 /system(vda1) 与 /vendor(vdd1)
#   - SELinux 策略从 /vendor/etc/selinux/precompiled_sepolicy 加载（permissive）
#   - init 第二阶段启动，属性区 /dev/__properties__ 初始化成功
#   - servicemanager / logd / vold / netd / adbd / zygote / surfaceflinger 等拉起
#   - 图形栈已打通（2026-12-20 晚）：virt-patched.dtb 增加 simple-framebuffer 节点
#     （显存 = 0x50000000 处 1280x720x32 的保留内存）+ vendor 注入 SwiftShader 后，
#     SurfaceFlinger 以 Google SwiftShader (OpenGL ES 3.0) 初始化成功，
#     实测到达 sys.boot_completed=1，并渲染出 Launcher 与 Settings 界面
#     （截图见 docs/screenshots/virt-*.png）。
#   - 画面导出：QEMU monitor `pmemsave 0x50000000 3686400 fb.raw`（BGRA8888）。
#
# 用法： tools/run_qemu_virt.sh <镜像目录> [内存MB]
#   <镜像目录> 为 tools/build_image.sh 的产物目录（含 kernel-ranchu、ramdisk.img、
#   system.img、vendor.img、userdata.img，以及本脚本生成的 cache.img）

set -euo pipefail

DIR="${1:-out/QemuDroid8-Go-arm64}"
MEM="${2:-1024}"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${TMPDIR:-/tmp}/qemudroid8-virt"

mkdir -p "$WORK"

# 1) 分区改名：内核 uevent 只上报 GPT 分区名（PARTNAME），init 首阶段的 fstab
#    却按 /dev/block/vda1、vdd1 去等 —— 所以把 system.img / vendor.img 的
#    GPT 分区名改成 vda1 / vdd1。
if [ ! -f "$WORK/sys-vda1.img" ]; then
  cp "$DIR/system.img" "$WORK/sys-vda1.img"
  python3 "$HERE/rename_gpt.py" "$WORK/sys-vda1.img" vda1
fi
if [ ! -f "$WORK/ven-vdd1.img" ]; then
  cp --sparse=always "$DIR/vendor.img" "$WORK/ven-vdd1.img"
  # 老版本镜像里没有 SwiftShader —— 这里幂等补注入（已注入则脚本直接跳过）
  bash "$HERE/inject_swiftshader.sh" "$WORK/ven-vdd1.img"
  python3 "$HERE/rename_gpt.py" "$WORK/ven-vdd1.img" vdd1
fi

# 2) cache.img：镜像包里没有 cache，自己建一个 64M 空 ext4
if [ ! -f "$WORK/cache.img" ]; then
  truncate -s 64M "$WORK/cache.img"
  mke2fs -t ext4 -F -q "$WORK/cache.img"
fi

# 3) userdata.img：裁出来的 userdata 只剩 21 个空闲块，init 在 post-fs-data
#    阶段 mkdir 全部 ENOSPC，zygote 随后因 /data/dalvik-cache 缺失 abort。
#    所以这里必须先 e2fsck + 扩容（第一次运行时做）。
if [ ! -f "$WORK/userdata-big.img" ]; then
  cp "$DIR/userdata.img" "$WORK/userdata-big.img"
  e2fsck -f -y "$WORK/userdata-big.img" >/dev/null 2>&1 || true
  truncate -s 512M "$WORK/userdata-big.img"
  resize2fs "$WORK/userdata-big.img" >/dev/null
fi

# 4) 设备挂载顺序（QEMU 6.2 virtio-mmio 的实际探测顺序与 -device 书写顺序相反）：
#    vda=vendor / vdb=cache / vdc=userdata / vdd=system
#    这样内核里才会是 vda1=system、vdd1=vendor，与 DT fstab 对上。
exec qemu-system-aarch64 \
  -M virt -cpu cortex-a53 -smp 2 -m "$MEM" \
  -kernel "$DIR/kernel-ranchu" \
  -initrd "$DIR/ramdisk.img" \
  -dtb "$HERE/virt-patched.dtb" \
  -append "console=ttyAMA0 earlycon=pl011,0x09000000 androidboot.hardware=ranchu androidboot.selinux=permissive qemu=1 loglevel=7" \
  -drive if=none,id=vendord,format=raw,file="$WORK/ven-vdd1.img" \
  -device virtio-blk-device,drive=vendord \
  -drive if=none,id=userdatad,format=raw,file="$WORK/userdata-big.img" \
  -device virtio-blk-device,drive=userdatad \
  -drive if=none,id=cached,format=raw,file="$WORK/cache.img" \
  -device virtio-blk-device,drive=cached \
  -drive if=none,id=systemd,format=raw,file="$WORK/sys-vda1.img" \
  -device virtio-blk-device,drive=systemd \
  -nographic -no-reboot