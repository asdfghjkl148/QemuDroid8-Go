#!/usr/bin/env bash
# 在 Linux 上用 Google Android Emulator 启动裁剪后的镜像（仅用于验证管线，不参与 iOS 构建）
#
# 用法: ./run_android_emulator.sh <镜像目录> [x86_64|arm64]
# 依赖: Android SDK 的 emulator + platform-tools；ANDROID_SDK_ROOT 指向 SDK 根目录
#
# 实测备注（2026-12，云主机 2C/4G 无 KVM）：
#  * x86_64 镜像在没有 /dev/kvm 时默认报 "x86_64 emulation currently requires hardware acceleration"，
#    设置 ANDROID_I_WANT_MY_TCG=yes 可以强制 TCG 软件模拟（慢，但能开机，约 1~2 分钟进桌面）。
#  * 如果 AVD 目录放在 FUSE/网络挂载上，qemu 会报 'Failed to get "write" lock'，把 AVD 放到 /tmp 或本地 ext4 即可。
#  * arm64 镜像：emulator 37.x 在 x86_64 宿主上直接拒绝（"System image must match the host architecture"），
#    需要 Apple Silicon / ARM Linux 宿主，或交给 iOS 端（M2）验证。
set -euo pipefail

IMG_DIR="${1:?用法: run_android_emulator.sh <镜像目录> [x86_64|arm64]}"
ABI="${2:-x86_64}"
SDK="${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}"
AVD_HOME="${AVD_HOME_OVERRIDE:-/tmp/qdroid_avd}"
AVD_NAME="qdroid_${ABI}"
EMU="$SDK/emulator/emulator"

[ -x "$EMU" ] || { echo "找不到 emulator: $EMU（先安装 Android SDK emulator）"; exit 1; }

mkdir -p "$AVD_HOME/$AVD_NAME.avd"
cat > "$AVD_HOME/$AVD_NAME.ini" <<EOF
avd.ini.encoding=UTF-8
path=$AVD_HOME/$AVD_NAME.avd
path.rel=avd/$AVD_NAME.avd
target=android-27
EOF

if [ "$ABI" = "x86_64" ]; then
  ARCH=x86_64
else
  ARCH=arm64
fi

cat > "$AVD_HOME/$AVD_NAME.avd/config.ini" <<EOF
AvdId=$AVD_NAME
PlayStore.enabled=false
abi.type=$ABI
avd.ini.displayname=$AVD_NAME
avd.ini.encoding=UTF-8
disk.dataPartition.size=512M
fastboot.forceColdBoot=yes
hw.accelerometer=yes
hw.audioInput=yes
hw.battery=yes
hw.cpu.arch=$ARCH
hw.cpu.ncore=2
hw.gpu.enabled=yes
hw.gpu.mode=swiftshader_indirect
hw.keyboard=yes
hw.lcd.density=240
hw.lcd.height=720
hw.lcd.width=1280
hw.mainKeys=no
hw.ramSize=1024
hw.sdCard=no
image.sysdir.1=$IMG_DIR
tag.display=Default Android System Image
tag.id=default
vm.heapSize=128
EOF

export ANDROID_SDK_ROOT="$SDK" ANDROID_HOME="$SDK"
export ANDROID_AVD_HOME="$AVD_HOME" ANDROID_EMULATOR_HOME="$AVD_HOME"
# 无 KVM 时允许 TCG 硬顶（x86_64）
export ANDROID_I_WANT_MY_TCG="${ANDROID_I_WANT_MY_TCG:-yes}"

echo "AVD: $AVD_HOME/$AVD_NAME.avd  (image: $IMG_DIR)"
echo "启动中（-no-window 无窗口；如需看画面去掉 -no-window）…"
exec "$EMU" -avd "$AVD_NAME" \
  -sysdir "$IMG_DIR" \
  -no-window -no-audio -no-boot-anim -no-snapshot \
  -gpu swiftshader_indirect \
  -accel off \
  -memory 1024 -cores 2 \
  "$@"