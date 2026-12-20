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

## 当时的卡点（已于 2026-12-20 晚解决，见下节）

SurfaceFlinger 在图形初始化时 abort：

```
Abort message: 'couldn't find an OpenGL ES implementation'
```

同时 `android.hardware.graphics.composer@2.1-service`（hwcomposer.ranchu）空指针崩溃，
因为 QEMU virt 机器没有 goldfish 系列的 framebuffer / pipe 设备，裁剪镜像里也没有
软件 GLES（SwiftShader）实现。surfaceflinger 一死，init 的 onrestart 连锁重启
zygote，因此到不了 `sys.boot_completed`。

---

## 图形栈打通 —— 完整开机到桌面（2026-12-20 晚，已解决）

结论：**在通用 QEMU `virt` 机（无 goldfish 设备）上，裁剪镜像已能完整启动到
`sys.boot_completed=1`，并渲染出 Launcher 与 Settings 界面。**

![bootanimation](screenshots/virt-bootanim.png)
![Settings](screenshots/virt-settings.png)

（1280×720，QEMU monitor 从 simplefb 显存 `0x50000000` 导出；设备时钟走的是
1970/UTC，所以状态栏显示 12:05 左右。）

### 三个改动

1. **simple-framebuffer（内核 fb0）** —— `tools/virt-patched.dts` 新增：

   ```
   reserved-memory { fb_region@50000000 { reg = <0x0 0x50000000 0x0 0x384000>; no-map; }; };
   framebuffer@50000000 { compatible = "simple-framebuffer"; reg = <0x0 0x50000000 0x0 0x384000>;
                          width = <0x500>; height = <0x2d0>; stride = <0x1400>; format = "a8r8g8b8"; };
   ```

   - `no-map` 的 reserved-memory 必需：否则 simplefb 用 `ioremap` 映射 System RAM 时内核告警并失败
     （第一次没加时 `simplefb_probe+0x1f0` WARNING，fb0 没注册）。
   - 内核配置里本来就有 `CONFIG_FB_SIMPLE=y`、`CONFIG_FB_GOLDFISH=y`（goldfish_fb 需要 QEMU
     goldfish 设备，用不了）。注册成功日志：
     `simple-framebuffer 50000000.framebuffer: fb0: simplefb registered!`
   - 有了 `/dev/graphics/fb0` 后，`hwcomposer.ranchu`（vendor 自带的 goldfish hwcomposer）不再空指针崩溃：
     它通过 gralloc 打开 fbdev 就能工作；`gralloc.ranchu` 检测到无 host GPU 会 fallback 到
     `gralloc.default.so`（AOSP 的 fbdev gralloc，`/dev/graphics/fb0`），日志：
     `gralloc: id = simple, xres = 1280, yres = 720, bpp = 32 ... refresh rate = 60.00 Hz`。

2. **SwiftShader（CPU GLES 2/3）注入 vendor** —— `tools/inject_swiftshader.sh`（库在
   `tools/vendor-overlay/swiftshader-arm64/`，来源与补丁见该目录 README）：
   - 系统 libEGL 在 `qemu.gles=2` 时会 dlopen `/vendor/lib64/egl/libGLES_swiftshader.so`
     与 `/vendor/lib64/egl/libEGL_swiftshader.so`（日志：
     `Emulator has vendor provided software renderer, qemu.gles is set to 2.`）。
   - API 27/29 arm64 `default` / google_apis 镜像都不带 SwiftShader；只有 **API 29 google_apis
     arm64-v8a** 镜像的 vendor 里有 arm64 版。拿过来只差一个 libc++ 符号
     （`basic_string::~basic_string D2`，8.1 只有等价的 `D1`），把 `.dynstr` 里 `D2`→`D1`
     替换后即可在 8.1 上加载。
   - 注入后 SurfaceFlinger 日志：

     ```
     SurfaceFlinger: vendor    : Google Inc.
     SurfaceFlinger: renderer  : Google SwiftShader
     SurfaceFlinger: version   : OpenGL ES 3.0 SwiftShader 4.1.0.5
     SurfaceFlinger: shader cache generated - 24 shaders ...
     SurfaceFlinger: Set power mode=2, type=0
     ```

3. **入口脚本已集成**：`build_image.sh` 的 arm64 分支会自动注入 SwiftShader；
   `run_qemu_virt.sh` 对旧镜像也会幂等补注入；`tools/virt-patched.dtb` 已换成带 simplefb 的版本。

### 实测时间线（2 vCPU TCG，2 核 4G 云主机）

| 时间（uptime） | 事件 |
| --- | --- |
| ~0.5s | 内核 simplefb 注册 fb0 |
| ~10s | SurfaceFlinger SwiftShader 初始化完成、bootanimation 开始绘制 "android" |
| ~104s | `hwcomposer` / `gralloc` 稳定，无崩溃 |
| ~170s | 退出 bootanimation，Launcher3 桌面出现 |
| ~190s | `sys.boot_completed=1`，`init.svc.bootanim=stopped` |
| ~240s | 串口 root shell 执行 `am start -a android.settings.SETTINGS` 成功，Settings 列表完整渲染 |

### 调试技巧（可复用）

- `-nographic` 或 `-serial unix:/tmp/qd/ser.sock,server,nowait` 时，串口上直接是 Android 的
  root 控制台 shell（`generic_arm64:/ #`），可直接跑 `logcat -d`、`getprop`、`am start`。
  （注意：串口回显会弄乱命令/输出，用 `echo MARK` 包裹或在 Python 里读 socket。）
- QEMU monitor（`-monitor unix:mon.sock,server,nowait`）：
  `pmemsave 0x50000000 3686400 "/tmp/fb.raw"` 导出一帧画面（BGRA8888，PIL 里用 `'BGRA'` 解），
  不用在 guest 里装任何东西。
- 启动耗时在 TCG 下波动大（zygote 预加载 + SwiftShader 初始化），判断"卡死"前至少等 4~5 分钟。

后续可行方向：
- 把 SwiftShader 的 `libGLESv2_swiftshader.so` / `libEGL_swiftshader.so`（以及
  libGLESv1 / 软渲染 gralloc）补回镜像，配 `ro.hardware.egl=swiftshader`；
- 或者在 iOS 侧（UTM 的 QEMU 10 + TCI）继续，UTM 的 QEMU 自带更完整的 virt
  显示设备，成功率更高。