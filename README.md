<p align="center">
  <img src="assets/title-96.png" width="80" alt="">
</p>
<h1 align="center">Tern</h1>
<p align="center"><strong>轻量小巧的 Clash 替代方案</strong></p>
<p align="center">在 macOS 菜单栏或 Windows 系统托盘里切换节点、查看网速，一键开关代理。</p>
<p align="center">
  <a href="https://github.com/Bavoch/Tern/releases/download/v2027.01.01.1/Tern-1.0.1-macOS-arm64.zip"><strong>下载 macOS 版</strong></a>　·　
  <a href="https://github.com/Bavoch/Tern/releases/download/v2027.01.01.1/Tern-0.1.1-Windows-x64.zip"><strong>下载 Windows 版</strong></a>　·　
  <a href="#安装与连接">安装指南</a>
</p>
<p align="center">
  <a href="https://github.com/Bavoch/Tern/releases"><img alt="最新版本" src="https://img.shields.io/github/v/release/Bavoch/Tern?label=release&amp;color=385c7a"></a>
  <a href="https://github.com/Bavoch/Tern/releases"><img alt="发布资源累计下载次数" src="https://img.shields.io/github/downloads/Bavoch/Tern/total?color=385c7a"></a>
  <a href="LICENSE"><img alt="GPL-3.0-only" src="https://img.shields.io/badge/license-GPL--3.0--only-385c7a"></a>
</p>

