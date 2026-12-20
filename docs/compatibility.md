# 兼容性与现实边界（A11 · iOS 16）

## 硬件 / 系统

| 项 | 事实 | 影响 |
|---|---|---|
| A11（iPhone 8 / 8 Plus / X） | 无 ARM 硬件虚拟化（无 EL2 / 无 HVF） | 只能 QEMU TCG 全模拟 ARM64 |
| iOS 16 侧载（非越狱、非 TrollStore） | 不能开 JIT | 解释执行，比 JIT 慢数倍；启动和交互都慢 |
| 内存 | iPhone 8/8P：2 GB；iPhone X：3 GB | 建议给虚拟机 1024 MB（App 里范围 512–1536 MB）；后台会被系统杀 |
| Andarium 路线 | 官方要求 A14+、新 iOS，使用内核用户态 + 新图形栈 | **A11 不适用**，不要照搬 |
| UTM SE | App Store 免费，无 JIT 解释执行 | 可用来对照体验速度上限；它跑 Linux 尚可，跑 Android 镜像是另一回事 |

## 镜像侧（Android 8.1 API 27 · AOSP · arm64）

- 来源：Google 官方 `system-images;android-27;default;arm64-v8a`（AOSP 原生，不带 GMS），`sdk_phone_arm64` 模拟器镜像（**ranchu / goldfish 虚拟硬件**，不是手机刷机包）。
- 裁剪后：`system.img` 640 MiB（原 2560 MiB），`userdata.img` 16 MiB（原 576 MiB），整包 zip ≈ 262 MiB。
- 启动条件：需要 ranchu 机器模型 + goldfish 设备（goldfish_pipe / goldfish_events / goldfish_fb 或 gfxstream）+ 内核 `kernel-ranchu` + ramdisk。**上游 QEMU 的 `virt` 机器并不直接具备这些**，所以 M2 不能只写几行命令行，必须处理 ranchu/goldfish 设备或做 AOSP 源码重编（见 roadmap）。
- 安全：SELinux 为 userdebug 镜像默认；build.prop 保留 `system_file` 标签。

## 流媒体

| 目标 | 现实 |
|---|---|
| 720p 以下低码率 HTML5 视频 | 有机会（TCG + WebView，勉强能看，别追求丝滑） |
| 1080p / 高码率 | 基本不可能 |
| DRM（Widevine L1 等） | 没有；需要强 DRM 的 App 打不开内容 |
| 硬件视频硬解 | 没有；模拟器日志显示 `HW encoder for video/avc is not available` |
| HTTPS | **重要坑**：Android 8.1 系统 CA 只有 135 个，无 Let's Encrypt ISRG Root。2026 年大量站点 TLS 握手失败（实测 `https://example.com`、`https://www.bilibili.com` 空白，`http://example.com` 正常）。需要更新 `/system/etc/security/cacerts` 或改用自带证书库的 App |
| 建议 | 用预下载/低清源/自带缓冲的站点；能装新版 Via/浏览器类 APK 的话优先（需 M4 支持装 APK） |

## 已验证 vs 未验证

- ✅ 管线（x86_64 同源镜像）：TCG 启动到 `sys.boot_completed=1`，Launcher3 / SystemUI / Settings / WebView Shell 正常，HTTP 页面可渲染。
- ✅ arm64 镜像构建、GPT 重建、e2fsck 干净、逐字节回切校验。
- ❌ arm64 镜像在 iOS 16 真机或 Apple Silicon 上的启动（等待 M2 引擎）。
- ❌ iOS App 尚未经 macOS 实际编译（依赖 GitHub Actions `ios.yml`）。