"""Safe 1-click hook installer/uninstaller for Claude Code, Gemini CLI, and WorkBuddy.

Installs BOTH completion hooks (Stop / AfterAgent) AND request/permission notification hooks
(Notification). Never overwrites existing hooks or settings; backs up the original file once.
Never touches ~/.codex/config.toml (Codex is watched read-only via SQLite so Computer Use stays safe).
"""

from __future__ import annotations

import json
import platform
import shutil
from pathlib import Path
from typing import Any, Dict, List, Optional

from . import config

MARKER = "AGENTPING_HOOK"


def _make_webhook_command(source: str, port: int, event_kind: str) -> str:
    url = f"http://127.0.0.1:{port}/notify?source={source}&event={event_kind}&{MARKER}=1"
    if platform.system() == "Windows":
        # Safe single-line PowerShell HTTP POST forwarding stdin JSON; always exits 0 quickly
        return (
            f'powershell -NoProfile -WindowStyle Hidden -Command "'
            f"$ErrorActionPreference='SilentlyContinue'; "
            f"$b=[Console]::In.ReadToEnd(); if(-not $b){{$b='{{}}'}}; "
            f"$t=if($env:WT_SESSION){{'WindowsTerminal'}}else{{''}}; "
            f"try {{ Invoke-RestMethod -Method Post -Uri '{url}&terminal='+$t "
            f"-ContentType 'application/json; charset=utf-8' -Body $b -TimeoutSec 2 | Out-Null }} catch {{}}; "
            f"Write-Output '{{}}'\""
        )
    return (
        f"TERM_APP=\"\"; case \"${{TERM_PROGRAM:-}}\" in "
        f"iTerm*) TERM_APP=iTerm;; Apple_Terminal) TERM_APP=Terminal;; Warp*) TERM_APP=Warp;; "
        f"ghostty*) TERM_APP=Ghostty;; WezTerm*) TERM_APP=WezTerm;; vscode*) TERM_APP='Visual%20Studio%20Code';; esac; "
        f"curl -sf -m 2 -X POST -H 'Content-Type: application/json' --data-binary @- "
        f"'{url}&terminal='\"$TERM_APP\" >/dev/null 2>&1 || true; echo '{{}}'"
    )


def _target_info(app_id: str) -> Optional[Dict[str, Any]]:
    home = Path.home()
    if app_id == "claude_code":
        return {
            "path": home / ".claude" / "settings.json",
            "events": [
                {"name": "Stop", "kind": "stop", "matcher": None, "timeout": 5},
                {"name": "Notification", "kind": "notification", "matcher": None, "timeout": 5},
            ],
        }
    if app_id == "gemini":
        return {
            "path": home / ".gemini" / "settings.json",
            "events": [
                {"name": "AfterAgent", "kind": "after_agent", "matcher": "*", "timeout": 5000},
                {"name": "Notification", "kind": "notification", "matcher": "*", "timeout": 5000},
            ],
        }
    if app_id == "workbuddy":
        p1 = home / ".workbuddy-ai" / "settings.json"
        p2 = home / ".workbuddy" / "settings.json"
        target = p2 if (p2.parent.exists() and not p1.parent.exists()) else p1
        return {
            "path": target,
            "events": [
                {"name": "Stop", "kind": "stop", "matcher": None, "timeout": 5},
                {"name": "Notification", "kind": "notification", "matcher": None, "timeout": 5},
            ],
        }
    return None


def _is_our_entry(entry: Any) -> bool:
    if not isinstance(entry, dict):
        return False
    cmd = str(entry.get("command") or "")
    if MARKER in cmd:
        return True
    hooks = entry.get("hooks")
    if isinstance(hooks, list):
        return any(isinstance(h, dict) and MARKER in str(h.get("command") or "") for h in hooks)
    return False


def get_hook_status(app_id: str) -> Dict[str, Any]:
    info = _target_info(app_id)
    if info is None:
        return {"supported": False, "installed": False, "path": "", "events": []}
    path: Path = info["path"]
    event_names: List[str] = [e["name"] for e in info["events"]]
    if not path.exists():
        return {"supported": True, "installed": False, "path": str(path), "fileExists": False, "events": event_names}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        hooks = data.get("hooks") if isinstance(data, dict) else {}
        if not isinstance(hooks, dict):
            hooks = {}
        installed_events = [
            ev for ev in event_names if isinstance(hooks.get(ev), list) and any(_is_our_entry(e) for e in hooks[ev])
        ]
        return {
            "supported": True,
            "installed": len(installed_events) > 0,
            "installedEvents": installed_events,
            "events": event_names,
            "path": str(path),
            "fileExists": True,
        }
    except Exception as exc:
        return {"supported": True, "installed": False, "path": str(path), "events": event_names, "error": str(exc)}


def install_hook(app_id: str, port: Optional[int] = None) -> Dict[str, Any]:
    info = _target_info(app_id)
    if info is None:
        return {"ok": False, "error": "该工具无需安装 Hook（已支持零侵入自动监听）"}
    path: Path = info["path"]
    use_port = int(port or config.load_config().get("port", config.DEFAULT_PORT))

    data: Dict[str, Any] = {}
    if path.exists():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            if not isinstance(data, dict):
                return {"ok": False, "error": f"{path} 格式不是 JSON 对象"}
        except Exception as exc:
            return {"ok": False, "error": f"无法解析现有配置：{exc}"}
        bak = path.with_suffix(path.suffix + ".agentping.bak")
        if not bak.exists():
            shutil.copy2(path, bak)
    else:
        path.parent.mkdir(parents=True, exist_ok=True)

    hooks = data.setdefault("hooks", {})
    if not isinstance(hooks, dict):
        hooks = {}
        data["hooks"] = hooks

    installed_names = []
    for ev in info["events"]:
        ev_name = ev["name"]
        ev_list = hooks.setdefault(ev_name, [])
        if not isinstance(ev_list, list):
            ev_list = []
            hooks[ev_name] = ev_list
        ev_list[:] = [e for e in ev_list if not _is_our_entry(e)]
        handler: Dict[str, Any] = {
            "type": "command",
            "command": _make_webhook_command(app_id, use_port, ev["kind"]),
            "timeout": ev["timeout"],
        }
        group: Dict[str, Any] = {"hooks": [handler]}
        if ev.get("matcher"):
            group["matcher"] = ev["matcher"]
        ev_list.append(group)
        installed_names.append(ev_name)

    config.atomic_write_json(path, data)
    return {"ok": True, "installed": True, "path": str(path), "events": installed_names}


def uninstall_hook(app_id: str) -> Dict[str, Any]:
    info = _target_info(app_id)
    if info is None:
        return {"ok": False, "error": "不支持的操作"}
    path: Path = info["path"]
    if not path.exists():
        return {"ok": True, "installed": False, "path": str(path)}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:
        return {"ok": False, "error": str(exc)}
    hooks = data.get("hooks") if isinstance(data, dict) else None
    if isinstance(hooks, dict):
        for ev in info["events"]:
            ev_name = ev["name"]
            if isinstance(hooks.get(ev_name), list):
                hooks[ev_name] = [e for e in hooks[ev_name] if not _is_our_entry(e)]
                if not hooks[ev_name]:
                    del hooks[ev_name]
        if not hooks:
            del data["hooks"]
        config.atomic_write_json(path, data)
    return {"ok": True, "installed": False, "path": str(path)}