> [!NOTE]
> **本项目 100% 由 AI 开发。** 测试尚未覆盖所有使用场景，你可能会遇到 Bug 或兼容性问题。反馈前请隐去订阅链接、密钥和 IP 地址。
>
> 如果你遇到问题，欢迎[提交 Issue](https://github.com/Bavoch/Tern/issues)，附上使用环境和复现步骤。

<p align="center">
  <img src="assets/readme/home-dark.png" width="360" alt="macOS 首次打开 Tern，主面板显示添加订阅和实时网速">
  <img src="assets/readme/settings-dark.png" width="360" alt="macOS 设置面板，包含订阅管理、分流与局域网共享">
</p>

<p align="center"><sub>macOS · 首次打开与设置</sub></p>

## 日常使用

- **自动选线**　让 Tern 按延迟选择线路，或固定使用你指定的节点。
- **多订阅管理**　在同一个面板里添加、刷新和切换订阅。
- **实时网速**　展开面板就能看到当前上传和下载速度。Mac 上还可查看服务商提供的流量用量和重置时间。

## 体积与性能

在同一台 Mac 上，Tern 的应用体积比 Clash Verge Rev 小约 **71%**。两者随附的 Mihomo 内核在本地请求结束后，内存占用相近。

| macOS 实测 | Tern 1.0.1 | Clash Verge Rev 2.6.0 |
| --- | ---: | ---: |
| 应用包大小（含内核） | 61.18 MB | 212.25 MB |
| 主程序文件大小 | 2.05 MB | 51.65 MB |
| 内核端口就绪耗时 | 22.53 ms | 17.90 ms |
| 内核空闲内存 | 14.66 MB | 14.55 MB |

Tern 在没有订阅、未连接、面板收起时，主进程平均占用 **17.21 MB** 内存。上表的内核测试独立运行，不能据此推算两款客户端连接后的总占用。

<details>
<summary>测试条件与原始数据</summary>

2027-01-02，Apple M1 Max，macOS 26.5。Tern 来自 [v2027.01.01.1](https://github.com/Bavoch/Tern/releases/tag/v2027.01.01.1)，Clash Verge Rev 为 2.6.0+autobuild.1129.9724aa6。应用包按 .app 内普通文件的字节数求和，跳过符号链接，1 MB = 1,000,000 字节。Clash Verge Rev 包含标准和 Alpha 两个内核。

分别启动随附的标准内核，使用相同的本地直连规则、独立临时目录和随机回环端口。计时从创建进程到首次 TCP 连接成功，随后等待 300 ms，经 SOCKS5 访问本机 HTTP 服务。12 次请求均收到 204。这个时间只反映端口就绪，不能代表完整应用启动时间或公网延迟。

请求结束 1 秒后开始采样，每秒一次，共 5 次。每轮内存取物理占用（`ri_phys_footprint`）均值，CPU 用进程消耗的 CPU 时间除以采样时长，单核满载为 100%。每个内核各运行 6 轮，首轮预热，表格取后 5 轮中位数。

| 预热后的五轮 | Tern · Mihomo 1.19.35 | Clash Verge Rev · Mihomo 1.19.34 |
| --- | --- | --- |
| 端口就绪（ms） | 20.46 / 16.87 / 23.30 / 22.53 / 30.89 | 17.30 / 25.90 / 18.39 / 17.90 / 17.14 |
| 内存（MB） | 14.681 / 14.795 / 14.664 / 14.451 / 14.582 | 14.500 / 14.697 / 14.550 / 14.238 / 14.582 |
| 单核 CPU 中位数 | 0.0002% | 0.0002% |

Tern 主进程使用空白用户目录单独启动，等待 3 秒后每秒采样一次，持续 15 秒，共 16 个样本。以上数据仅适用于本次 Mac 测试。

</details>

## 安装与连接

| 平台 | 下载 | 导入订阅需要 |
| --- | --- | --- |
| macOS 13 及以上 · Apple 芯片 | [1.0.1 · 23.15 MB](https://github.com/Bavoch/Tern/releases/download/v2027.01.01.1/Tern-1.0.1-macOS-arm64.zip) | Python 3，已附 PyYAML |
| Windows x64 | [0.1.1 · 22.75 MB](https://github.com/Bavoch/Tern/releases/download/v2027.01.01.1/Tern-0.1.1-Windows-x64.zip) | Python 3 和 PyYAML |

两个 ZIP 均包含 Mihomo。Tern 不提供节点，请准备可信的 HTTPS Clash YAML 订阅地址。

<details>
<summary>解压、安装依赖与系统安全提示</summary>

- **macOS**　解压后将 `Tern.app` 拖入「应用程序」。发行包采用 ad-hoc 签名，未经 Apple 公证，系统可能阻止打开。当前仅支持普通代理模式。
- **Windows**　解压整个目录，将 `Tern.exe` 和 `mihomo.exe` 放在一起。确保能在终端运行 `python`，执行 `python -m pip install PyYAML`，再用 `python -I -c "import yaml"` 检查依赖。发行包未经 Authenticode 签名，可能触发 SmartScreen 提示。

打开前请核对 [SHA-256 校验值](https://github.com/Bavoch/Tern/releases/download/v2027.01.01.1/SHA256SUMS.txt)。

</details>

1. 打开 Tern，在菜单栏或系统托盘点击图标，进入「设置 → 订阅管理」添加订阅。
2. 点击主面板的节点名称，保留「自动优选」或手动选择节点。
3. 关闭其他客户端的系统代理，再打开 Tern 的代理开关。

## 常见问题

<details>
<summary>打开代理后，部分应用仍无法连接怎么办？</summary>

先检查应用是否遵循系统代理。手动指定代理端口时，以面板显示的端口为准，默认是 `7890`。如必须使用该端口，先退出占用它的客户端，再重新打开 Tern 的代理开关。

macOS 当前发行包仅支持普通代理。Windows [增强模式](docs/guide.md#增强模式)需要管理员授权，网络接管和异常恢复仍需在目标设备上验证。

</details>

<details>
<summary>收起面板会断开代理吗？</summary>

不会。Tern 会继续在后台运行。要断开连接，请关闭代理开关或点击「退出」。

</details>

## 参与开发

[macOS 构建](docs/guide.md#macos-开发版) · [Windows 构建](docs/guide.md#从源码运行) · [提交前检查](docs/guide.md#提交前检查) · [双端测试](https://github.com/Bavoch/Tern/actions/workflows/checks.yml) · [反馈问题](https://github.com/Bavoch/Tern/issues)

请用虚构的节点和订阅地址编写测试。提交问题前，请隐去日志和截图中的订阅链接、密钥、IP 和个人信息。

Tern 自有代码采用 [GPL-3.0-only](LICENSE) 许可。第三方组件见[第三方声明](THIRD_PARTY_NOTICES.md)。
