# Tern

<img src="assets/title-96.png" width="72" alt="Tern">

> [!NOTE]
> **本项目 100% 由 AI 开发。** 测试尚未覆盖所有使用场景，你可能会遇到 Bug 或兼容性问题。反馈前请隐去订阅链接、密钥和 IP 地址。
>
> 如果你遇到问题，欢迎[提交 Issue](https://github.com/Bavoch/Tern/issues)，附上使用环境和复现步骤。

Tern 是一款轻量的桌面代理客户端，常驻 macOS 菜单栏或 Windows 系统托盘。你可以管理多个订阅、测量节点延迟、自动优选线路，也可以固定使用某个节点。

**[下载最新版本](https://github.com/Bavoch/Tern/releases/latest)** · [构建与使用指南](docs/guide.md) · [反馈问题](https://github.com/Bavoch/Tern/issues)

## 下载与安装

| 平台 | 下载 | 使用前准备 |
| --- | --- | --- |
| macOS 13+，Apple Silicon | [Tern 1.0.1 ZIP](https://github.com/Bavoch/Tern/releases/download/v2027.01.01.1/Tern-1.0.1-macOS-arm64.zip) | 解压后将 Tern.app 拖入「应用程序」。订阅导入需要 Python 3，包内已附 PyYAML。 |
| Windows x64 | [Tern 0.1.1 ZIP](https://github.com/Bavoch/Tern/releases/download/v2027.01.01.1/Tern-0.1.1-Windows-x64.zip) | 解压整个目录，保留 Tern.exe 与 mihomo.exe 在一起。订阅导入需要可从 PATH 调用的 python.exe 和 PyYAML，可运行 `python -m pip install PyYAML`，再用 `python -I -c "import yaml"` 验证隔离模式下可用。 |

两个包均包含 Mihomo 内核，无需另行下载。Tern 不提供订阅或节点，请自行准备可信的 HTTPS Clash YAML 订阅地址。

macOS 版采用 ad-hoc 签名，未经 Apple 公证，当前发行包仅支持普通代理模式。Windows 版未经 Authenticode 签名，系统可能显示安全提示。请先核对 [SHA-256 校验值](https://github.com/Bavoch/Tern/releases/download/v2027.01.01.1/SHA256SUMS.txt)。Windows 包在 GitHub 的 Windows x64 环境构建。增强模式的系统授权和真实网络接管仍需单独验证。

## 第一次连接

1. 在菜单栏或托盘打开 Tern，进入「设置 → 订阅管理」，添加订阅。
2. 点击节点名称，保留自动优选或选定一条线路。
3. 关闭其他客户端的系统代理，再打开 Tern 的代理开关。默认使用端口 7890，遇到占用时请以面板显示的端口为准。
4. 使用完毕后关闭代理开关或从菜单退出。收起面板会让 Tern 在后台运行。

订阅链接、日志和运行配置可能含有凭据。提交问题前请隐去链接、密钥、IP 和个人信息。

## 从源码构建

- [macOS 构建与测试](docs/guide.md#macos-开发版) 使用 Swift、AppKit 和 SwiftUI。
- [Windows 构建与测试](docs/guide.md#从源码运行) 使用 Rust、MSVC 和 Win32。
- 发布包对应的源码见 [版本标签](https://github.com/Bavoch/Tern/tree/v2027.01.01.1)。从源码构建时，按平台准备指定版本的 Mihomo。

## 参与开发

提交前请运行[对应平台的检查](docs/guide.md#提交前检查)。[GitHub Actions](https://github.com/Bavoch/Tern/actions/workflows/checks.yml) 会在合并请求和 `main` 更新时运行双端测试。请使用虚构的节点和订阅地址编写测试。

## 许可证

Tern 的自有代码采用 [GNU GPL v3.0](LICENSE)（GPL-3.0-only）。第三方组件沿用各自的许可证，详见 [第三方声明](THIRD_PARTY_NOTICES.md)。
