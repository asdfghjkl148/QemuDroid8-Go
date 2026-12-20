# 路线图（M1 → M4）

## M1（已完成）

- [x] 官方 AOSP Android 8.1 arm64 模拟器镜像下载 + SHA1 校验脚本
- [x] debugfs 离线裁剪（49 个应用目录）+ Go 风格 low_ram 属性写入（保留 selinux xattr）
- [x] ext4 缩容 + GPT 重建（system 2560 → 640 MiB；userdata 576 → 16 MiB）
- [x] 端到端 `build_image.sh` + `image.yml`
- [x] iOS 16 SwiftUI 控制台（镜像预检 / 参数 / 日志 / 引擎页）+ `ios.yml` 出未签名 IPA
- [x] 同管线 x86_64 镜像 TCG 启动验证（boot_completed=1，Launcher3 / SystemUI / WebView）

## M2（引擎已接入，iPhone 真机待验证）：让虚拟机真正跑起来

> **2026-12-20 晚更新（两次）**：
> 1. 镜像侧：通用 QEMU `virt` 上已完整打通（simple-framebuffer + vendor 注入 SwiftShader → `sys.boot_completed=1`、Launcher/Settings 正常渲染，见 `virt-bringup-notes.md`）。
> 2. iOS 侧：已接入 UTM 的 iOS-TCI 构建 `qemu-aarch64-softmmu.framework`（dlopen + `qemu_init/main_loop/cleanup`）；
>    画面用 QMP `pmemsave 0x50000000 3686400` 从 simplefb 显存抓帧 → SwiftUI；磁盘钉在 `virtio-mmio-bus.0~3`；
>    修复了 `libGLES_swiftshader.so` 软链指向错误（老式 libEGL 加载器从该名 lib 找 eglGetProcAddress）；
>    GitHub Actions 已编出 `Release build-3` 未签名 IPA（~32 MB，内嵌 22 个 framework）。
>    **剩下：iPhone 真机实机验证（首次冷启动 3~6 分钟）；之后是 M3 输入。**

目标：在 iOS 16（A11，侧载、无 JIT）上，点「启动」后能看到 Android 内核日志并启动到 `init`。

要解决的问题（按优先级）：

1. **引擎选型**（二选一，建议先调研 A 再决定）：
   - A. **fork UTM（github.com/utmapp/UTM）**：它已有 iOS QEMU 前端（SwiftUI）、TCG 解释执行（UTM SE 模式）、内存/entitlement 处理、Actions 构建。我们的 App 壳可作为前端，QEMU 用其构建产物；或直接把 QemuDroid 的预检/配置逻辑作为 UTM 的自定义配置。
   - B. **自己集成 QEMU arm64 静态库**：需要从源码构建 `qemu-system-aarch64` 的 iOS arm64 版本，工作量大（QEMU 依赖 glib/pixman 等）。
2. **ranchu / goldfish 虚拟硬件**：官方模拟器镜像依赖 ranchu 机器模型与 goldfish 设备（pipe、events、fb/gfxstream）。上游 QEMU 的 `virt` 机器没有这些。可选：
   - 给 QEMU 打补丁加入 ranchu/goldfish 设备（工作量大，但 AOSP `external/qemu` 里有参考实现）；
   - 或在 AOSP 8.1 源码里按 `aosp_arm64` + 自定义 `virt` 设备树重编一个面向通用 QEMU 的镜像（见 `docs/aosp-build.md`）；
   - 折中：先用 `virt` + virtio 设备启动到 `init` 阶段，缺少的设备逐个补。
3. **内存与进程限制**：iOS 侧载 App 内存受限，需申请 `Increased Memory Limit` entitlement（或越狱/巨魔环境）；iPhone 8P 建议 1024 MB。
4. **参数落地**：`kernel-ranchu`、`ramdisk.img`、`-append "console=ttyAMA0 androidboot.hardware=ranchu androidboot.selinux=permissive"`、system/vendor/userdata 盘挂载（`androidboot.force_normal_boot=1` 等）。

验收：能进 `init` 第二阶段（`init: starting service 'adbd'`），进而 boot_completed。

## M3：能看、能点

- 图形：virtio-gpu（或 gfxstream 的替代）输出 SurfaceFlinger 画面到 Metal 层；先 720p。
- 输入：触控坐标映射 + 虚拟按键（返回/主页/多任务）+ 键盘。
- **更新 CA 证书库**：替换 `/system/etc/security/cacerts`（带正确 hash 文件名与 selinux 标签），解决 HTTPS 握手失败。
- App 端：把占位引擎替换为真实引擎实现，加 QEMU 日志滚动输出。

## M4：网络 + APK + 流媒体实测

- virtio-net / SLIRP 用户态网络，验证 DNS 与 HTTP。
- 安装 APK：`adb install` 或共享目录（`/sdcard` 映射）。
- 实测目标：低码率 720p 以内网页视频能播放、有声音、掉帧可接受；记录帧率与内存占用。
- 明确文档：哪些能用、哪些不能（DRM、1080p、硬解）。

## 备选 / 降级路径

- 如果 M2 的 ranchu 适配成本过高：改走 AOSP 源码路线，编一个 `qemu_go_arm64`（基于 `aosp_arm64`，`virt` 板 + virtio 设备 + 同一份裁剪清单），镜像体积与现有管线一致。
- 如果 iOS 16 侧载限制导致内存/性能不可用：文档标注「仅巨魔/越狱可实用」，或定位为「研究演示 + 配 UTM SE 对照」。