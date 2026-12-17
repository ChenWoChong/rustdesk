# 5K 分支代码审查与复测

[测试报告](results.md) · [调研依据](research.md) · [后续计划](plan.md)

2026-12-17，分支 `feat/macos-thunderbolt-nv12-5k`。基线 `0260b05d2`，集成版本 `99d4cdc8a`，本次修复 `0eb1adbd0`、`acb7618f0`。可以作为明确选择启用的实验分支继续验证。尚不建议默认开启或替换正式安装。

## 1. 审查发现

### 原始视频可能在纹理未准备好时取代常规视频

**影响。** 已经解密不代表已有窗口能显示。旧调用没有上报是否成功提交。纹理未注册、指针为空、尺寸与已知会话不匹配或显示关闭时，首帧可能被丢弃，接收线程却标记为激活并退订 H.265。若此时桌面停止变化，可能长时间停在旧画面。这是代码路径分析，尚无证据证明它就是早期所有闪屏的根因。

**修复。** `0eb1adbd0` 区分三种返回结果。未调用插件表示没有提交。已调用插件时，再区分是否需要给 Flutter 发送纹理类型切换事件。原先的布尔值只表示是否通知 UI，不能直接把它当作接收成功。至少有一个匹配窗口完成调用才计数并暂停常规视频。首帧被拒绝则保持原订阅，运行中被拒绝则退出原始通道并请求恢复。关闭与首帧激活使用同一个套接字锁，防止关闭后重新置为激活。旧视频被抑制时不再计入展示统计。

**证据边界。** 插件函数没有返回 GPU 是否成功呈现。修复可以确认调用前检查是否通过，仍不能判断插件内部失败。常规 H.265 也可能使用同一纹理，因此整个显示层失效仍需单独恢复。实际双机验证了正常接入和进程中断，未在运行中强制制造空纹理、并发关窗与尺寸不一致。

### 首帧前的心跳会让独立测试工具丢失接收序号

**影响。** 独立接收循环用“已完成视频帧数为零”决定是否初始化。第一条记录如果是心跳，记录序号前进，但视频计数回到零。下一轮重建接收对象，导致合法帧头按错误序号校验，报 `receive failed -2`。RustDesk 内嵌接收循环没有用视频计数初始化，不属于这个故障。

**修复。** `acb7618f0` 按实际接收对象是否存在判断初始化，仅在尺寸切换试验的正数边界重建。没有放宽认证或跳过校验。相同的前置心跳 4K 测试流，旧接收端退出码 8，修复版完整校验 600 帧，59.96 fps。

## 2. 改动影响范围

下表相对于 `0260b05d2`。通用路径只增加接入所需的判断与返回结果。没有修改 RustDesk protobuf、子模块、系统网络设置或应用的持久偏好。

| 现有路径 | 变化、原因和回归关注点 |
| --- | --- |
| [build.rs](../../build.rs) | macOS Flutter + hwcodec 构建链接 Objective-C 接收器，复用已有 libsodium。需要检查非目标构建不依赖新符号 |
| [src/client/thunderbolt.rs](../../src/client/thunderbolt.rs) | 仅在上述配置注册可选模块，原来的档位与积压策略不变 |
| [src/client/io_loop.rs](../../src/client/io_loop.rs) | 连接视频线程、质量状态、显示切换、隐私和录制。原始视频激活时抑制重复的压缩画面与计数，退出时恢复订阅 |
| [src/client/helper.rs](../../src/client/helper.rs) | 质量状态增加可选格式，区分 NV12、BGRA 和压缩视频 |
| [src/flutter.rs](../../src/flutter.rs) | 报告原始格式，区分插件调用与纹理类型事件。兼顾一个会话有多个窗口，继续向所有匹配窗口交付 |
| [src/ui_session_interface.rs](../../src/ui_session_interface.rs) | 仅 macOS Flutter 硬件路径返回是否提交。原始接收线程通过泛型会话调用，只有渲染端知道纹理状态，因此必须跨此接口传递。普通视频仍按原逻辑展示 |
| [flutter/lib/common.dart](../../flutter/lib/common.dart) | 在实验入口且目标匹配时优先把窗口放到 5K 屏并请求全屏，避免恢复到外接屏。禁用实验定位后仍可能恢复原保存的全屏状态 |
| [build.sh](../../res/macos-nv12/build.sh) | 编入共用传输代码和 VideoToolbox，更新采集用途说明。重签名可能触发重新授权 |
| [media.h](../../res/macos-nv12/media.h)、[media.m](../../res/macos-nv12/media.m) | 传入尺寸与模式，处理采集格式、独立光标、锁屏与屏幕变化、原生显示区域。集成模式检查原生尺寸，独立工具可缩放 |
| [run.sh](../../res/macos-nv12/run.sh) | 增加模式选择、地址与路由校验和本次进程参数，保留独立验证入口 |
| [send-live.sh](../../res/macos-nv12/send-live.sh) | 核对 SSH 端点与允许模式，经 LaunchServices 启动已授权程序，区分定长测试和持续会话 |
| [stream.m](../../res/macos-nv12/stream.m) | 分开处理视频、补色与心跳，支持持续会话、合成、切换与校验。避免初始心跳重置接收器 |
| [使用说明](../macos-thunderbolt.md)、[构建说明](../../res/macos-nv12/README.md) | 明确两种入口、独立权限、支持范围与恢复步骤，防止混淆正式和实验路径 |

