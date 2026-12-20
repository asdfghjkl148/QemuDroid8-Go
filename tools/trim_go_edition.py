#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
QemuDroid8-Go — Android 8.1 (API 27) AOSP arm64 模拟器镜像裁剪工具
====================================================================

把 Google 官方 AOSP 8.1 arm64 模拟器系统镜像（sdk_phone_arm64，非 GMS）
按 Android Go Edition 的低内存思路裁剪：
  * 删除用不到的预装应用（音乐、邮件、相机、打印、日历、电话……）
  * 保留 桌面(Launcher3)、系统界面(SystemUI)、设置(Settings)、WebView、浏览器(Browser2)、
    媒体/存储/安装器/文件选择器 等「开机 + 上网看视频」必需组件
  * 给 /system/build.prop 追加 Go 风格低内存属性（ro.config.low_ram 等）

全程离线操作 ext4 镜像（e2fsprogs 的 debugfs），不需要 root、不需要 loop 挂载，
Linux / macOS（brew install e2fsprogs）都可以跑。

用法:
    python3 tools/trim_go_edition.py \
        --system system.ext4 \
        --build-prop build.prop \
        --out out/system.ext4
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile

# ---------------------------------------------------------------------------
# 删除清单（AOSP 8.1 sdk_phone_arm64 自带的 /system/app 与 /system/priv-app）
# ---------------------------------------------------------------------------
REMOVE_APP = [
    # 多媒体/娱乐：流媒体场景不需要本地播放器、图库、相机、时钟
    "Music", "Gallery2", "Camera2", "DeskClock", "Calendar", "Email",
    "messaging", "QuickSearchBox",
    # 动态壁纸/彩蛋/示例
    "BasicDreams", "CubeLiveWallpapers", "LiveWallpapersPicker",
    "WallpaperPicker", "WallpaperBackup", "WidgetPreview", "EasterEgg",
    "EmulatorSmokeTests",
    # 打印相关
    "BuiltInPrintService", "PrintSpooler", "PrintRecommendationService",
    "HTMLViewer",
    # 输入法只留 LatinIME（英文键盘，App 内网页输入够用）
    "OpenWnn", "SoftKeyboard", "PinyinIME",
    # 计算器 / 提示 / 字典 / 其他
    "ExactCalculator", "Protips", "UserDictionaryProvider",
    "PacProcessor", "CustomLocale", "Development",
    # BookmarkProvider 保留（Browser2 的书签后端），CaptivePortalLogin 保留
]

REMOVE_PRIV_APP = [
    # 电话/短信/联系人（虚拟机没有基带，全删）
    "Dialer", "Contacts", "ContactsProvider", "TeleService", "Telecom",
    "TelephonyProvider", "MmsService", "CellBroadcastReceiver",
    "BlockedNumberProvider", "CarrierConfig", "CalendarProvider",
    # 其它可省
    "FusedLocation", "StatementService", "BackupRestoreConfirmation",
    "SharedStorageBackup", "MtpDocumentsProvider", "ProxyHandler",
    "ManagedProvisioning", "VpnDialogs", "CtsShimPrivPrebuilt",
    "SdkSetup",
]

REMOVE_APP_GLOB = [
    # CtsShimPrebuilt 之类
    "CtsShimPrebuilt",
]

# 这些是「开机 / 装 APK / 浏览网页 / 播放视频」要用的，脚本会校验它们仍然存在
KEEP_CHECK_APP = ["Browser2", "webview", "LatinIME", "ExtShared", "DownloadProviderUi"]
KEEP_CHECK_PRIV_APP = [
    "Launcher3", "SystemUI", "Settings", "SettingsProvider", "MediaProvider",
    "DownloadProvider", "DocumentsUI",
    "ExternalStorageProvider", "PackageInstaller", "InputDevices",
    "DefaultContainerService", "StorageManager", "Shell", "ExtServices",
]

# Android 8.1 Go Edition (build/target/product/go_defaults_common.mk) 风格的低内存属性
GO_PROPS = """
#
# QemuDroid8-Go: Go Edition style low-RAM tuning (appended by trim_go_edition.py)
#
ro.config.low_ram=true
ro.config.max_starting_bg=4
ro.config.avoid_gfx_accel=false
ro.sys.fw.bg_apps_limit=8
ro.sys.fw.use_trim_settings=true
ro.sys.fw.empty_app_percent=50
ro.sys.fw.trim_empty_percent=100
ro.sys.fw.trim_cache_percent=100
ro.sys.fw.trim_enable_memory=128000000
ro.product.model=QemuDroid8 Go
ro.product.device=qemu_go
"""


def run(cmd, **kw):
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, **kw)
    if p.returncode != 0:
        sys.stderr.write("CMD FAILED: %s\n%s\n" % (" ".join(cmd), p.stderr.decode("utf-8", "ignore")))
    return p.returncode, p.stdout.decode("utf-8", "ignore"), p.stderr.decode("utf-8", "ignore")


def debugfs(img, request, write=False):
    cmd = ["debugfs"]
    if write:
        cmd.append("-w")
    cmd += ["-R", request, img]
    return run(cmd)


def list_dir(img, path):
    """返回 [(name, is_dir, is_link, size)]"""
    rc, out, err = debugfs(img, 'ls -l "%s"' % path)
    entries = []
    for line in out.splitlines():
        parts = line.split(None, 8)
        if len(parts) < 9:
            continue
        inode, mode, _, _, _, size, _, _, name = parts
        if name in (".", ".."):
            continue
        try:
            m = int(mode, 8) if not mode.startswith("0") else int(mode, 8)
        except ValueError:
            continue
        entries.append((name, (m & 0o170000) == 0o040000, (m & 0o170000) == 0o120000, int(size)))
    return entries


