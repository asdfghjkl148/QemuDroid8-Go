#!/usr/bin/env bash
# QemuDroid8-Go 一键镜像管线：
#   官方 AOSP 8.1 镜像 → 切出 system ext4 → Go 风格裁剪 → 缩容 → 重建 GPT system.img
#   → 缩小 userdata.img → 输出可直接放进 iOS App / 模拟器的镜像目录 + zip 包
#
# 依赖（Linux）: e2fsprogs (debugfs/resize2fs/e2fsck), python3, curl, unzip, zip
# 用法: ./build_image.sh [输出目录]   （默认 out/QemuDroid8-Go-arm64）
# 环境变量: ABI=arm64|x86_64  (默认 arm64；x86_64 用于在 PC 模拟器上验证管线)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
ABI="${ABI:-arm64}"
OUT="${1:-out/QemuDroid8-Go-$ABI}"
BASE="base/$ABI"

for bin in debugfs resize2fs e2fsck python3 unzip zip; do
  command -v "$bin" >/dev/null || { echo "缺少依赖: $bin"; exit 1; }
done

echo "==> [1/6] 准备官方基镜像 ($ABI)"
ABI="$ABI" bash tools/fetch_base_image.sh "$BASE"

echo "==> [2/6] 从 system.img 的 GPT 分区切出 ext4"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
python3 tools/gpt_partition.py extract "$BASE/system.img" "$WORK/system_base.ext4"

echo "==> [3/6] Go Edition 风格裁剪（删预装 + low_ram 属性）"
python3 tools/trim_go_edition.py --system "$WORK/system_base.ext4" --out "$WORK/system_trim.ext4"

echo "==> [4/6] 缩容 ext4 并重建 system.img（GPT）"
cp --sparse=always "$WORK/system_trim.ext4" "$WORK/system_small.ext4"
resize2fs -M "$WORK/system_small.ext4" >/dev/null
# e2fsck 返回 1 = 已修复错误（正常），>1 才是失败
rc=0; e2fsck -fy "$WORK/system_small.ext4" >/dev/null 2>&1 || rc=$?
[ "$rc" -le 1 ] || { echo "e2fsck 失败: $rc"; exit 1; }
e2fsck -fn "$WORK/system_small.ext4" >/dev/null 2>&1 || { echo "system 文件系统仍不干净"; exit 1; }
mkdir -p "$OUT"
python3 tools/gpt_partition.py repack "$BASE/system.img" "$WORK/system_small.ext4" "$OUT/system.img"
debugfs -R "dump /build.prop $OUT/build.prop" "$WORK/system_small.ext4" >/dev/null 2>&1 || true

echo "==> [5/6] 缩小 userdata.img，拷贝其余组件"
cp --sparse=always "$BASE/userdata.img" "$WORK/userdata_small.img"
resize2fs -M "$WORK/userdata_small.img" >/dev/null
rc=0; e2fsck -fy "$WORK/userdata_small.img" >/dev/null 2>&1 || rc=$?
[ "$rc" -le 1 ] || { echo "e2fsck(userdata) 失败: $rc"; exit 1; }
cp "$WORK/userdata_small.img" "$OUT/userdata.img"
cp -f "$BASE/kernel-ranchu" "$BASE/ramdisk.img" "$BASE/vendor.img" "$BASE/encryptionkey.img" \
      "$BASE/source.properties" "$BASE/advancedFeatures.ini" "$BASE/NOTICE.txt" "$OUT/"
# 给 arm64 vendor 注入 SwiftShader（CPU GLES）：通用 QEMU virt 机没有 goldfish GLES 通道，
# 没有它 SurfaceFlinger 会 abort；注入后可在普通 QEMU 上完整开机到桌面（见 docs/virt-bringup-notes.md）
if [ "$ABI" = "arm64" ]; then
  bash tools/inject_swiftshader.sh "$OUT/vendor.img"
fi
# 镜像包外层 build.prop 也同步放进 Go 属性（App 预检会读它）
if [ -f "$OUT/build.prop" ] && ! grep -q "ro.config.low_ram=true" "$OUT/build.prop"; then
  printf '\nro.config.low_ram=true\n' >> "$OUT/build.prop"
fi

echo "==> [6/6] 打包 zip"
ZIP="$(dirname "$OUT")/$(basename "$OUT").zip"
( cd "$OUT" && zip -q -r -9 "../$(basename "$ZIP")" . )
ls -la "$OUT"
echo "完成 → $OUT"
echo "打包 → $ZIP"