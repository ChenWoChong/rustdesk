# macOS 雷雳网桥 NV12 实验

独立测试两台 Mac 之间的未压缩视频，使用 NV12 格式，每个 4K 画面约 12.4 MB。每秒 60 帧需要约 5.97 Gbps 的图像数据，另有网络和加密开销。它不接管 RustDesk 的控制、声音或剪贴板，不修改常规连接和保存的设置。测试窗口只用于短时测量。

## 构建与授权

两端需要 macOS 13 以上、Xcode 和 libsodium。在仓库根目录运行。可设置 SODIUM_PREFIX 指向包含 include、lib 的 Release 安装目录，默认用 pkg-config 查找。

```sh
bin="$HOME/.local/share/rustdesk-dev/thunderbolt"
mkdir -p "$bin"
res/macos-nv12/build.sh "$bin/nv3"
```

仅在需要发送真实桌面的 Mac 上执行以下额外步骤。系统弹出请求时在「隐私与安全性 → 屏幕与系统音频录制」允许 RustDesk NV12。重新签名后可能需要重新授权。测试结束可在同一位置撤销。

```sh
res/macos-nv12/build.sh "$bin/nv3" --sender-app
open -n -W "$bin/RustDesk NV12.app" --args permission
```

## 从接收端启动

将 ssh-host 换成已验证并可免交互登录的 SSH 别名。脚本检查本机到发送端的 IPv4 路由是否走雷雳网桥。接收端在网桥地址的 TCP 45921 端口等待一次连接。每次由脚本重新生成随机密钥，通过已验证的 SSH 和本地管道传递。请勿手工复用密钥。

```sh
res/macos-nv12/run.sh ssh-host bench
res/macos-nv12/run.sh ssh-host display
res/macos-nv12/run.sh ssh-host resize
NV12_NATIVE_SIZE=1 res/macos-nv12/run.sh ssh-host live
```

- bench 使用 4K 合成图案，依次测试 3 块和 6 块并行传输，每档 600 帧。无窗口。
- display 将 600 帧 4K 合成图案送至系统视频显示层。
- resize 在 4K 和 1080p 之间切换 3 次，每次主动停发 320 毫秒。使用同一个显示层保留上一帧，直到收到完整且通过认证的新帧。模拟的是视频尺寸变化，不改变系统分辨率。
- live 会把发送端整个主屏幕（含鼠标）采集成 3840 × 2160，传输 600 帧。只保留最新的完整采集帧，不保存画面。请使用持续运动的画面，连续 4 秒无新帧或总时长超过 90 秒会中止。

窗口默认使用 960 × 540 点。加上 NV12_NATIVE_SIZE=1 时，优先选能容纳 3840 × 2160 物理像素的屏幕。发送端输出的 ack_ms 和 ack95 是从开始处理当前帧到接收端完成认证并回信的中位数和第 95 百分位耗时。over16.67 统计超过一帧预算的次数。它们不含采集等待、显示合成或屏幕刷新。display_queue_skips 统计系统显示队列无法接收新帧的次数。实际可见帧率和延迟需要从窗口独立测量。

当前两端必须运行匹配的实验版本。尚无 RustDesk 会话协商、断线重连或带宽不足时的自动回退。日常远控可继续用 [H.265 预设](../../docs/macos-thunderbolt.md)。
