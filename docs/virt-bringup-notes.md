# 在通用 QEMU（virt 机）上跑裁剪镜像 —— 2026-12-20 实测记录

环境：Ubuntu 22.04 云端 Linux，`qemu-system-aarch64 6.2.0`，2 vCPU / 1024M。
脚本：`tools/run_qemu_virt.sh`。

## 已跑通的阶段

1. 内核 `kernel-ranchu`（3.18.94+）启动，串口输出正常。
2. init 首阶段读 DT fstab（`tools/virt-patched.dtb`，对 QEMU virt 默认 DTB 打了
   `firmware/android/fstab` 补丁：system=/dev/block/vda1、vendor=/dev/block/vdd1），
   挂载 /system 与 /vendor 成功。
3. SELinux 以 permissive 加载 `/vendor/etc/selinux/precompiled_sepolicy` 成功。
4. init 第二阶段：`/dev/__properties__` 属性区按 `plat_property_contexts` /
   `nonplat_property_contexts` 建立成功，解析 `/init.rc` 与 `/system/etc/init`、
   `/vendor/etc/init` 全部 rc 文件。
5. logd、servicemanager、hwservicemanager、vold、netd、adbd、zygote、
   surfaceflinger 等服务都被拉起；zygote 完成 ICU / 类预加载。

## 踩过的坑（都在脚本里修掉了）

| 现象 | 根因 | 处理 |
| --- | --- | --- |
| init 等 `vda1, vdd1` 超时 | 内核 uevent 只上报 GPT 分区名（PARTNAME=system/vendor） | `rename_gpt.py` 把 GPT 分区名改成 vda1 / vdd1 |
| init 挂着但 /system 里没有 /etc/selinux/plat_* | QEMU 6.2 virtio-mmio 实际设备顺序与 `-device` 书写顺序相反，system/vendor 对调 | 挂载顺序改成 vendor → userdata → cache → system（vda=vendor … vdd=system）|
| `Failed to initialize property area` | 之前 /system 实际是 vendor 分区，plat_property_contexts 不存在 | 同上顺序修正后即通过 |
| `mkdir /data/... : No space left on device`，zygote `Failed to setpgid / Error creating cache dir /data/dalvik-cache/arm64` | 裁剪出来的 userdata.img 只剩 21 个空闲块 | `e2fsck -f` + `truncate 512M` + `resize2fs` |

## 当前卡点（尚未解决，非虚拟机核心问题）

SurfaceFlinger 在图形初始化时 abort：

```
Abort message: 'couldn't find an OpenGL ES implementation'
```

同时 `android.hardware.graphics.composer@2.1-service`（hwcomposer.ranchu）空指针崩溃，
因为 QEMU virt 机器没有 goldfish 系列的 framebuffer / pipe 设备，裁剪镜像里也没有
软件 GLES（SwiftShader）实现。surfaceflinger 一死，init 的 onrestart 连锁重启
zygote，因此到不了 `sys.boot_completed`。

后续可行方向：
- 把 SwiftShader 的 `libGLESv2_swiftshader.so` / `libEGL_swiftshader.so`（以及
  libGLESv1 / 软渲染 gralloc）补回镜像，配 `ro.hardware.egl=swiftshader`；
- 或者在 iOS 侧（UTM 的 QEMU 10 + TCI）继续，UTM 的 QEMU 自带更完整的 virt
  显示设备，成功率更高。