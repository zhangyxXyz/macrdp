# Changelog / 更新记录

This fork uses `vMAJOR.MINOR.PATCH-dev` for development releases. Older packages may omit
`-dev`. Check `SOURCE_COMMIT` in the archive to identify the exact build.

本仓库的开发版统一使用 `vMAJOR.MINOR.PATCH-dev`。部分旧包未带 `-dev` 后缀，可通过包内的 `SOURCE_COMMIT` 确认具体构建。

## v1.1.0-dev

| Area / 模块 | English | 简体中文 |
| --- | --- | --- |
| Connection / 连接 | Blank recovery now defaults on for eligible H.264 clients. Platform detection distinguishes macOS from iOS. Set `BLANK_RECOVERY=0` if a working session unexpectedly reactivates or disconnects. | H.264 黑屏恢复默认开启，结合客户端平台区分 macOS 和 iOS。若正常会话出现误重连，可设 `BLANK_RECOVERY=0` 关闭。 |
| Security / 安全 | Automatic unlock rechecks the lock before each key. UDP changes isolate video feedback and limit unauthenticated peers. | 自动解锁逐键确认锁定状态，UDP 按传输路径处理视频反馈并限制未认证连接。 |
| Smart cards / 智能卡 | Update the handler to bridge protocol 3 to reset the client card. The installer preserves a custom USB trigger. | 使用智能卡时请同步更新处理程序至桥接协议 3，使复位传递到客户端卡片。升级保留自定义 USB 触发设备。 |
| Video / 画面 | Preserve the final bitmap update on idle desktops and reduce traffic for scaled displays. Keep the existing Detach lock, physical display recovery and headless lifecycle. | 位图模式保留静止前的最后一次更新，减少缩放画面的传输量。保留现有 Detach 锁屏、实体屏恢复及无显示器连接流程。 |
| Controller / 控制器 | Keep draft edits during Apply and check the restarted listener alongside configuration validation and rollback. | 应用设置期间保留新编辑，重启后检查监听端口，继续提供配置校验和失败回滚。 |
| Input and permissions / 输入与权限 | Forward Print Screen as F13 and mouse side buttons as back and forward. Fix Screen Recording recognition on Intel Macs. | Print Screen 映射到 F13，支持鼠标侧键前进和后退。修复 Intel Mac 上的录屏权限识别。 |

## v0.20.0-dev

Install both apps together. In **Media**, update the microphone driver once to use session-only visibility. Updating the driver briefly interrupts Mac audio.

请同时替换服务端和控制器。要使用「仅在会话期间显示」功能，请在「媒体」中更新一次麦克风驱动，更新时 Mac 声音会短暂中断。

