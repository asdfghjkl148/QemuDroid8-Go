# QemuDroid8-Go

**iOS 16（A11）侧载实验项目：Android 8.1 Go Edition 风格精简镜像 + QEMU TCG 引擎（M2：真引擎已接入）**

面向 iPhone 8 / 8 Plus / X（A11，iOS 16），目标是在侧载环境下用 QEMU 跑一个按 Android Go 低内存思路裁剪的 Android 8.1（API 27，AOSP arm64）虚拟机，用来跑低码率网页流媒体。

> ⚠️ 非官方项目，仅学习研究用途；不能上架 App Store；镜像基于 Google AOSP 模拟器系统镜像（Apache-2.0，NOTICE 已保留）。

---

## 当前状态（如实说明）

| 部分 | 状态 |
|---|---|
| 镜像管线 `tools/`（下载官方镜像 → 裁剪 → 缩容 → 重建 GPT → 打包） | ✅ 已在本机 Linux 端到端跑通（约 2 分 20 秒） |
| arm64 精简镜像包 `QemuDroid8-Go-arm64` | ✅ 已产出：`system.img` 2560 MiB → **640 MiB**，`userdata.img` 576 MiB → **16 MiB**，整包 zip ≈ **262 MiB** |
| 裁剪镜像能否开机（x86_64 / 官方 Emulator） | ✅ 用**同一套管线**裁剪官方 x86_64 镜像并在 Android Emulator（TCG 软件模拟）上验证：`sys.boot_completed=1`，Launcher3 / SystemUI / Settings / WebView 正常，HTTP 页面可渲染（见下方截图） |
| **arm64 精简镜像能否在通用 QEMU `virt` 上开机** | ✅ 已在云主机 `qemu-system-aarch64 6.2` 上实测：**`sys.boot_completed=1`，启动动画 / Launcher3 / Settings 均正常渲染**（simple-framebuffer + SwiftShader 注入；见 `docs/virt-bringup-notes.md` 与下方截图） |
| iOS App（SwiftUI，iOS 16） | ✅ v0.2.0 已由 GitHub Actions（macos runner）编译通过并打包未签名 IPA：`Release build-3`，约 **32 MB**（内嵌 22 个 QEMU framework + `virt-patched.dtb`） |
| iOS 上的 QEMU 引擎（真正在手机上启动 Android） | ✅ M2 已接入：UTM 的 iOS-TCI 构建 `qemu-aarch64-softmmu.framework`（dlopen + `qemu_init`/`qemu_main_loop`/`qemu_cleanup`，TCG 解释执行，**不需要 JIT 和开发者账号**）；画面通过 QMP `pmemsave 0x50000000 3686400` 抓 simplefb 显存 → SwiftUI `CGImage`。同一套参数已在 Linux QEMU 6.2 验证到 Launcher 桌面（见 `docs/screenshots/qmp-pmemsave-launcher.png`）；**iPhone 真机运行尚待实机验证** |

截图 1：arm64 镜像在通用 QEMU `virt` 机上（simplefb + SwiftShader 软件渲染，1280×720，从显存导出的真实画面）：

![bootanimation](docs/screenshots/virt-bootanim.png)
![Launcher](docs/screenshots/virt-launcher.jpg)
![Settings](docs/screenshots/virt-settings.png)

截图 1b：**M2 引擎同款启动参数 + QMP `pmemsave` 抓帧**（就是 iOS App 里 `QemuEngine` 用的取画面方式；磁盘钉在 `virtio-mmio-bus.0~3`）：

![QMP pmemsave 抓帧：Launcher3 桌面](docs/screenshots/qmp-pmemsave-launcher.png)

截图 2：x86_64 验证镜像（Android Emulator，TCG 软件模拟，1280×720）：

![开进桌面](docs/screenshots/boot-launcher-x86_64-tcg.png)
![WebView 渲染 HTTP 页面](docs/screenshots/webview-http-x86_64-tcg.png)

---

## 目录结构

