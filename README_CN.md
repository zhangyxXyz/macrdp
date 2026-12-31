# macrdp

[English](README.md) · **简体中文** · [下载 Apple 芯片版](https://github.com/zhangyxXyz/macrdp/releases) · [更新记录](CHANGELOG.md)

macrdp 是用 Rust 和 [IronRDP](https://github.com/Devolutions/IronRDP) 开发的原生 macOS RDP 服务端。
你可以通过 Windows App、Windows 远程桌面连接（mstsc）或 FreeRDP 操作 Mac 当前已登录的桌面。
Mac 重启后，需要先登录一次用户账户。

## 主要功能

- **显示器**　共享实体屏，或使用无头虚拟屏。支持固定分辨率、跟随客户端调整大小和 HiDPI 缩放。虚拟屏在认证后创建，最后一个客户端断开后自动恢复实体屏布局。
- **文件与音视频**　跨设备复制文本、图片和文件，重定向磁盘，在客户端播放 Mac 的声音。可在 **Media** 中启用并重命名远程摄像头和麦克风，客户端也要开启对应设备的转发。
- **控制器**　支持简体中文、繁体中文、英语和日语。可在菜单栏查看会话状态、校验并应用配置。Windows 键和 Alt 键的位置映射可与 Ctrl 编辑快捷键分别设置。
- **锁屏**　Detach 模式下，启用断开锁屏后，服务会先确认 Mac 已锁定再恢复实体屏。自动解锁可单独开启，开启后本机桌面也会解锁。

## 快速开始

1. 使用搭载 Apple 芯片、运行 macOS 14 或更高版本的 Mac。从[本仓库发布页](https://github.com/zhangyxXyz/macrdp/releases)下载 ZIP，将经过 Developer ID 签名和 Apple 公证的 `macrdp.app` 与 `macrdpController.app` 一起放入“应用程序”。
2. 打开 **macrdpController**，按设置向导启动服务，为 **macrdp** 开启屏幕录制和辅助功能权限。
3. 在 **Connection** 中打开 **Allow connections from the network**，选择 **Apply & restart**。在 RDP 客户端输入 `Mac 地址:3390`，使用 Mac 账户短名称和密码登录。

请通过可信局域网或 VPN 连接，避免将 RDP 端口直接暴露在公网。

## 分支与上游

本仓库基于 [clintcan/macrdp](https://github.com/clintcan/macrdp)。
`main` 与上游 `upstream/main` 同步，默认分支 `dev` 在此基础上维护显示器、剪贴板、音视频和控制器等扩展功能。
开发版使用 `vMAJOR.MINOR.PATCH-dev` 标签发布。原项目介绍见[上游 README](README_UPSTREAM.md)。

## 文档

[用户手册](docs/user-manual.md) · [显示设置](docs/display-settings.md) ·
[配置指南](docs/configuration.md) · [构建与命令行](docs/cli.md) ·
[摄像头设置](docs/camera-extension-setup.md) · [发布签名](docs/release-signing.md)

可按 [MIT](LICENSE-MIT) 或 [Apache 2.0](LICENSE-APACHE) 许可使用。
