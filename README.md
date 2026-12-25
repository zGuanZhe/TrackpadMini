# TrackpadMini

极简、无界面的 macOS 原生触控板手势常驻工具（纯 Swift，无第三方依赖）。

只保留 7 条高频手势，不占 Dock 与菜单栏，进程内直接完成识别与动作执行，并在三指滑动时精确屏蔽连续滚轮事件，同时在检测到第 4 根手指靠近时立即解除拦截，避免干扰 macOS 原生四指切换桌面与调度中心。

## 手势一览

| 手势 | 生效范围 | 动作 |
|---|---|---|
| **三指下滑** (`swipe.3.down`) | 全局 | 发送 `Cmd + W`（关闭当前标签页或窗口） |
| **三指上滑** (`swipe.3.up`) | 全局 | 浏览器 / 编辑器发送 `Cmd + Shift + T` 恢复标签页（30 秒内切走也会拉回补发）；刚被关闭最后一个窗口的普通应用在 30 秒内重新唤出主窗口 |
| **三指左 / 右滑** (`swipe.3.left` / `swipe.3.right`) | 普通桌面 | 切换当前桌面里的非全屏可见窗口（跳过全屏应用、其他桌面、隐藏与最小化窗口） |
| **三指左 / 右滑** (`swipe.3.left` / `swipe.3.right`) | 全屏浏览器 | 切换下 / 上一个标签页（`Ctrl + Tab` / `Ctrl + Shift + Tab`） |
| **四指点击** (`tap.4`) | 浏览器 | 发送 `Cmd + R`（刷新当前标签页，轻点与点按均可触发） |
| **五指张开 / 并拢** (`pinch.5.out` / `pinch.5.in`) | 全局 | 进入 / 退出当前窗口全屏（优先走 `AXFullScreen`，不支持的应用回退 `Ctrl + Cmd + F`） |

## 设计特点

- **极简轻量**：单文件原生 Swift，零第三方依赖，编译产物约 250 KB，常驻内存约 30 MB，无 Dock 图标、无菜单栏图标。
- **精确三指防滚屏**：`CGEventTap` 仅在三指落指时拦截 `scrollWheel`（连续滚动与惯性滚动），不触碰系统手势事件；一旦检测到第 4 根手指靠近即刻撤回拦截，四指原生手势零卡顿。
- **内置状态与多设备恢复**：窗口轮换顺序与关闭历史全部在进程内维护，无外部脚本子进程开销；休眠唤醒后自动重连内置及外接触控板。
- **权限热检测**：首次启动未获辅助功能权限时自动弹出系统提示，并定时轮询权限状态，授权后无需重启即可生效。

## 环境要求

- macOS 14 或更高版本（已在 macOS 27.3 Apple Silicon 上验证）
- Xcode Command Line Tools (`xcode-select --install`)
- 内置触控板或外接 Magic Trackpad

## 安装与运行

```bash
git clone https://github.com/zGuanZhe/TrackpadMini.git
cd TrackpadMini

# 1. 编译并安装到 ~/Applications/TrackpadMini.app
./scripts/build.sh

# 2. 注册并启动 LaunchAgent（开机自启）
./scripts/install-agent.sh
```

首次运行后，前往 **系统设置 → 隐私与安全性 → 辅助功能** 勾选 **TrackpadMini** 即可生效。

### 固定签名（避免重编后掉权限）

默认构建使用 ad-hoc 签名（`-`），每次重编后 macOS 可能需要重新勾选辅助功能权限。如已在登录钥匙串中创建本地自签名代码签名证书，可通过环境变量或本地 `.sign-identity` 文件（已加入 `.gitignore`）指定：

```bash
SIGN_ID="Your Local Dev Cert" ./scripts/build.sh
# 或写入本地配置（不会被提交）：
echo "Your Local Dev Cert" > .sign-identity
./scripts/build.sh
```

### 建议配合的系统触控板设置

- 关闭系统自带的「三指拖移」与「三指轻点查询词典」，避免与三指滑动冲突。
- 如使用五指张合控制全屏，建议关闭 **系统设置 → 触控板 → 更多手势** 中的「启动台」和「显示桌面」。

## 日志与卸载

运行日志位于 `~/Library/Logs/TrackpadMini.log`（启动时若超过 512 KB 自动截断）：

```bash
tail -f ~/Library/Logs/TrackpadMini.log
```

完全卸载（停止并移除 LaunchAgent、重置辅助功能授权、删除应用与日志）：

```bash
./scripts/uninstall.sh
```

## 目录结构

```text
TrackpadMini/
├── Resources/
│   └── Info.plist          # App Bundle 配置（LSUIElement=true）
├── Sources/
│   ├── CMultitouch.h       # MultitouchSupport.framework 私有 C 接口声明
│   └── main.swift          # 手势识别、三指防滚屏、窗口/标签动作与生命周期
└── scripts/
    ├── build.sh            # 编译、签名并安装到 ~/Applications
    ├── install-agent.sh    # 生成并加载用户级 LaunchAgent
    └── uninstall.sh        # 一键停止并彻底卸载
```

## 说明

本工具通过 Apple 私有框架 `/System/Library/PrivateFrameworks/MultitouchSupport.framework` 读取原始多点触控数据（无需关闭 SIP，需禁用 App Sandbox）。因依赖私有接口，未来 macOS 大版本更新可能带来接口变动。

## License

[MIT](LICENSE)