```
QemuDroid8-Go/
├── tools/
│   ├── fetch_base_image.sh      # 下载官方 AOSP Android 8.1 (API 27) 模拟器镜像 + SHA1 校验
│   ├── build_image.sh           # 一键管线：裁剪 → 缩容 → 重建 system.img → 缩 userdata → 打 zip
│   ├── trim_go_edition.py       # 核心：debugfs 离线删 49 个预装应用 + 写入 Go 风格 low_ram 属性
│   ├── gpt_partition.py         # 纯 Python：GPT 分区切出 / 重建（保留分区类型 GUID 与名字）
│   ├── inject_swiftshader.sh    # 给 arm64 vendor.img 注入 SwiftShader（CPU GLES 2/3），通用 QEMU 开机必需
│   ├── vendor-overlay/          # SwiftShader arm64 库（来自 API29 google_apis 镜像，已打 libc++ D2→D1 符号补丁）
│   ├── rename_gpt.py            # 改 GPT 分区名（让内核 uevent PARTNAME 对上 DT fstab 的 vda1/vdd1）
│   ├── run_qemu_virt.sh         # 在通用 QEMU virt 机上启动 arm64 镜像（已打通到桌面）
│   ├── virt-patched.dts/.dtb    # virt 默认 DTB 补丁：DT fstab + simple-framebuffer(1280x720@0x50000000)
│   └── run_android_emulator.sh  # 在 Linux 上用 Android Emulator 验证镜像（含无 KVM 的 TCG 说明）
├── ios/
│   ├── project.yml              # XcodeGen 工程定义（iOS 16，无第三方依赖；Frameworks 由 CI 注入）
│   └── QemuDroid/               # SwiftUI 源码
│       ├── QemuEngine.swift     # ★ M2 引擎：dlopen QEMU framework → qemu_init/main_loop；QMP 客户端；QMP pmemsave 抓帧 → CGImage
│       ├── VMRunView.swift      # ★ 全屏运行画面（画面 + 状态条 + 日志面板 + 停止）
│       ├── EngineBridge.swift   # EngineError / EngineConfig
│       ├── Resources/virt-patched.dtb  # 随 App 打包的设备树（DT fstab + simple-framebuffer）
│       └── …                    # AppState / 镜像预检 / 配置页 / 控制台 / 引擎说明页
├── docs/
│   ├── compatibility.md         # A11 + iOS 16 现实边界（为什么只能 TCG、内存、CA 证书问题）
│   ├── architecture.md          # 镜像管线与 App 结构
│   ├── roadmap.md               # M1 → M4 里程碑（M2 引擎接入是重点）
│   └── screenshots/
└── .github/workflows/
    ├── ios.yml                  # macos-14 + XcodeGen → 未签名 IPA artifact
    └── image.yml                # ubuntu-latest 重跑裁剪管线 → 镜像 zip artifact
```

---

## 快速开始

### 1. 生成精简镜像（任意 Linux，依赖：e2fsprogs / python3 / curl / unzip / zip）

```bash
bash tools/build_image.sh out/QemuDroid8-Go-arm64
# 产物：out/QemuDroid8-Go-arm64/{kernel-ranchu,ramdisk.img,system.img,vendor.img,userdata.img,encryptionkey.img,...}
# 以及 out/QemuDroid8-Go-arm64.zip
```

可选：`ABI=x86_64 bash tools/build_image.sh out/QemuDroid8-Go-x86_64` 生成 x86_64 版，用于在 PC 模拟器上验证。

### 2. iOS App（GitHub Actions 出未签名 IPA）

推到 GitHub 的 `main` 分支后，在 Actions 里选 **Build unsigned IPA**（或等 push 自动触发），下载 `QemuDroid-unsigned-ipa` artifact，用爱思助手 / Sideloadly / AltStore 等侧载。

本地有 Mac 时：

```bash
brew install xcodegen
cd ios && xcodegen generate
open QemuDroid.xcodeproj   # 选真机，关掉自动签名或填自己的 Team
```

### 3. App 里做什么

1. 把 `QemuDroid8-Go-arm64.zip` 解压到「文件」App 的某个文件夹；
2. 打开 QemuDroid →「虚拟机」→ 选择镜像文件夹；
3. 自动预检：6 个必需文件是否齐全、ext4/GPT 魔数、`source.properties` 是否 API 27 / arm64-v8a、`build.prop` 是否开着 `ro.config.low_ram=true`，并计算 `system.img` 的 SHA1 前缀；
4. 调整内存 / 核心 / 分辨率 / 低内存开关，在「控制台」查看配置摘要与日志；
5. 「启动虚拟机」：进入全屏运行画面。首次冷启动在 TCG 解释执行下约 3~6 分钟（先黑屏 → Android 开机动画 → Launcher 桌面）；底部状态条显示运行时长 / 抓帧 fps，点「日志」看引擎日志与串口尾部，点「停止」关闭虚拟机。