def collect_tree(img, path):
    """递归收集要删除的 文件/符号链接 列表 和 目录 列表（后序）"""
    files, dirs = [], []
    for name, is_dir, is_link, _size in list_dir(img, path):
        child = path.rstrip("/") + "/" + name
        if is_dir:
            f, d = collect_tree(img, child)
            files += f
            dirs += d
            dirs.append(child)
        else:
            files.append(child)
    return files, dirs


def batch(cmd_lines, img):
    with tempfile.NamedTemporaryFile("w", delete=False) as tf:
        tf.write("\n".join(cmd_lines) + "\n")
        name = tf.name
    try:
        rc, out, err = run(["debugfs", "-w", "-f", name, img])
        bad = [l for l in err.splitlines() if "File not found" in l or "Is a directory" in l]
        if bad:
            print("  [debugfs 提示 %d 条，可忽略] e.g. %s" % (len(bad), bad[0]))
    finally:
        os.unlink(name)


def dir_exists(img, path):
    parent, base = path.rsplit("/", 1)
    return any(n == base for n, *_ in list_dir(img, parent or "/"))


def trim(img, remove_app, remove_priv_app):
    cmds = []
    removed = 0
    for base_dir, names in (("/app", remove_app), ("/priv-app", remove_priv_app)):
        for name in names:
            path = "%s/%s" % (base_dir, name)
            if not dir_exists(img, path):
                continue
            files, dirs = collect_tree(img, path)
            for f in files:
                cmds.append('rm "%s"' % f)
            for d in dirs:
                cmds.append('rmdir "%s"' % d)
            removed += 1
            print("  - 删除 %-40s (%d files, %d dirs)" % (path, len(files), len(dirs)))
    if cmds:
        print("  写入 debugfs 批处理，共 %d 条命令…" % len(cmds))
        batch(cmds, img)
    return removed


def patch_build_prop(img, build_prop_src, workdir):
    """读出镜像里的 /build.prop，追加 Go 属性后写回，并恢复权限与 SELinux 标签"""
    dump_to = os.path.join(workdir, "build.prop.orig")
    debugfs(img, 'dump /build.prop "%s"' % dump_to)
    if not os.path.exists(dump_to):
        sys.exit("无法从镜像导出 /build.prop")
    with open(dump_to, "r", encoding="utf-8", errors="ignore") as f:
        content = f.read()
    if "ro.config.low_ram=true" not in content:
        content = content.rstrip("\n") + "\n" + GO_PROPS.lstrip("\n")
    new_to = os.path.join(workdir, "build.prop.new")
    with open(new_to, "w", encoding="utf-8") as f:
        f.write(content)
    # 写回：rm → write → 权限 → SELinux xattr
    cmds = [
        "rm /build.prop",
        'write "%s" /build.prop' % new_to,
        "sif /build.prop uid 0",
        "sif /build.prop gid 0",
        "sif /build.prop mode 0100644",
        'ea_set /build.prop security.selinux "u:object_r:system_file:s0"',
    ]
    batch(cmds, img)
    # 校验
    rc, out, err = debugfs(img, "cat /build.prop")
    ok = "ro.config.low_ram=true" in out
    print("  build.prop 写入%s（%d 字节）" % ("成功" if ok else "失败", len(content)))
    if not ok:
        sys.exit("build.prop 写入校验失败")
    debugfs(img, "ea_list /build.prop")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--system", required=True, help="输入 system.ext4（从 system.img GPT 分区中切出来的 ext4）")
    ap.add_argument("--out", required=True, help="输出裁剪后的 ext4")
    ap.add_argument("--build-prop", default=None, help="（可选）基镜像 build.prop 路径，仅作参考，实际从镜像内读取")
    ap.add_argument("--keep-work", action="store_true")
    args = ap.parse_args()

    import shutil
    if os.path.abspath(args.system) != os.path.abspath(args.out):
        print("复制镜像 → %s" % args.out)
        shutil.copyfile(args.system, args.out)

    workdir = tempfile.mkdtemp(prefix="qdroid_trim_")
    print("[1/4] 删除非必要预装应用")
    n = trim(args.out, REMOVE_APP, REMOVE_PRIV_APP)
    print("  共处理 %d 个应用目录" % n)

    print("[2/4] 写入 Go 风格低内存 build.prop")
    patch_build_prop(args.out, args.build_prop, workdir)

    print("[3/4] 校验保留组件存在")
    missing = []
    for d, names in (("/app", KEEP_CHECK_APP), ("/priv-app", KEEP_CHECK_PRIV_APP)):
        for name in names:
            if not dir_exists(args.out, "%s/%s" % (d, name)):
                missing.append("%s/%s" % (d, name))
    print("  " + ("全部保留组件都在 ✓" if not missing else "缺失: %s" % missing))
    if missing:
        sys.exit("保留组件缺失，裁剪清单有误")

    print("[4/4] e2fsck 修复/检查文件系统")
    rc, out, err = run(["e2fsck", "-fy", args.out])
    print("  e2fsck rc=%d" % rc)

    # 统计
    rc, out, err = run(["dumpe2fs", "-h", args.out])
    for line in out.splitlines():
        if line.startswith("Block count") or line.startswith("Free blocks") or line.startswith("Block size"):
            print("  " + line)
    if not args.keep_work:
        shutil.rmtree(workdir, ignore_errors=True)
    print("完成 → %s" % args.out)


if __name__ == "__main__":
    main()