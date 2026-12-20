#!/usr/bin/env bash
# 给官方 arm64 vendor.img 注入 SwiftShader（CPU 软件 GLES 2/3）驱动
#
# 背景：AOSP 8.1 的 arm64 官方镜像里 vendor/lib64/egl 只有 emulation 驱动
#      （libEGL_emulation / libGLESv2_emulation，需要 emulator host 的 goldfish
#      GLES 通道）。上游 QEMU 的 virt 机没有该通道，SurfaceFlinger 起不来。
#      当 ro.kernel.qemu.gles=2 时，系统的 libEGL 会去 dlopen
#      /vendor/lib64/egl/lib{GLES,EGL}_swiftshader.so —— 只要把这两个（加
#      GLESv1 的）库放进镜像即可在通用 QEMU 上用 CPU 渲染（实测可到桌面）。
#
# 库的来源：Google 官方 API 29 google_apis arm64-v8a 系统镜像的 vendor.img 内
#      /lib64/egl/lib{EGL,GLESv2,GLESv1_CM}_swiftshader.so（Apache-2.0，
#      SwiftShader 4.x）。它是 Android 10 工具链编的，只引用了一个 8.1 缺失的
#      libc++ 符号 std::string::~basic_string() D2 —— 已把 .dynstr 里的符号名
#      等价改成 8.1 已有的 D1（两者实现相同），见 tools/vendor-overlay/README.md。
#
# 用法: tools/inject_swiftshader.sh <vendor.img> [输出 vendor.img]
#       （原地修改时省略第二个参数；镜像必须是带 1 MiB 偏移的 GPT 镜像）
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="${1:?用法: inject_swiftshader.sh <vendor.img> [out.img]}"
DST="${2:-$SRC}"
OVERLAY="$HERE/vendor-overlay/swiftshader-arm64"
OFFSET=1048576   # GPT 首分区（ext4）偏移

for f in libEGL_swiftshader.so libGLESv2_swiftshader.so libGLESv1_CM_swiftshader.so; do
  [ -f "$OVERLAY/$f" ] || { echo "缺少 $OVERLAY/$f"; exit 1; }
done

if [ "$SRC" != "$DST" ]; then
  cp --sparse=always "$SRC" "$DST"
fi

DEV="$DST?offset=$OFFSET"

# 老版本脚本把 libGLES_swiftshader.so 指到了 libGLESv2_swiftshader.so（GLES 库，
# 不含 eglGetProcAddress）→ 老式 libEGL 加载器会报 "can't find eglGetProcAddress()
# in EGL driver library" 并空指针崩溃。正确的是指向 libEGL_swiftshader.so。
fix_gles_alias() {
  debugfs -w -R "rm /lib64/egl/libGLES_swiftshader.so" "$DEV" >/dev/null 2>&1 || true
  debugfs -w -R "symlink /lib64/egl/libGLES_swiftshader.so libEGL_swiftshader.so" "$DEV" >/dev/null 2>&1 || true
}

if debugfs -R "stat /lib64/egl/libEGL_swiftshader.so" "$DEV" 2>/dev/null | grep -q "Inode:"; then
  fix_gles_alias
  e2fsck -fy "$DEV" >/dev/null 2>&1 || true
  echo "==> SwiftShader 已存在于 $DST，跳过注入（已校正 libGLES_swiftshader.so 软链）"
  exit 0
fi

for f in libEGL_swiftshader.so libGLESv2_swiftshader.so libGLESv1_CM_swiftshader.so; do
  debugfs -w -R "write $OVERLAY/$f /lib64/egl/$f" "$DEV" >/dev/null
  debugfs -w -R "sif /lib64/egl/$f mode 0100644" "$DEV" >/dev/null 2>&1 || true
  echo "  注入 /lib64/egl/$f"
done

# 8.1 的 libEGL 加载器会 dlopen "libGLES_<driver>.so" 并从中找全部 EGL 入口
# （eglGetDisplay / eglGetProcAddress ...），所以这个别名必须指向 libEGL_swiftshader.so。
fix_gles_alias

rc=0; e2fsck -fy "$DEV" >/dev/null 2>&1 || rc=$?
[ "$rc" -le 1 ] || { echo "e2fsck 失败: $rc"; exit 1; }
echo "==> SwiftShader 注入完成: $DST"