> **镜像包必须用 Release build-1 里 2026-12-20 19:40 之后重新上传的 `QemuDroid8-Go-arm64.zip`**：里面的 `system.img`/`vendor.img` 已把 GPT 分区名改成 `vda1`/`vdd1` 并修正了 `libGLES_swiftshader.so` 软链（指向 `libEGL_swiftshader.so`），App 直接读取文件、无需在手机上复制改名。

**M2 运行时说明**（详见 `docs/virt-bringup-notes.md` 的「M2 iOS 侧」章节）：

- 引擎来自 UTM 的 GitHub Actions 产物 `Sysroot-ios-tci-arm64`（`qemu-aarch64-softmmu.framework`，TCI 解释执行）及其 21 个依赖 framework，裁剪后放在本仓库 Release `deps-ios-tci-arm64` 的 `qemu-ios-tci-frameworks-arm64.tar.gz`（32 MB），CI 构建时下载并塞进 `.app/Frameworks/`。
- 该 framework 只导出 `qemu_init` / `qemu_main_loop` / `qemu_cleanup`（+ QEMU plugin API），没有内部符号可用，所以宿主侧一切交互都走 **QMP（unix socket）**：`human-monitor-command` 执行 `pmemsave` 抓帧、`quit` 停止。
- 画面：Guest 侧 simple-framebuffer 固定 1280×720 BGRA，物理地址 `0x50000000`；`pmemsave 0x50000000 3686400` 导出 3.6 MB → `CGImage`（`noneSkipFirst | byteOrder32Little`）。
- 磁盘：`-device virtio-blk-device,...,bus=virtio-mmio-bus.N` 钉死 4 个盘 → bus.0=vda(system)、bus.1=vdb(cache)、bus.2=vdc(data)、bus.3=vdd(vendor)，与 `fstab` 严格一致，不受 QEMU 版本枚举顺序影响。

---

## 裁剪内容摘要

`trim_go_edition.py` 删除 AOSP 8.1 `sdk_phone_arm64` 自带的 **49 个应用目录**，保留开机与上网必需的组件：

- **删除**：Music、Gallery2、Camera2、DeskClock、Calendar、Email、messaging、QuickSearchBox、BasicDreams、三种壁纸/验证器、EasterEgg、打印三件套、HTMLViewer、OpenWnn、SoftKeyboard、ExactCalculator、Development、Dialer、Contacts、ContactsProvider、TeleService、Telecom、TelephonyProvider、MmsService、CellBroadcastReceiver、BlockedNumberProvider、CarrierConfig、CalendarProvider、FusedLocation、StatementService、BackupRestoreConfirmation、SharedStorageBackup、MtpDocumentsProvider、ProxyHandler、ManagedProvisioning、VpnDialogs、CtsShimPrivPrebuilt、SdkSetup 等；
- **保留并校验存在**：Launcher3、SystemUI、Settings、SettingsProvider、MediaProvider、DownloadProvider(+Ui)、DocumentsUI、ExternalStorageProvider、PackageInstaller、InputDevices、DefaultContainerService、StorageManager、Shell、ExtServices、Browser2、webview、LatinIME、ExtShared；
- **写入 `/system/build.prop`**（保留原权限 0644、root 属主与 `security.selinux` 标签）：
  `ro.config.low_ram=true`、`ro.config.max_starting_bg=4`、`ro.sys.fw.bg_apps_limit=8`、`ro.sys.fw.use_trim_settings=true`、`ro.sys.fw.trim_enable_memory=128000000` 等 Go 风格低内存属性；
- 之后 `resize2fs -M` 把 ext4 缩到最小（system 640 MiB，userdata 16 MiB），用 `gpt_partition.py` 重建 GPT 还原成 `system.img`。

---

## 验证记录（2026-12-20，Linux 云主机 2 核 4 GB，无 KVM）

