# vendor-overlay/swiftshader-arm64

放进 `vendor.img:/lib64/egl/` 的 ARM64 版 SwiftShader（CPU OpenGL ES 2/3 实现），
让 Android 8.1 的 SurfaceFlinger 在没有 goldfish GLES 通道的通用 QEMU `virt` 机上也能渲染。

| 文件 | 说明 |
| --- | --- |
| `libEGL_swiftshader.so` (2.7 MB) | EGL 1.4 前端（SwiftShader 4.x） |
| `libGLESv2_swiftshader.so` (14 MB) | OpenGL ES 2.0 / 3.0 实现（"Google SwiftShader"，OpenGL ES 3.0 SwiftShader 4.1.0.5） |
| `libGLESv1_CM_swiftshader.so` (13 MB) | OpenGL ES 1.1（SurfaceFlinger / bootanimation 启动时会加载） |

## 来源

- 从 Google 官方 SDK 镜像 `system-images;android-29;google_apis;arm64-v8a`（r13，
  `https://dl.google.com/android/repository/sys-img/google_apis/arm64-v8a-29_r13.zip`）
  的 `arm64-v8a/vendor.img:/lib64/egl/` 取出（该 arm64 镜像自带 SwiftShader；API 27/29 的
  `default` 与 API 27 google_apis 的 arm64 镜像都没有）。许可证 Apache-2.0。
- 为什么不直接跑：这三个库是 Android 10（API 29）工具链编的，动态符号表里只有**一个**
  Android 8.1 `libc++.so` 里不存在的未定义符号：
  `_ZNSt3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEED2Ev`
  （`std::__1::basic_string<char>::~basic_string()` 的 D2 变体；8.1 只导出了等价的 D1）。
  处理：把三个 `.so` 的 `.dynstr` 中该符号名按字节替换成 D1 版本（长度相同，`D2`→`D1`），
  其余 0 个缺失符号（脚本比对过 8.1 的 libc++/libc/libm/libdl/liblog/libnativewindow/libsync/
  libhardware/libcutils 全部导出符号）。
- 之后用 `tools/inject_swiftshader.sh <vendor.img>` 写入镜像（debugfs，1 MiB GPT 偏移）。

## 运行时怎么被选中

系统的 `libEGL` 在 `ro.kernel.qemu.gles=2`（即 `qemu=1` 启动参数下 emulator 默认行为，
日志：`Emulator has vendor provided software renderer, qemu.gles is set to 2.`）时会
dlopen `/vendor/lib64/egl/libGLES_swiftshader.so` 与 `/vendor/lib64/egl/libEGL_swiftshader.so`。
无需改任何属性。

## 配套的 framebuffer

SwiftShader 只负责画；输出目标需要 `gralloc.default`（fbdev）打开 `/dev/graphics/fb0`。
QEMU `virt` 没有 goldfish-fb，所以在 `tools/virt-patched.dts` 里加了：

```
reserved-memory { fb_region@50000000 { reg = <0x0 0x50000000 0x0 0x384000>; no-map; }; };
framebuffer@50000000 {
    compatible = "simple-framebuffer";
    reg = <0x0 0x50000000 0x0 0x384000>;   // 1280*720*4 = 3,686,400 字节
    width = <0x500>; height = <0x2d0>; stride = <0x1400>; format = "a8r8g8b8";
};
```

内核（`CONFIG_FB_SIMPLE=y`）会注册 `/dev/graphics/fb0`（simplefb）。画面就是这段
guest RAM；Linux 侧可用 QEMU monitor `pmemsave 0x50000000 3686400 fb.raw` 导出
（BGRA8888，小端下为 B,G,R,A）。iOS 侧需要让 QEMU 把这个内存区域暴露成显示设备（见 roadmap）。