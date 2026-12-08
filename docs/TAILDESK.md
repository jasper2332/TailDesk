# TailDesk

Windows、Mac 与 Android 双向远控，基于 RustDesk 1.5.1 二次开发，通过 Tailscale 私网连接。无需购买、部署远控服务器。Tailscale 提供组网协调与备用中继，画面与操作由本机远控客户端处理。

源码基线：23e5bb471a040d62f0a6ad52591fb30784265b73，保留上游 AGPL-3.0 许可证。桌面第一版包名和系统服务名沿用 RustDesk，界面使用 TailDesk；系统权限列表中按实际应用名查找。

## 两台电脑如何使用

1. Windows、Mac 分别安装 [Tailscale](https://tailscale.com/download)，登录同一账号，确认两台设备都出现在设备列表中。
2. 在两台电脑启动本项目构建的客户端。Windows 分发整个 Release 目录，不能只复制 rustdesk.exe；Mac 将 RustDesk.app 放入“应用程序”。
3. Mac 按提示授予屏幕录制、辅助功能权限；键鼠仍不可用时检查输入监控。Windows 通过客户端安装系统服务，并在已登录的 Tailscale 中启用 Preferences → Run unattended，以便注销和重启未登录时仍可联网。
4. 被控端先启用“允许此电脑被控制”（默认关闭），并设置访问密码。主控端从 Tailscale 设备列表选择另一台电脑，连接其 100.x.x.x 地址；输入对端密码后进入远控。
5. 分别完成 Windows 控制 Mac、Mac 控制 Windows 的操作，再验证剪贴板、锁屏后重连、网络中断后重连。

首次登录 Tailscale、macOS 权限授权和 Windows 服务安装，需要在对应电脑上完成。被控电脑需要开机、联网并运行被控服务。

macOS 调用 Tailscale 子进程时继承父环境并显式设置 `TAILSCALE_BE_CLI=1`，避免后台服务缺少终端环境变量时误启动 GUI、无法返回状态 JSON。[官方 CLI 说明](https://tailscale.com/docs/reference/tailscale-cli?tab=macos)

现有 `v0.1.0-preview` Mac 包早于此修复：后台部署时需在被控服务 LaunchAgent 的 `EnvironmentVariables` 中加入 `TAILSCALE_BE_CLI=1`，并重载该服务。保留一个被控服务任务，避免多个任务争抢 IPC 和监听端口；Windows 包不受此问题影响。

Windows 也可用 tailscale set --unattended=true 启用 Tailscale 无人值守。Mac 的 Tailscale 图形客户端随用户登录会话运行，普通锁屏与注销、重启后未登录分别验收。[Tailscale 无人值守说明](https://tailscale.com/docs/how-to/run-unattended)

连接卡顿时先看实际网络路径：首页设备列表会显示直连或默认中继节点，也可点击“探测直连”或运行 `tailscale ping <对端100.x地址>`。若反复掉入海外中继且延迟飙升，通常可按以下零成本步骤排查：[官方连接机制](https://tailscale.com/docs/reference/connection-types)

- **代理软件绕过 Tailscale**：确保 Clash / TUN 放行 `Tailscale` 进程、STUN (`UDP 3478`)、WireGuard (`UDP 41641`) 及 `100.64.0.0/10` / `fd7a:115c:a1e0::/48`，避免 STUN 探测走代理导致 `MappingVariesByDestIP=true` 破坏打洞或锁去欧美节点。
- **在 Tailscale ACL 屏蔽远端 DERP**：免费版可在 Tailscale 网页后台 Access Controls 的 `derpMap.Regions` 中禁用欧美区域，仅保留 `tok`/`hkg`/`sin` 等亚太中继兜底。
- **开启双端 IPv6 与路由器 UPnP**：国内家宽和 4G/5G 手机通常具备公网 IPv6，打通后可绕过 IPv4 CGNAT 直连；常驻被控端路由器开启 UPnP/NAT-PMP 也有助于提高 NAT 打洞成功率。

## Android 使用

首版 APK 可安装在 Android 6 及以上的 arm64-v8a 手机；电脑控制手机的点击、滑动等无障碍操作要求 Android 7 及以上。包名 `io.taildesk.android`，应用名 TailDesk，使用固定发布签名以支持后续覆盖升级。

安装包及对应源码见 [Android 预览版下载页](https://github.com/jasper2332/TailDesk/releases/tag/v0.2.0-android-preview)，安装 `TailDesk-android-arm64.apk`。手机远控时关闭 Clash 的 VPN，再开启 Tailscale。

1. 手机安装 Tailscale，登录与电脑相同的网络并连接；确认 TailDesk 包含在 VPN 的应用范围中。
2. 手机控制电脑：在“控制电脑”页输入电脑的 `100.x.x.x` 地址或 Tailscale 设备名（如 `ly-1`），连接后输入电脑端访问密码。连过的电脑会出现在列表中，最近一台显示为“继续上次连接”；长按可改备注名或移除。
3. 电脑控制手机：在手机“共享屏幕”页开启“允许此手机被控制”、设置访问密码，再启动共享服务并按系统提示确认屏幕录制、开启辅助功能。电脑端在“通过地址连接”输入手机显示的 `100.x.x.x` 地址。

现有 Windows/Mac 预览包可直接通过地址连接手机。Android 不依赖手机上的 Tailscale Shell 命令或公共 RustDesk ID：电脑列表复用 RustDesk 最近连接记录中的 `100.x` 条目，设备名通过系统 DNS（Tailscale MagicDNS）解析为 `100.x` 地址。

列表延迟通过对电脑 21118 端口发起 TCP 连接测量，在进入页面、下拉刷新和回到前台时更新；被控端只在登录成功后替换同源旧会话，测量不会打断正在进行的远控。安卓无法读取 Tailscale 的直连/中继状态，延迟较高时仅提示可能经过中继。已建立的会话因切换网络或锁屏断开、重连报“Failed to connect to 100.x:21118”时，TailDesk 构建沿用上游离线重试窗口自动重试约 30 秒。

Android 通过当前应用的活动 VPN 网络读取 `100.64.0.0/10` 内的本机 IPv4，避免使用蜂窝网络的 CGN 地址；同时检查官方 Tailscale 应用是否安装。系统公开 API 不向普通应用提供其他 VPN 的归属 UID，因此需要用户在 Tailscale 中确认连接及应用范围。[Android 网络状态 API](https://developer.android.com/develop/connectivity/network-ops/reading-network-state)

开启手机接入不会代替系统屏幕共享授权。新共享会话需要在手机上确认，辅助功能用于电脑端的点击、滑动和键盘输入；锁屏或系统停止共享后，按手机提示重新授权。[Android 屏幕共享说明](https://developer.android.com/media/grow/media-projection)

屏幕共享授权或 VPN 地址失效后，后台按现有约 5 秒轮询关闭监听并断开远控会话；停止共享服务或关闭手机接入同样结束被控连接。

Android 构建在 Linux 上运行，使用 Flutter 3.24.5、Rust 1.75、NDK r28c、cargo-ndk 3.1.2 和固定 vcpkg 基线。准备签名文件 `flutter/android/key.properties` 后运行：

    python3 scripts/taildesk.py build-android --dry-run
    python3 scripts/taildesk.py build-android --build-number 1

私有 Actions 选择 `platform=android-arm64` 只构建 Android；默认 `all` 沿用三个桌面平台。签名密钥在私有仓库 secrets 中管理，APK、校验信息及对应源码随产物上传。

## 本地开发与构建

构建入口同时启用 Rust tailnet feature 与 Dart TAILDESK=true，两者缺一会得到不同的运行行为。命令均在仓库根目录执行。

    git submodule update --init --recursive
    python3 scripts/taildesk.py fetch-bridge
    python3 scripts/taildesk.py doctor
    python3 scripts/taildesk.py build --dry-run
    python3 scripts/taildesk.py build

Windows 使用 python 替换 python3。脚本不安装系统依赖，不修改服务，不设置密码；doctor 只检查环境，缺依赖时 build 会停止并列出原因。

依赖版本和目录：

- Flutter **3.24.5** 在 PATH 中；项目内 SDK 可通过 PATH="$PWD/.devtools/flutter/bin:$PATH" 加入当前终端。应用保留上游的 extended_text **14.0.0**；桥接工作流为 Flutter 3.22.3 临时使用的 13.0.0 不用于客户端构建。
- Rust：macOS 至少 **1.81**、Windows 至少 **1.75**；cargo、CMake、NASM 在 PATH 中。NASM 使用 2.16.x。
- macOS：完整 Xcode、CocoaPods、pkg-config。只有 Command Line Tools 时无法构建 macOS Flutter 应用。
- Windows：Visual Studio 2022 的桌面 C++ 工作负载及 Windows SDK。当前入口支持 Windows x64。
- vcpkg：固定 9e593bb18ea69cc5095e012465dcd675a822ed0d，设置 VCPKG_ROOT，按仓库 vcpkg.json 安装依赖到其 installed 目录；该基线需要 CMake 4.3 或更高。
- Flutter/Rust 生成桥接文件：fetch-bridge 使用已登录的 gh 查找固定上游提交的成功运行，验证提交后只恢复 bridge-artifact 中指定文件。没有匹配产物会明确失败，不使用其他版本。此入口不运行本机 codegen。

build 执行的核心命令：

    cargo build --locked --release --features flutter,tailnet,hwcodec
    flutter build macos --release --dart-define=TAILDESK=true

Windows 的 cargo 命令附加 --lib，Flutter 目标改为 windows。脚本还复制必要的原生动态库、Windows 虚拟显示 DLL 和 macOS 服务 helper；Mac 会在复制 helper 后重新进行本地 ad-hoc 签名。

产物路径：

- macOS：flutter/build/macos/Build/Products/Release/RustDesk.app
- Windows x64：flutter/build/windows/x64/runner/Release/

## 自动构建

.github/workflows/taildesk.yml 只接受手动触发或其他 workflow 调用。在私有仓库 [TailDesk](https://github.com/jasper2332/TailDesk) 的 Actions 中运行 **TailDesk**：先生成桥接文件，执行 Python/Dart 校验和完整界面 kernel 编译，再在 Windows x64、Mac ARM64、Mac Intel 上构建。工作流只上传 Actions ZIP 产物，可另行整理为私有预览版；不使用商业签名证书。

`platform` 可选 `all`、`windows-x64`、`macos-arm64`、`macos-x64` 或 `android-arm64`，用于单独重建某个平台；默认 `all` 构建三个桌面平台，Android 单独选择。构建脚本固定使用 UTF-8 输出诊断信息，兼容 Windows 默认代码页。

原生 C++ 依赖使用 vcpkg 的 files 二进制缓存，依赖安装成功后立即保存到 Actions 缓存；后续源码编译或打包失败时，可在下次运行复用这些包。

生成桥接文件在 CI 使用上游固定流程；本机直接恢复相同源码版本的桥接产物。桥接与新模块测试已经在远端运行通过，平台应用的实际构建结果以 Actions 日志和产物为准。

当前上游固定提交没有可下载的匹配桥接产物，`fetch-bridge` 会明确报告失败。本项目 Actions 已生成本分支对应的 `bridge-artifact`，可下载并解压到仓库根目录，再执行本地构建检查。

## 当前验证状态与双机验收

已通过 9 项 Dart/Flutter 测试、新模块静态分析和完整 Dart 客户端 kernel 编译。

Android arm64 APK 已构建成功，通过包名、应用名、四个原生库及持久签名检查，四库 ELF 均满足 16KB 对齐。对应源码提交为 `f089322cd3855b43052b82b4b9ac310045897dd0`。[Android 构建记录](https://github.com/jasper2332/TailDesk/actions/runs/41966495982/job/127046150247)。手机与 Windows/Mac 的实际连接、画面和输入操作在安装授权后验收。

Mac ARM64 和 Intel 应用均已构建成功，各通过 3 项原生 Rust 测试。两个安装包均通过本机签名、架构和服务文件检查，ARM64 客户端已在实机成功打开界面。[ARM64 构建记录](https://github.com/jasper2332/TailDesk/actions/runs/41607047882/job/125821872054)、[Intel 构建记录](https://github.com/jasper2332/TailDesk/actions/runs/41607047882/job/125821872009)。

Windows x64 主程序构建、原生 Rust 测试和 ZIP 打包上传均已成功。下载后已检查 ZIP 完整性、主程序及核心 DLL 的 x64 架构，以及 Flutter data 和插件文件。[Windows 构建记录](https://github.com/jasper2332/TailDesk/actions/runs/41612283552/job/125839019203)。

三个平台的完整 ZIP 和 SHA-256 校验值整理在[私有预览版下载页](https://github.com/jasper2332/TailDesk/releases/tag/v0.1.0-preview)，需登录有仓库权限的 GitHub 账号。包中的 Mac 应用名和 Windows 程序名仍分别为 RustDesk.app、rustdesk.exe。

用户已于 2026-11-04 实机确认 Windows → Mac 能够连接并显示桌面，2026-11-05 确认 Mac → Windows 同样正常。键鼠输入、剪贴板、多屏、UAC、锁屏后重连和重启恢复继续按下表验收。

对上游现有文件的修改范围如下；关闭 `tailnet` feature 与 `TAILDESK` define 时沿用上游连接和界面路径。

| 现有文件 | 改变及原因 |
|---|---|
| Cargo.toml、src/lib.rs、src/rendezvous_mediator.rs | 增加可选 profile 和模块入口，选用 Tailscale 专用监听 |
| src/client.rs | 拒绝非 Tailscale IPv4 目标，封住旧 ID、域名和中继入口 |
| src/common.rs、src/hbbs_http/sync.rs | 该 profile 关闭公共 NAT/注册探测、API 及 HTTP 同步 |
| src/platform/macos.rs | 该 profile 停用上游后台更新，防止自定义客户端被替换 |
| flutter/lib/desktop/pages/desktop_home_page.dart | 接入自己的首页，保留原有权限遮罩和授权入口 |
| flutter/lib/common.dart | 自定义客户端停用上游更新提示 |
| src/server.rs、src/server/connection.rs | 仅 `tailnet` profile 下在连接订阅与销毁时触发同源 IP 旧远程会话替换和注销 |
| src/tailnet.rs | Android 通过已有 JNI 获取获准共享的 VPN 地址；启用 TCP Keepalive、桌面端关闭接入清理、同端脏连接替换与抗抖动低频 CLI 轮询 |
| flutter/lib/mobile/pages/home_page.dart、server_page.dart | 仅 Android TailDesk 构建接入专用控制页和手机信息卡，保留原录屏、辅助功能与连接确认流程 |
| flutter/lib/models/model.dart | 仅 TailDesk 构建：已建立的 Tailscale 直连会话重连失败时，复用上游离线自动重试窗口 |
| Android MainActivity.kt、MainService.kt | 增加只读 VPN 地址接口和打开 Tailscale 应用入口，保证共享授权状态对 JNI 后台线程可见 |
| AndroidManifest.xml、app/build.gradle | 增加 Tailscale 包查询及品牌占位符，TailDesk 构建使用独立包名、Android 6+ 和持久签名 |
| scripts/taildesk.py、taildesk.yml | 增加 Android 单平台构建、签名、原生库检查与对应源码产物 |
| README.md、.gitignore | 增加项目入口说明，忽略本地工具链、日志和构建产物 |

| 项目 | 验收方法 |
|---|---|
| 两端网络 | 两台设备登录 Tailscale，实际记录 direct/relay 和延迟 |
| Windows → Mac | 打开窗口、键鼠输入、文本剪贴板、多屏切换 |
| Mac → Windows | 相同操作，并检查 UAC 场景 |
| Android ↔ Windows/Mac | 分别连接、显示画面、触摸与键鼠操作，停止手机共享后确认被控连接结束 |
| 无人值守 | 锁屏后重连、注销、服务自动启动、断网恢复 |
| 重启 | Windows 重启后恢复；Mac 按实际机型、系统和 FileVault 状态单独验证 |
| 出包 | 对每个平台记录构建命令、退出码和产物路径 |

参考：[RustDesk 源码](https://github.com/rustdesk/rustdesk/tree/1.5.1)、[Tailscale 与 RustDesk 官方配置](https://tailscale.com/docs/solutions/access-remote-desktops-with-rustdesk)、[macOS 构建依赖](https://rustdesk.com/docs/en/dev/build/osx/)。
