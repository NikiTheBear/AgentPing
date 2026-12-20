# AgentPing

[![CI](https://github.com/NikiTheBear/AgentPing/actions/workflows/ci.yml/badge.svg)](https://github.com/NikiTheBear/AgentPing/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/NikiTheBear/AgentPing)](https://github.com/NikiTheBear/AgentPing/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

专为**常年开启勿扰模式（DND / 专注模式）**设计的跨平台（**macOS & Windows**）独立后台托盘应用，**零侵入、开机自启动**，专注提醒 7 大 AI 工具的**任务完成**、**AI 请求 / 等待确认**与**失败中断**。

> **运行时零第三方 pip / npm 依赖**：macOS 为原生 Swift 6 AppKit 菜单栏应用，Windows 为内置 PowerShell WPF + 系统托盘伴生应用，共享同一套纯 Python 3.8+ 监听引擎。

## 核心亮点 (v2.0)

- **穿透系统勿扰三重提醒**（不走系统通知中心，均支持单独开关与调参）：
  - **自适应浅/深色置顶卡片**：Apple / Linear 极简低饱和设计，按文本动态计算高度、**鼠标悬停暂停倒计时**、点击卡片直达对应应用（CLI 工具支持跳回 iTerm / Terminal / Warp / Ghostty / VS Code / Windows Terminal）。
  - **渐变屏幕边缘柔光**：四边向内羽化晕影，鼠标完全穿透（完成单闪、等待确认琥珀双闪、失败玫红双闪）。
  - **直出柔和提示音**：内置 6 个跨平台合成音效，支持按工具定制音效与全局防连发冷却。
- **智能静默 & 防打扰**：
  - **前台应用自动静默**：盯着目标应用时自动静默或仅保留轻声提示。
  - **定时静音时段**：支持跨午夜（例如 `23:00–08:00`）。
  - **全局快捷键**：macOS 按 **`⌘⌥⇧M`** 一键切换静音（无需辅助功能权限）。
  - **菜单栏最近 5 条提醒**：点击任意记录直接跳回对应应用。
- **本地安全加固**：
  - `/api/*` 管理接口强制校验随机 `X-AgentPing-Token`、`Host`/`Origin` 回环限制与 `application/json`（防恶意网页 CSRF）；`/notify` 同样拒绝非本机 `Origin`。

## 支持的 7 个 AI 工具

| 工具 | 完成提醒 | AI 请求 / 等待确认提醒 | 是否修改原配置 |
| :--- | :--- | :--- | :--- |
| **Antigravity** | 只读监听 `conversation_summaries.db`（`RUNNING → IDLE`） | 监听活跃会话 `transcript.jsonl` 中的 `ask_question` 及等待状态 | 否 |
| **Cherry Studio** | 只读监听 `cherrystudio.sqlite` 的 `notification_record` | 识别权限 / 确认 / 审批 / 提问记录 | 否 |
| **Codex** | 只读监听 `~/.codex/thread_history_1.sqlite` 的 `thread_turns` | 监听 `thread_turns` 等待状态与 `thread_items` 审批 / 提问项 | 否（不碰 `config.toml`，不影响 Computer Use） |
| **Claude Code** | 监听 `~/.claude/projects/**/*.jsonl` + 可选 `Stop` Hook | 识别 `AskUserQuestion` + 可选 `Notification` Hook | 默认否（可选一键安装/卸载） |
| **Gemini** | Gemini CLI 会话监听 + 可选 `AfterAgent` Hook | 可选 `Notification` Hook（*注：原生 `Gemini.app` 无本地消息数据库*） | 默认否（可选一键安装/卸载） |
| **WorkBuddy** | 目录监听 `~/.workbuddy-ai` / `~/.workbuddy` / AppData + 可选 `Stop` Hook | JSONL 结构化请求事件 + 可选 `Notification` Hook | 默认否（可选一键安装/卸载） |
| **DeepSeek Harness (`dsh`)** | 目录监听 `$DSH_HOME/sessions` + 本地 Webhook | JSONL 结构化请求事件 + 本地 Webhook (`"status":"request"`) | 否 |

## 快速安装

### 方式一：直接下载发布包（推荐）

前往 [Releases](https://github.com/NikiTheBear/AgentPing/releases/latest) 下载：
- **macOS**：解压 `AgentPing-v2.0.0-macOS.zip`，将 `AgentPing.app` 拖到 `~/Applications/` 或 `/Applications/` 后打开（首次在菜单栏开启“开机自动启动”）。
- **Windows**：解压 `AgentPing-v2.0.0-Windows.zip`，双击 `windows\install.bat`（需要 Python 3.8+，自动跳过 Windows Store 占位程序，自动创建桌面托盘与开机自启）。

### 方式二：从源码构建

```bash
# macOS (需要 Xcode Command Line Tools)
git clone https://github.com/NikiTheBear/AgentPing.git
cd AgentPing
chmod +x macos/build_mac.sh && ./macos/build_mac.sh
launchctl load ~/Library/LaunchAgents/com.local.agentping.plist
```

## 本地 Webhook（支持 DeepSeek Harness / 任意脚本）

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

可选 `status`：`done` | `request` | `error` | `pending` | `test`。

## 测试与开发

```bash
python3 -m unittest discover -s tests -v
```

CI 通过 GitHub Actions 在 `ubuntu-latest` / `macos-latest` / `windows-latest` 自动执行单元测试、Swift 编译校验与 PowerShell 语法解析检查。

## English Summary

**AgentPing** is a zero-dependency, launch-at-login standalone tray app for **macOS & Windows** that delivers **Do-Not-Disturb-bypassing** alerts (adaptive light/dark floating card with hover-to-pause, gradient screen-edge glow, and direct audio chimes) for task completions, permission/input requests, and failures across **Antigravity, Cherry Studio, Codex, Claude Code, Gemini CLI, WorkBuddy, and DeepSeek Harness**.

## 许可证

[MIT](LICENSE)
