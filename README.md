# AgentPing

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-macOS%20%7C%20Windows-blue.svg)](#安装与开机自启动)

专为**常年开启勿扰模式（DND / 专注模式）**设计的跨平台（**macOS & Windows**）独立后台托盘应用，**零侵入、开机自启动**，专注提醒 7 大 AI 工具的：

- **任务完成**（应用主题色 · 单次边缘闪烁 · 完成提示音）
- **AI 请求 / 等待确认**（权限批准、工具授权、`ask_question` / `AskUserQuestion` 提问等：琥珀色 · 双次边缘闪烁 · 上扬提醒音）
- **任务失败 / 中断**（红色 · 双次边缘闪烁 · 低沉三拍音效）

> 运行时**零第三方 pip / npm 依赖**：macOS 为原生 Swift 6 AppKit 菜单栏应用（~40 MB RAM），Windows 为内置 PowerShell WPF + 系统托盘伴生应用，两者共享同一套纯 Python 3.8+ 监听引擎。

## 支持的 7 个 AI 工具

| 工具 | 完成提醒 | AI 请求 / 等待确认提醒 | 是否修改原配置 |
| :--- | :--- | :--- | :--- |
| **Antigravity** | 只读监听 `conversation_summaries.db`（`RUNNING → IDLE`） | 监听活跃会话 `transcript.jsonl` 中的 `ask_question` 及等待状态 | 否 |
| **Cherry Studio** | 只读监听 `cherrystudio.sqlite` 的 `notification_record` | 识别权限/确认/审批/提问通知记录 | 否 |
| **Codex** | 只读监听 `~/.codex/thread_history_1.sqlite` 的 `thread_turns` | 监听 `thread_turns` 等待状态与 `thread_items` 审批/提问项 | 否（不碰 `config.toml`，不影响 Computer Use） |
| **Claude Code** | 监听 `~/.claude/projects/**/*.jsonl` + 可选 `Stop` Hook | 识别 `AskUserQuestion` + 可选 `Notification` Hook（`permission_prompt` / `elicitation_dialog`） | 默认否（可选一键安装/卸载） |
| **Gemini** | Gemini CLI 会话监听 + 可选 `AfterAgent` Hook | 可选 `Notification` Hook（*注：原生 `Gemini.app` 桌面版无本地对话数据库*） | 默认否（可选一键安装/卸载） |
| **WorkBuddy** | 目录监听 `~/.workbuddy-ai` / `~/.workbuddy` / AppData + 可选 `Stop` Hook | JSONL 结构化请求事件 + 可选 `Notification` Hook | 默认否（可选一键安装/卸载） |
| **DeepSeek Harness (`dsh`)** | 目录监听 `$DSH_HOME/sessions` + 本地 Webhook | JSONL 结构化请求事件 + 本地 Webhook (`"status": "request"`) | 否 |

## 穿透系统勿扰模式（DND）

默认同时开启三条不经过系统通知中心的通道（均可在设置面板单独开关与调节）：

1. **置顶悬浮浮窗**：非激活面板，全屏应用与多桌面可见、不抢键盘焦点、多条错位堆叠；macOS 上**点击浮窗直接跳转到对应 AI 应用**，点 `×` 仅关闭。
2. **屏幕边缘闪烁**：全显示器透明鼠标穿透光框（完成单闪、请求琥珀双闪、失败红光双闪）。
3. **直接播放提示音**：macOS 使用 `AVAudioPlayer` 直出 CoreAudio，Windows 使用 `winsound` 直出音频，内置 **6 个**跨平台柔和合成音效，并支持按工具自定义音效。

## 安装与开机自启动

### macOS（13+）

需要 Xcode Command Line Tools（`swiftc`）：

```bash
git clone https://github.com/NikiTheBear/AgentPing.git
cd AgentPing
chmod +x macos/build_mac.sh && ./macos/build_mac.sh
launchctl load ~/Library/LaunchAgents/com.local.agentping.plist
```

- 安装位置：`~/Applications/AgentPing.app`（自包含，编译后可移动或删除源码目录）。
- 菜单栏右上角会出现铃铛图标：可打开设置面板、发送测试提醒、静音或切换**开机自动启动**。

### Windows（10 / 11）

1. 确保已安装 Python 3.8+（勾选 `Add Python to PATH`）。
2. 克隆或下载仓库后，双击运行 **`windows\install.bat`**。
   - 自动安装到 `%LOCALAPPDATA%\AgentPing`
   - 自动添加启动文件夹快捷方式（开机静默后台启动）
   - 右下角系统托盘出现 **AgentPing** 图标，双击打开设置面板（独立 Edge 应用窗口）

卸载：双击 `windows\uninstall.bat`。

> **提示**：Windows 脚本已在 macOS 下完成静态审查，暂未在 Windows 实机验证，欢迎在使用时反馈 Issue / PR。

## 本地 Webhook 接口

任何脚本、CLI 或 DeepSeek Harness Cordis 插件都可以 `POST` JSON 到 `http://127.0.0.1:47831/notify`：

```bash
# 任务完成
curl -X POST -H "Content-Type: application/json" \
  -d '{"source":"deepseek_harness","status":"done","title":"DSH 任务已完成","message":"请查看结果"}' \
  http://127.0.0.1:47831/notify

# AI 请求 / 等待确认
curl -X POST -H "Content-Type: application/json" \
  -d '{"source":"deepseek_harness","status":"request","title":"DSH 等待确认","message":"需要批准执行"}' \
  http://127.0.0.1:47831/notify
```

可选 `status` 值：`done` | `request` | `error` | `pending` | `test`。

## 许可证

[MIT](LICENSE)
