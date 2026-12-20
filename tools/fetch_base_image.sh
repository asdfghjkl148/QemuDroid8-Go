#!/usr/bin/env bash
# 下载 Google 官方 AOSP Android 8.1 (API 27) 模拟器镜像（非 GMS，默认 default tag）
# 用法: ./fetch_base_image.sh [输出目录]   （默认 base/arm64-v8a）
# 环境变量 ABI=arm64|x86_64 可切换架构（x86_64 仅用于在 PC 上验证管线）
set -euo pipefail
cd "$(dirname "$0")/.."
ABI="${ABI:-arm64}"

if [ "$ABI" = "arm64" ]; then
  URL="https://dl.google.com/android/repository/sys-img/android/arm64-v8a-27_r02.zip"
  SHA1="e014473ac510cc9d8e9b412826332923277fa827"
  OUT="${1:-base/arm64-v8a}"
  INNER="arm64-v8a"
elif [ "$ABI" = "x86_64" ]; then
  URL="https://dl.google.com/android/repository/sys-img/android/x86_64-27_r01.zip"
  SHA1="2878261011a59ca3de29dc5b457a495fdb268d60"
  OUT="${1:-base/x86_64}"
  INNER="x86_64"
else
  echo "不支持的 ABI: $ABI (可选 arm64 / x86_64)"; exit 1
fi

mkdir -p "$OUT"
if [ -f "$OUT/.complete" ]; then
  echo "已存在: $OUT (跳过下载)"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "==> 下载 $URL"
curl -L --fail --retry 3 -o "$TMP/img.zip" "$URL"
echo "$SHA1  $TMP/img.zip" | sha1sum -c -
unzip -q -o "$TMP/img.zip" "$INNER/*" -d "$TMP/x"
cp -rf "$TMP/x/$INNER/." "$OUT/"
touch "$OUT/.complete"
echo "==> 完成: $OUT"
ls -la "$OUT"