| Area / 模块 | English | 简体中文 |
| --- | --- | --- |
| Audio / 音频 | Remote-only playback now follows system output, keeping separate virtual routes such as BlackHole available. Select a specific device or all outputs in Media. | 仅远程播放默认跟随系统输出，保留 BlackHole 等独立虚拟声卡的传音。在「媒体」中可指定设备或选择全部输出。 |
| Server / 服务端 | Report readiness after binding and correct the macOS port 3389 instructions. | 端口绑定成功后再记录监听状态，修正 macOS 上 3389 端口的权限说明。 |
| Mouse / 鼠标 | Fix sliders reverting on release in Chromium apps when the pointer stops before mouse-up. | 修复在 Chromium 应用中拖动滑块、停稳后松手时滑块回弹的问题。 |
| Video / 视频 | Turning off H.264 also turns off video migration while keeping UDP available for audio. | 关闭 H.264 时一并关闭 UDP 视频迁移，保留已开启的 UDP 音频通道。 |
| Controller / 控制器 | Switch between English, Simplified Chinese, Traditional Chinese and Japanese. Use the setup guide to check Screen Recording and Accessibility. The service can apply grants when idle. | 支持英语、简体中文、繁体中文和日语切换。设置向导可检查屏幕录制和辅助功能权限，服务可在空闲时重启以应用新权限。 |
| Security / 安全 | Keep passwords out of process arguments when saving to Keychain. Restrict local access to redirected drives. See [GHSA-w8w5-9q5x-4v5p](https://github.com/clintcan/macrdp/security/advisories/GHSA-w8w5-9q5x-4v5p). | 写入钥匙串时避免在进程参数中暴露密码，收紧本机其他账号对重定向磁盘的访问。 |
| Microphone / 麦克风 | Prefer 44.1 kHz stereo. Keep correcting 22.05 kHz mono streams that clients report as 44.1 kHz. Neither change requires a driver update. | 优先协商 44.1 kHz 双声道。单声道仍保留 22.05 kHz 半采样率补偿，避免变调和断续。两项修复均无需更新驱动。 |
| Connection / 连接 | Skip off-screen windows and the login bandwidth test to reduce startup delay. With disconnect locking active, detect a dead TCP connection in about 10 seconds. Set `TCP_DROP_SECS=0` to use system timeouts. | 跳过屏幕外窗口和登录测速，缩短首帧等待时间。断连锁屏生效时，默认约 10 秒识别失效的 TCP 连接。可设置 `TCP_DROP_SECS=0` 使用系统超时。 |
| Input and camera / 输入与相机 | Release temporary objects after keyboard and mouse events, fix screenshot selection dragging and reduce camera progress logs to once a minute. | 及时释放键鼠事件产生的临时对象，修复截图选区无法拖动调整的问题，将摄像头常规进度日志降至每分钟一次。 |
| Media / 音视频 | Optionally hide the microphone when no client is sending audio and no app is recording. Rename it even while hidden. Reduce ScreenCaptureKit overhead during audio capture. | 可选择在客户端停止转发且本机应用结束录音后隐藏麦克风。隐藏时仍可改名。降低 ScreenCaptureKit 采集音频时的开销。 |
| Display and input / 显示与输入 | Adjust cursor size, switch apps with the mouse and get sharper text on small bitmap clients. Adaptive H.264 resets its bitrate estimate after a live resize. | 支持调节鼠标指针大小、用鼠标选择切换目标，改善小屏位图客户端的文字清晰度。动态调整分辨率时重新估算 H.264 自适应码率。 |
| Reliability / 稳定性 | Monitor the RDP main thread for stalls, isolate slow shortcut handling and log unresponsive clipboard requests. | 检测 RDP 主线程卡死，避免快捷键处理阻塞会话，并在客户端剪贴板请求无响应时记录警告。 |
| Configuration / 配置 | Support inline comments and more boolean spellings in both apps while keeping configuration checks before restart. | 服务端与控制器统一支持行尾注释和多种布尔值写法，保留重启前配置校验。 |
| Sign-in / 登录 | Improve NTLM sign-in compatibility and apply login limits to loopback addresses behind a local relay. | 改善 NTLM 登录兼容性，本机中继转发的回环地址也受登录限流保护。 |

## v0.18.1-dev

| Area / 模块 | English | 简体中文 |
| --- | --- | --- |
| Audio / 音频 | Reopen ScreenCaptureKit when it returns only silence while the Mac is playing audio after a display resize. Remote-only playback uses its own recovery logic. | 调整分辨率后，如果 Mac 正在播放而屏幕音频捕获持续无声，服务会自动重建音频流。「仅远端播放」沿用独立的恢复逻辑。 |
| Video / 视频 | With adaptive H.264 bitrate enabled, restore picture quality faster after temporary congestion. | 开启 H.264 自适应码率时，短暂拥塞过后画面能更快恢复清晰。 |
| Relay / 中继 | Enable a private socket in Advanced for a local tunnel or reverse proxy that sends PROXY v2. Login limits and logs use the original client address. Disabled by default. | 高级设置中可开启本机中继套接字，供支持 PROXY v2 的隧道或反向代理使用。登录限流和审计按客户端原始地址记录，默认关闭。 |
| Dependencies / 依赖 | Update `p521` to 0.14.1, `ecdsa` to 0.17.1 and `elliptic-curve` to 0.14.3 for RUSTSEC-2026-0662. | 更新认证相关的密码学依赖，修复 RUSTSEC-2026-0662 涉及的依赖版本。 |

## v0.18.0-dev

**Upgrading from v0.18.0?** Download the [development release](https://github.com/zhangyxXyz/macrdp/releases) and replace both apps together. Update the smart-card handler if prompted.

**从 v0.18.0 升级时**，请下载[开发版](https://github.com/zhangyxXyz/macrdp/releases)，同时替换服务端和控制器。使用智能卡时按提示更新处理程序。

| Area / 模块 | English | 简体中文 |
| --- | --- | --- |
| Virtual displays / 虚拟屏 | Reuse a per-user display identity across restarts so macOS can retain its profile and layout. Use a separate identity if another instance already holds it. [Upstream #361](https://github.com/clintcan/macrdp/pull/361) | 同一用户重启服务后复用虚拟屏标识，减少重复的色彩配置，并保留显示设置。标识被另一实例占用时使用备用标识。 |
| Disconnects / 断开恢复 | Keep the Detach display awake through restoration. Check each physical monitor after removing the last virtual display, retry detection if macOS leaves virtual copies, and recheck monitors attached during a headless session. | Detach 模式在恢复期间保持显示器唤醒。移除最后一块虚拟屏后，逐台核实实体屏输出，遇到虚拟占位屏时重新检测，并复查无头会话期间接入的显示器。 |
| Video / 视频 | Enable H.264 and RDP network auto-detection by default. Add experimental multi-monitor support and an option to make the remote display primary. UDP transport remains opt-in. | 默认开启 H.264 和 RDP 网络自动探测。新增实验性多屏支持，可将远程显示器设为主屏。UDP 传输仍需手动开启。 |
| Media / 音视频 | Bundle the camera extension and microphone driver with the controller. Rename Remote Camera and Remote Microphone in **Media** without rebuilding. | 控制器内置摄像头扩展和麦克风驱动。可在 **Media** 中为 Remote Camera 和 Remote Microphone 改名，无需重新构建。 |
| Security / 安全 | Harden UDP, login lockout and local helper channels. Move statistics to a private Unix socket and preserve macOS quarantine on files pasted through File Provider. | 加强 UDP、登录锁定和本机辅助通道保护。统计接口改用私有 Unix 套接字，按需粘贴的文件保留 macOS 下载隔离标记。 |
| Installation / 安装 | Ship both Apple Silicon apps with Developer ID signatures and Apple notarization. Wait for the previous service to unload before starting its replacement. | 两个 Apple 芯片版应用均使用 Developer ID 签名并经过 Apple 公证。升级时等待旧服务完全卸载后再启动新服务。 |
| Windows client / Windows 客户端 | Document a likely cause of mstsc error `0xd06` when switching displays and how to restore dynamic sizing after closing mstsc in a window. [Upstream #360](https://github.com/clintcan/macrdp/pull/360) | 补充切换显示器时 mstsc 报错 `0xd06` 的可能原因，以及以窗口模式关闭后恢复动态分辨率的方法。 |

## v0.10.8-dev

- Allow displays to sleep while keeping the Mac awake. Follow virtual display ID changes, retry setup after sleep and make the display wake timeout configurable. Add optional RDP connection quality reporting.
- Recover interrupted captures or end a locked session cleanly when its source disappears. Update RSA and zlib, backport Picky fixes and use private clipboard staging directories. [Dependency details](vendor/AUTH-SECURITY.md)

- 主机保持唤醒，显示器按照系统设置休眠。跟随虚拟屏 ID 变化，休眠后重试显示配置，支持设置唤醒超时，并增加可选的 RDP 连接质量上报。
- 采集中断后尝试恢复，锁屏且采集源消失时结束会话并清理虚拟屏。更新 RSA 和 zlib，回移 Picky 修复，使用私有目录暂存剪贴板文件。[依赖说明](vendor/AUTH-SECURITY.md)

## v0.10.6-dev

- Support on-demand Windows file transfers through macOS File Provider and writable local copies. Limit background read times for Mac-to-Windows transfers and avoid pasting stale clipboard data.
- Add remote-only audio, create virtual displays after authentication and confirm disconnect locking before restoring physical displays in Detach mode. Integrate Windows 10 display fixes, optional NV12 capture and TCP H.264 pacing. [Review and tests](docs/release-review-2026-11-17.md)

- 通过 macOS 文件提供程序按需读取 Windows 文件，粘贴后可在本地编辑。为 Mac 向 Windows 传输文件的后台读取增加超时，修复粘贴旧剪贴板内容的问题。
- 新增仅在远程客户端播放音频的选项。虚拟屏在认证后创建，Detach 模式下断开时先确认锁屏再恢复实体屏。合入 Windows 10 显示修复、可选 NV12 采集和 TCP H.264 发送节奏控制。[审查与测试](docs/release-review-2026-11-17.md)

## v0.10.5-dev

- Prefer PNG, DIBV5 and DIB in that order for Windows screenshots. Download and validate image files before placing them on the Mac clipboard.
- Validate and atomically save configuration changes. Support fixed or client-controlled resolution and independent settings for Windows/Alt positions and Ctrl editing shortcuts. Publish verified packages from version tags.

- Windows 截图依次选用 PNG、DIBV5、DIB。图片文件下载并校验后才写入 Mac 剪贴板。
- 配置通过校验后原子保存。支持固定分辨率或跟随客户端调整，Windows 键与 Alt 键的位置映射和 Ctrl 编辑快捷键可单独设置。通过版本标签发布已校验的安装包。