新增 [Rust 接收线程](../../src/client/thunderbolt/nv12.rs) 管理本次会话的连接、密钥交接、统计和回退。[wire.h](../../res/macos-nv12/wire.h) 与 [wire.m](../../res/macos-nv12/wire.m) 实现条带认证、缓冲池、双帧流控和静态参考图。[wire_test.m](../../res/macos-nv12/wire_test.m) 验证不完整及被篡改的图像不会交给显示层。

## 3. 已运行的检查

- iMac 使用既有 CI 生成的桥接文件，Rust 1.81.0 离线 Release 构建，启用 `flutter,hwcodec,unix-file-copy-paste`。构建成功，有 13 个 Rust 警告，另有旧部署目标的系统 API 可用性警告。未重新生成 Flutter 桥接代码。
- 将修复后的动态库装入独立实验应用副本，临时签名后运行 `codesign --verify --deep --strict`。Mac mini 使用已授权采集程序，避免替换签名。切到 NV12、停止重复编码、主动中断和恢复 H.265 见[实测第 4 节](results.md)。测试完成后退出，源屏保持 4096 × 2304。
- 独立工具重新编译、签名检查、脚本语法检查、静态图逐字节对比、5K 和 4K 回环通过。使用 AddressSanitizer 和 UndefinedBehaviorSanitizer 检查最后一块截断及篡改，通过。此前还验证了双方随机密钥不同时发送端拒绝开始采集。
- 按下列方式单独编译两个模块的五个测试，覆盖目标匹配、画质档位、积压刷新、最后一帧展示和抓屏节奏。这五项不覆盖 Flutter 原生插件。未跑全仓、跨平台 CI 或老版本完整互通矩阵。

```sh
work=$(mktemp -d)
printf '#[path="%s/src/client/thunderbolt.rs"] mod thunderbolt;\n#[path="%s/src/server/video_service/macos_pacing.rs"] mod pacing;\n' "$PWD" "$PWD" > "$work/units.rs"
rustc +1.81.0 --edition 2021 --test "$work/units.rs" -o "$work/units"
"$work/units"
for f in res/macos-nv12/*.sh res/macos-thunderbolt.sh; do bash -n "$f" || exit 1; done
```

### 前置心跳复现

在 macOS 仓库根目录用 Bash 执行。只改变临时副本的合成发送顺序，不启动真实抓屏。需要可用的 libsodium、OpenSSL、Xcode 和空闲的回环端口 45921。要比较旧版，可从 `99d4cdc8a` 导出同目录构建旧接收器，只替换最后的接收程序。

```bash
set -euo pipefail
work=$(mktemp -d)
cp -R res/macos-nv12 "$work/probe"
sed -i '' '/^        if (verify) {/i\
        if (tx \&\& i == 0 \&\& rd_write_frame(wire, NULL, RD_IDLE)) exit(4);
' "$work/probe/stream.m"
"$work/probe/build.sh" "$work/early"
res/macos-nv12/build.sh "$work/receiver"
mkfifo "$work/key"
trap 'rm -f "$work/key"' EXIT
"$work/early" send 127.0.0.1 127.0.0.1 bench4 <"$work/key" &
sender=$!
openssl rand 32 | tee "$work/key" | "$work/receiver" receive 127.0.0.1 127.0.0.1 bench4
wait "$sender"
```

## 4. 保留的风险

- 采集依赖 SSH、宿主用户的独立录屏权限和固定端口。没有通用配对、通道版本协商或面向不可信网络的独立安全审计。手动设置环境变量可绕过启动脚本的路由预检，不能把它当作安全边界。
- 锁屏与用户切换使用通知退出。启动前已经锁屏、录屏权限运行中被撤销、多个观看端和隐私状态竞态仍需验证。键鼠、特殊快捷键、剪贴板与音频不在本轮验收范围。
- 初始匹配只支持单个 Mac 主屏。若帧布局带额外行填充或与预期不符，传输会拒绝，不能按紧密排列盲读。长时间无新采集但仍有心跳时，单靠网络超时无法识别桌面冻结。
- 数据通道使用同一会话密钥做模式证明和记录保护，流控确认不带独立认证。后续在新版本中评估用途分离、双向握手、流控完整性和协议升级。当前不承诺无缝重连或自动从 H.265 返回 NV12。
