# macOS 雷雳网桥 NV12 实验

独立运行，不会替换正在使用的 RustDesk 服务。两台 Mac 安装 Xcode 和 libsodium 后，在各自的仓库根目录运行以下命令。可设置 SODIUM_PREFIX 指向包含 include、lib 的 Release 安装目录，否则通过 pkg-config 查找。

```sh
bin="$HOME/.local/share/rustdesk-dev/thunderbolt"
mkdir -p "$bin"
res/macos-nv12/build.sh "$bin/nv3"
```

在接收端运行 `res/macos-nv12/run.sh ssh-host`，将 ssh-host 替换为已验证并可免交互登录的发送端 SSH 别名。需要直连的雷雳网桥 IPv4 地址和 TCP 45921 端口。使用启动脚本，每次重新生成随机密钥，禁止对多个连接复用同一个密钥。

默认测试只使用合成图案。依次测试 3 块和 6 块，每档 600 帧。每块独立认证，发送和加解密重叠执行。ack_ms 是帧准备到接收端验证并回复的中位耗时，over16.67 是超过一帧时间预算的次数。平均吞吐达到 60 帧不代表每帧都按时显示。
