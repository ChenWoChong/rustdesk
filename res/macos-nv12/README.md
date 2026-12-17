# Mac 雷雳网桥原生画面通道

本分支在 macOS Flutter 客户端中提供可选的 NV12 视频通道。需要两端使用同一版本的工具、接收端启用 hwcodec 和纹理渲染，并通过已验证的 SSH 别名免交互登录发送端。普通 RustDesk 启动不启用此通道。

[双机结果](../../docs/macos-thunderbolt/results.md) · [技术调研](../../docs/macos-thunderbolt/research.md) · [代码审查和故障复测](../../docs/macos-thunderbolt/review.md) · [后续计划](../../docs/macos-thunderbolt/plan.md)

## 安装

客户端按仓库的 macOS Flutter 流程构建，包含 flutter、hwcodec。被控端继续运行 RustDesk，并另外构建屏幕采集程序。两端需安装 macOS 13 或更高版本、Xcode 和 libsodium。可用 SODIUM_PREFIX 指向含 include 和 lib 的 Release 安装目录，否则通过 pkg-config 查找。以下命令在仓库根目录执行。

两端编译测试工具。

```sh
bin="$HOME/.local/share/rustdesk-dev/thunderbolt/nv5"
mkdir -p "$bin"
res/macos-nv12/build.sh "$bin/nv3"
```

仅发送端需要构建采集程序。启动后，在「隐私与安全性 → 屏幕与系统音频录制」允许 RustDesk NV12。重新签名可能需要重新授权。

```sh
res/macos-nv12/build.sh "$bin/nv3" --sender-app
open -n -W "$bin/RustDesk NV12.app" --args permission
```

## 在 RustDesk 里使用

将 ssh-host 替换为走雷雳网桥的发送端别名。退出已有的客户端窗口后，指定本分支的 RustDesk.app 启动。窗口从普通视频开始，首帧通过完整校验并调用了匹配窗口的纹理插件后切换。未能提交时保留或恢复常规视频。插件调用成功不代表已经在物理屏幕上呈现。质量面板显示 NV12 或静止补帧的 BGRA，帧率为提交给纹理的次数，速度为图像净数据，不含协议开销。

```sh
res/macos-nv12/run.sh ssh-host connect /path/to/RustDesk.app
```

- 使用被控端唯一的主屏幕。支持 5120 × 2880、4096 × 2304 和 3840 × 2160，优先让被控端输出 5120 × 2880，界面大小为 2560 × 1440。不会自动改系统分辨率。其他尺寸或多屏会使用常规视频。
- 接收端有 5K 屏时优先全屏。可在启动命令前设置 RUSTDESK_NV12_FULLSCREEN=0 沿用原窗口位置。
- 默认从同一份 BGRA 画面转换 NV12。画面静止 150 毫秒后，首次补发完整颜色，后续只发送与上次静态画面不同的水平条带。接收端先重建完整新画面，再交给 Flutter 的 Metal 纹理。设置 RUSTDESK_NV12_RGB=0 直接采集 NV12，省去颜色转换和静止补帧。鼠标继续使用 RustDesk 的独立光标通道。
- 登录成功后通过 SSH 启动发送端。SSH 和录屏权限独立于 RustDesk 授权，只在自己管理的两台设备上启用。接收端仅在网桥地址的 TCP 45921 上等待一次连接。每次使用新随机密钥，通过 SSH 和本机管道传递，密钥不写入命令行。发送端核对 SSH 连接地址和密钥证明。帧头及每块内容经独立认证，序号区分各帧和各块。
- 单帧分 12 块并行处理，最多两帧在途。采集只保留最近的完整帧，静止时发送心跳。视频通道断开后重新订阅 RustDesk 原视频，不影响键鼠连接。切换屏幕、进入隐私模式或开始录制时退出原始通道。恢复 NV12 需重新连接。本版本不自动依据带宽将 5K 改成 4K。
- 关闭会话会停止接收。普通图标启动仍沿用原偏好。若不再使用，可在系统设置中撤销独立采集程序的录屏权限。

## 独立验证

在接收端使用以下命令，不需要先连接 RustDesk。

```sh
res/macos-nv12/run.sh ssh-host bench
res/macos-nv12/run.sh ssh-host bench4
res/macos-nv12/run.sh ssh-host verify
res/macos-nv12/run.sh ssh-host resize
NV12_NATIVE_SIZE=1 res/macos-nv12/run.sh ssh-host display
NV12_NATIVE_SIZE=1 res/macos-nv12/run.sh ssh-host live5
```

- bench、bench4 用合成图案测 5K、4K 的 600 帧收发，display 和 display4 另外打开系统视频显示层。verify 逐字节验证全色首帧、单条变更、无变化复用。
- resize 每 90 帧在 5K 和 4K 间切换，共三次。停发 320 毫秒时保留同一显示层，不改系统分辨率。这仅验证独立窗口。
- live5、live4096、live 采集主屏为 5120、4096、3840 宽度，live5rgb 另启用静态全色补帧。请保持桌面运动，600 个运动帧后结束，最长 90 秒。采样前请核实源屏实际分辨率，放大后的画面不等同于原生 5K。
- 速度以首末帧间隔计算。接收端 gap95、max 和 over33 是完整帧间隔的第 95 百分位、最大值，以及超过 33.34 毫秒的次数。它们不代表物理屏幕刷新率或操作到显示的延迟。

可在仓库根目录单独运行截断、篡改测试。下例使用 pkg-config 查找 libsodium。

```sh
tmp=$(mktemp -d)
xcrun clang -Wall -Wextra -Werror -fsanitize=address,undefined -O1 -fobjc-arc -fblocks \
  -framework CoreVideo -framework Foundation res/macos-nv12/{wire_test,wire}.m \
  $(pkg-config --cflags --libs libsodium) -o "$tmp/wire-test" && "$tmp/wire-test"
```
