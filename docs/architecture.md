# 架构说明

## 1. 镜像管线（tools/）

```
dl.google.com: arm64-v8a-27_r02.zip (332 MB, SHA1 校验)
        │ fetch_base_image.sh
        ▼
base/arm64-v8a/{kernel-ranchu, ramdisk.img, system.img, vendor.img, userdata.img, encryptionkey.img, ...}
        │ gpt_partition.py extract system.img → system_base.ext4 (2560 MiB ext4)
        ▼
trim_go_edition.py  (debugfs 离线操作，无需 root / loop 挂载)
   • 递归删除 49 个预装应用目录（/app 与 /priv-app）
   • 导出 /build.prop → 追加 Go 低内存属性 → rm + write 回镜像 → 恢复 uid/gid/mode/selinux xattr
   • 校验保留组件存在
   • e2fsck -fy
        ▼
resize2fs -M（缩到最小：640 MiB ext4）+ e2fsck -fy + e2fsck -fn（确认干净）
        │ gpt_partition.py repack（保留原分区类型 GUID / 唯一 GUID / 属性 / 名字，只改起止 LBA）
        ▼
out/QemuDroid8-Go-arm64/system.img  (641 MiB GPT 磁盘：1 MiB 头部 + 640 MiB ext4 分区)
out/QemuDroid8-Go-arm64/userdata.img (16 MiB 裸 ext4)
+ kernel-ranchu / ramdisk.img / vendor.img / encryptionkey.img / build.prop / source.properties
→ zip 打包（≈ 262 MiB）
```

为什么自己写 GPT 工具：Android 的工具链（simg2img、lpmake 等）不在普通 Linux 上，而本镜像的 system.img 是「GPT 磁盘包着 ext4」的原始镜像，`resize2fs` 只能缩 ext4 本身，分区表长度必须同步改写，否则 emulator/QEMU 会按旧分区长度读取。

`gpt_partition.py` 做了：改主分区项起止 LBA、重算分区项数组 CRC32、写主/备 GPT 头与 CRC32、保护性 MBR、尾部对齐（1 MiB 对齐分区大小），并校验 `repack → extract` 与原 ext4 前 640 MiB 完全一致。

## 2. iOS App（ios/QemuDroid，SwiftUI，iOS 16，无第三方依赖）

| 文件 | 作用 |
|---|---|
| `QemuDroidApp.swift` | `@main`，注入 `AppState`，深色模式 |
| `AppState.swift` | 参数（RAM/核心/分辨率/low_ram）持久化、镜像目录书签（security-scoped bookmark）、日志、`runPreflight()`、`launchSummary` |
| `ImagePreflight.swift` | 只读检查：6 个必需文件、大小、ext4 魔数（裸 ext4 偏移 1080 或 GPT 偏移 1 MiB+1080）、GPT 签名、`source.properties`（API 27 / arm64-v8a）、`build.prop` 的 `ro.config.low_ram=true`、`system.img` 流式 SHA1 前缀 |
| `EngineBridge.swift` | `VMMEngine` 协议 + `PlaceholderEngine`（M1 如实抛 `EngineError.notEmbedded`） |
| `VMHomeView.swift` | 镜像目录选择（`.fileImporter` 选文件夹）、预检列表、参数区、启动按钮 |
| `ConsoleView.swift` | 配置摘要 + 日志 |
| `EngineView.swift` | 引擎状态、里程碑、现实边界、参考链接 |

设计原则：**不做假启动**。M2 引擎接入时只需实现 `VMMEngine.start(config:imagesFolder:)`，UI 层不用改。

## 3. 构建 / 发布（.github/workflows/）

- `ios.yml`：`macos-14` → `brew install xcodegen` → `xcodegen generate` → `xcodebuild ... CODE_SIGNING_ALLOWED=NO` → 打 `Payload/` 成未签名 IPA → artifact。
- `image.yml`：`ubuntu-latest` → 装 e2fsprogs → `build_image.sh` → 快速冒烟（GPT info / 切回 e2fsck / grep low_ram）→ artifact。