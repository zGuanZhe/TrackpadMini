# TrackpadMini

[![CI](https://github.com/zGuanZhe/TrackpadMini/actions/workflows/ci.yml/badge.svg)](https://github.com/zGuanZhe/TrackpadMini/actions/workflows/ci.yml)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B%20(Liquid%20Glass%2026%2B)-000000?logo=apple)](https://github.com/zGuanZhe/TrackpadMini/releases)
[![Swift](https://img.shields.io/badge/Swift-Pure%20Native-F05138?logo=swift&logoColor=white)](Sources/)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[English](README.md) | 简体中文

**TrackpadMini** 是一个极简、无界面、零第三方依赖的 macOS 原生触控板手势常驻工具（纯 Swift 编写）。

不占 Dock 图标与菜单栏，进程内直接完成识别与动作执行；精选 **8 条高频手势**，内置与底部 Dock 同款材质的 macOS 26+ **Liquid Glass 迷你方向图标条**（支持在当前桌面唤回已被 `Cmd + W` 关窗的应用，同时严格隔离全屏与其他空间），并在三指滑动时精确屏蔽滚轮事件，不影响原生双指滚动与四指切换桌面/调度中心。

## 手势一览

| 手势 | 生效范围 | 动作 |
|---|---|---|
| **三指下滑** (`swipe.3.down`) | 全局 | 发送 `Cmd + W`（关闭当前标签页或窗口） |
| **三指上滑** (`swipe.3.up`) | 全局 | 浏览器 / 编辑器发送 `Cmd + Shift + T` 恢复标签页（30 秒内切走也会拉回补发）；刚被关闭最后一个窗口的普通应用在 30 秒内重新唤出主窗口 |
| **三指左 / 右滑** (`swipe.3.left` / `swipe.3.right`) | 普通桌面 | 按固定左右顺序切换当前桌面的非全屏窗口及已 `Cmd + W` 关窗的运行中应用，并在 Dock 上方弹出 `0.5s` 原生 Liquid Glass 纯图标方向条（绝不误跳全屏或其他桌面） |
| **三指左 / 右滑** (`swipe.3.left` / `swipe.3.right`) | 全屏浏览器 | 切换下 / 上一个标签页（`Ctrl + Tab` / `Ctrl + Shift + Tab`） |
| **拇指向上 + 食指向下垂直捏合** (`pinch.2.vertical.quit`) | 全局 | 发送 `Cmd + Q` 退出前台常规应用（1 秒防连退冷却，保护访达/Dock/系统界面，完全免疫双指滚动与斜向缩放） |
| **四指轻点 / 点击** (`tap.4`) | 浏览器 | 发送 `Cmd + R` 刷新当前标签页 |
| **五指张开 / 并拢** (`pinch.5.out` / `pinch.5.in`) | 全局 | 进入 / 退出当前窗口全屏（优先 `AXFullScreen`，不支持时回退 `Ctrl + Cmd + F`） |

## 设计特点

- **极简纯净、100% 离线**：纯 Swift 与系统框架，零第三方依赖、零联网、零遥测，编译产物约 300 KB，无常驻窗口与菜单栏图标。
- **底部 Dock 同款 Liquid Glass 方向条**：在 macOS 26+ 上使用单层 `NSGlassEffectView (.clear)`，贴近 Dock 上缘悬浮 `0.5s` 自动淡出；不抢焦点、穿透鼠标，左右顺序固定，已 `Cmd + W` 关窗的应用以半透明图标清晰区分（macOS 14–15 自动回退 `NSVisualEffectView`）。
- **严格空间与全屏隔离**：通过 CoreGraphics 空间接口（`CGSCopySpacesForWindows` / `CGSSpaceGetType`）精准区分全屏空间（`type == 4`）、其他桌面窗口与真正被 `Cmd + W` 关闭的应用。
- **外科手术级三指防滚屏**：独立高优先级 `CGEventTap` 仅拦截 `.scrollWheel`，三指落指才启用、一旦检测到第 4 根手指靠近立即撤回，四指系统手势零卡顿。
- **开机与休眠自愈**：支持内置触控板与外接 Magic Trackpad，冷启动 HID 未就绪自动重试、休眠唤醒自动重连、单实例防重入、辅助功能权限热检测。

## 环境要求

- **macOS 14.0+**（Apple Silicon & Intel 通用二进制；Liquid Glass 方向条需 **macOS 26.0+**，已在 macOS 27.3 实测验证）
- 从源码编译需要 Xcode Command Line Tools (`xcode-select --install`)
- 内置触控板或外接 Magic Trackpad

## 安装与运行

```bash
git clone https://github.com/zGuanZhe/TrackpadMini.git
cd TrackpadMini

# 1. 运行手势识别单元测试
./scripts/test.sh

# 2. 编译、签名并安装到 ~/Applications/TrackpadMini.app
./scripts/build.sh

# 3. 注册并启动用户级 LaunchAgent（开机自启）
./scripts/install-agent.sh
```

首次运行后，前往 **系统设置 → 隐私与安全性 → 辅助功能** 勾选 **TrackpadMini** 即可生效（无需重启）。

### 固定本地签名（避免重编后掉权限）

默认使用 ad-hoc 签名（`-`），每次重编可能需要重新勾选辅助功能。如已在登录钥匙串创建并始终信任本地代码签名证书，可通过环境变量或未纳入 Git 的 `.sign-identity` 文件指定：

```bash
echo "Your Local Dev Cert" > .sign-identity
./scripts/build.sh
```

### 建议配合的系统触控板设置

- 关闭系统自带的「三指拖移」与「三指轻点查询词典」，避免与三指滑动冲突。
- 如使用五指张合控制全屏，建议关闭 **系统设置 → 触控板 → 更多手势** 中的「启动台」和「显示桌面」。

## 日志与卸载

```bash
# 查看实时手势日志（启动时超过 512 KB 自动截断）
tail -f ~/Library/Logs/TrackpadMini.log

# 彻底卸载（停用并移除 LaunchAgent、重置辅助功能授权、删除应用与日志）
./scripts/uninstall.sh
```

## 说明

本工具通过 Apple 私有框架 `/System/Library/PrivateFrameworks/MultitouchSupport.framework` 读取多点触控帧，并使用 CoreGraphics 空间私有符号（`CGSCopySpacesForWindows` / `CGSSpaceGetType`）实现空间隔离。无需关闭 SIP，需关闭 App Sandbox；未来 macOS 大版本更新可能带来私有接口变动。

## License

[MIT](LICENSE)