1. **镜像管线**：`tools/build_image.sh` 端到端成功；`e2fsck -fn` 干净；重建的 system.img GPT 切回与裁剪后的 ext4 逐字节一致。
2. **开机验证**（官方 x86_64 API 27 镜像走同一管线，Android Emulator 37.4.4 + `ANDROID_I_WANT_MY_TCG=yes` 强制 TCG）：
   - 约 45 秒 `sys.boot_completed=1`，`ro.build.version.release=8.1.0`、`ro.config.low_ram=true`；
   - `system_server`、`com.android.systemui`、`com.android.launcher3` 正常；剩余 RAM 约 1.2 GB（1 GB 分配）。
   - WebView Shell 打开 `http://example.com` 正常渲染；打开 B 站 / `https://example.com` 空白 → 见下方「已知问题」。
3. **arm64 镜像在通用 QEMU `virt` 上开机**（`tools/run_qemu_virt.sh`，2 vCPU / 1024M，TCG）：
   - 打通的图形栈：DT simple-framebuffer 提供 `/dev/graphics/fb0` → `hwcomposer.ranchu` + `gralloc.default`(fbdev) 不再崩溃 → vendor 注入 SwiftShader 后 SurfaceFlinger 以 `OpenGL ES 3.0 SwiftShader 4.1.0.5` 初始化；
   - 约 3 分钟出 Launcher 桌面、`sys.boot_completed=1`，串口 root shell 下 `am start -a android.settings.SETTINGS` 成功且列表完整渲染（截图见上）；
   - 详见 `docs/virt-bringup-notes.md`。
4. **未验证**：arm64 镜像在真机（iPhone 8 Plus）上的启动 —— 尚无 iOS QEMU 引擎（M2）。

---

## 已知问题 / 现实边界

- **A11 无硬件虚拟化，iOS 16 侧载不能开 JIT**：只能 TCG 解释执行，速度非常有限；别指望 1080p 流媒体。
- **模拟器 CA 证书库太旧**：Android 8.1 镜像只带 135 个证书，没有 Let's Encrypt ISRG Root；2026 年大量 HTTPS 站点会握手失败（实测 `https://example.com`、`https://www.bilibili.com` 空白，`http://example.com` 正常；系统网络探测到 `https://www.google.com/generate_204` 报 `Trust anchor for certification path not found`）。→ 计划在 M3/M4 给镜像更新 CA 证书库，或优先用自带证书的 App。
- **无硬件视频硬解**：模拟环境走软件编解码（logcat 显示 `HW encoder for video/avc is not available on this device`），流媒体只能 720p 及以下低码率。
- **emulator 37.x 拒绝在 x86_64 宿主上跑 arm64 guest**（`System image must match the host architecture`），所以本机无法直接验证 arm64 镜像。
- **AVD 放在 FUSE/网络挂载上**时 qemu 会报 `Failed to get "write" lock`；放到 `/tmp` 或本地 ext4 即可。
- **B 站页面在 WebView 61（2017）上加载很慢/可能不渲染**：老 WebView 对现代前端兼容性有限，属预期。

---

## 路线图（详见 docs/roadmap.md）

- **M1（已完成）**：裁剪镜像管线 + iOS 控制台壳 + 两个 GitHub Actions。
- **M2（引擎已接入，真机待验证）**：UTM iOS-TCI QEMU framework（TCG 解释执行）+ QMP 抓帧显示已集成进 App 并编出未签名 IPA（`Release build-3`）。Linux 侧同参数已开机到 Launcher 桌面；iPhone 实机首次启动待用户验证。
- **M3**：触控/键盘映射、更新 CA 证书库。
- **M4**：virtio-net 网络、APK 安装、低码率网页流媒体实测。

## 许可

- 本仓库脚本与 App 代码：MIT（见 LICENSE）。
- 基础镜像：Google AOSP `sdk_phone_arm64`（Apache-2.0），`NOTICE.txt` 随镜像保留；请遵守 AOSP 许可。
- 参考项目：[UTM](https://github.com/utmapp/UTM)（Apache-2.0 / GPLv2 混合，QEMU 前端）、[UTM SE](https://apps.apple.com/app/id1564628856)。