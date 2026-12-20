# 可选路线：AOSP 8.1 源码重编（未验证，供 M2 备选）

> 本文件为备选方案说明，仓库里没有跑过 AOSP 源码编译（需要 ≥16 GB 内存、≥150 GB 磁盘、数小时）。  
> 适用场景：M2 发现 ranchu/goldfish 设备在目标 QEMU 内核上难以适配时，改为编译一个面向通用 `virt` + virtio 设备的 Android 8.1。

## 1. 环境（Ubuntu 18.04 容器 / 或 20.04 + 旧依赖）

```bash
# AOSP 8.1 官方推荐用 Ubuntu 18.04；新系统需要 udev 冲突回避
sudo apt-get install -y git-core gnupg flex bison gperf build-essential zip curl \
  zlib1g-dev gcc-multilib g++-multilib libc6-dev-i386 lib32ncurses5-dev x11proto-core-dev \
  libx11-dev lib32z-dev ccache libgl1-mesa-dev libxml2-utils xsltproc unzip python2 openjdk-8-jdk
```

## 2. 拉源码（android-8.1.0_r81）

```bash
mkdir aosp81 && cd aosp81
repo init -u https://android.googlesource.com/platform/manifest -b android-8.1.0_r81 --depth=1
repo sync -c -j8 --no-tags --no-clone-bundle
source build/envsetup.sh
```

## 3. 产品配置（思路）

- 基于 `sdk_phone_arm64`（或 `aosp_arm64`）建一个产品，例如 `device/generic/qemu_go`：
  - `AndroidProducts.mk`：`PRODUCT_MAKEFILES := $(LOCAL_DIR)/qemu_go_arm64.mk`
  - `qemu_go_arm64.mk`：`$(call inherit-product, $(SRC_TARGET_DIR)/product/aosp_arm64.mk)` + 删除清单（与 `tools/trim_go_edition.py` 的 49 个应用一致）+ Go 属性：
    ```make
    PRODUCT_PROPERTY_OVERRIDES += \
        ro.config.low_ram=true \
        ro.config.max_starting_bg=4 \
        ro.config.avoid_gfx_accel=false \
        ro.sys.fw.bg_apps_limit=8
    ```
  - 参考 AOSP 自带 `build/target/product/go_defaults_common.mk`（Go Edition 官方配置）；
  - `BoardConfig.mk`：`TARGET_ARCH=arm64`、`TARGET_USES_VULKAN`/gralloc 依目标虚拟硬件（virtio-gpu vs goldfish）选择；
  - 若面向通用 QEMU：使用 `device/generic/goldfish` 的 ranchu 作为起点，把 framebuffer/pipe/events 换成 virtio 等价物（这是真正的难点，需要改 `device/generic/goldfish` 与 `hardware/interfaces/graphics` 配置）。

## 4. 构建

```bash
lunch qemu_go_arm64-eng      # 或 userdebug
make -j"$(nproc)" systemimage vendorimage bootimage
# 产物：out/target/product/qemu_go_arm64/{system.img, vendor.img, userdata.img, ramdisk.img, kernel}
```

若产出是稀疏镜像（`system.img` 带 Android sparse 头），用 `simg2img system.img system.raw.img` 转成原始镜像后再按本仓库 `tools/gpt_partition.py repack` 的格式打包（如需要）。

## 5. 与现有管线的关系

- 源码重编得到的新镜像，可以直接复用：
  - `tools/gpt_partition.py`（切/重建 GPT）、
  - `ios/QemuDroid` 的预检（文件列表、API 级别、ext4 魔数、`ro.config.low_ram`）。
- 记得在 `source.properties` 保留 `AndroidVersion.ApiLevel=27` 与 `SystemImage.Abi=arm64-v8a`，或同步调整 App 预检逻辑（`ImagePreflight.swift`）。