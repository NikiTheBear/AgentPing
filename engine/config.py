"""Cross-platform configuration store for AgentPing."""

from __future__ import annotations

import copy
import json
import os
import platform
import tempfile
import threading
import time
from pathlib import Path
from typing import Any, Dict

from . import DEFAULT_PORT

_LOCK = threading.Lock()


def get_data_dir() -> Path:
    override = os.environ.get("AGENTPING_DATA_DIR", "").strip()
    if override:
        return Path(override)
    sys_name = platform.system()
    if sys_name == "Darwin":
        return Path.home() / "Library" / "Application Support" / "AgentPing"
    if sys_name == "Windows":
        base = os.environ.get("LOCALAPPDATA") or os.environ.get("APPDATA") or str(Path.home())
        return Path(base) / "AgentPing"
    return Path.home() / ".config" / "agentping"


DATA_DIR = get_data_dir()
CONFIG_PATH = DATA_DIR / "config.json"
SOUNDS_DIR = DATA_DIR / "sounds"
HISTORY_PATH = DATA_DIR / "history.json"
STATE_PATH = DATA_DIR / "state.json"

APPS_META: Dict[str, Dict[str, Any]] = {
    "antigravity": {
        "name": "Antigravity",
        "color": "#4F7CAC",
        "macApp": "Antigravity",
        "mode": "自动数据库监听（零侵入）",
        "desc": "实时监听 conversation_summaries.db 的 RUNNING → IDLE 状态变化，忽略子代理与已取消会话",
    },
    "cherry_studio": {
        "name": "Cherry Studio",
        "color": "#C26B79",
        "macApp": "Cherry Studio",
        "mode": "自动数据库监听（零侵入）",
        "desc": "实时监听 cherrystudio.sqlite 的 notification_record（智能体任务完成 / 失败 / 助手回复）",
    },
    "codex": {
        "name": "Codex",
        "color": "#7C6FA8",
        "macApp": "Codex",
        "mode": "自动数据库监听（零侵入）",
        "desc": "实时监听 ~/.codex/thread_history_1.sqlite 的 thread_turns，不改动 config.toml（不影响 Computer Use）",
    },
    "claude_code": {
        "name": "Claude Code",
        "color": "#C47B52",
        "macApp": "",
        "mode": "JSONL 自动监听 + 可选一键 Hook",
        "desc": "监听 ~/.claude/projects/**/*.jsonl，或一键向 ~/.claude/settings.json 注入 Stop / Notification Hook",
    },
    "gemini": {
        "name": "Gemini",
        "color": "#5D87B8",
        "macApp": "Gemini",
        "mode": "Gemini CLI 监听 + 可选一键 Hook",
        "desc": "支持 Gemini CLI（AfterAgent / Notification Hook 与 ~/.gemini/tmp 会话）。注：Gemini 桌面版无本地消息数据库",
    },
    "workbuddy": {
        "name": "WorkBuddy",
        "color": "#4D968A",
        "macApp": "WorkBuddy",
        "mode": "目录自动监听 + 可选一键 Hook",
        "desc": "监听 ~/.workbuddy-ai / ~/.workbuddy 会话与日志，或一键向 settings.json 注入 Stop / Notification Hook",
    },
    "deepseek_harness": {
        "name": "DeepSeek Harness",
        "color": "#6B7BA6",
        "macApp": "DeepSeek Harness",
        "mode": "目录自动监听 + 本地 Webhook",
        "desc": "监听 $DSH_HOME/sessions（默认 ~/.dsh/sessions），也支持通过本地 HTTP /notify 即时推送",
    },
}

DEFAULT_CONFIG: Dict[str, Any] = {
    "version": 1,
    "port": DEFAULT_PORT,
    "mutedUntil": 0.0,  # 0 active, -1 indefinite, >0 unix timestamp
    "autoStart": True,
    "skipCanceled": True,
    "notifyOnError": True,
    "notifyOnRequest": True,
    "channels": {
        "hud": {
            "enabled": True,
            "position": "top-right",  # top-right | top-left | bottom-right | bottom-left
            "durationSeconds": 6.0,
            "opacity": 0.94,
        },
        "flash": {
            "enabled": True,
            "thicknessPx": 10,
            "durationMs": 900,
            "intensity": 0.85,
        },
        "sound": {
            "enabled": True,
            "volume": 0.72,
            "donePreset": "builtin:chime_done",
            "requestPreset": "builtin:chime_request",
            "errorPreset": "builtin:chime_error",
        },
        "tts": {
            "enabled": False,
        },
    },
    "apps": {
        k: {
            "enabled": True,
            "soundPreset": "",  # empty = use global donePreset
        }
        for k in APPS_META
    },
}

VALID_POSITIONS = {"top-right", "top-left", "bottom-right", "bottom-left"}


def ensure_data_dir() -> Path:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    return DATA_DIR


def _deep_merge(base: Dict[str, Any], override: Dict[str, Any]) -> Dict[str, Any]:
    out = copy.deepcopy(base)
    for k, v in override.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = _deep_merge(out[k], v)
        else:
            out[k] = copy.deepcopy(v)
    return out


def _clamp(val: Any, lo: float, hi: float, fallback: float, as_int: bool = False):
    try:
        n = float(val)
        if n != n:
            return int(fallback) if as_int else fallback
        n = max(lo, min(hi, n))
        return int(round(n)) if as_int else round(n, 3)
    except (TypeError, ValueError):
        return int(fallback) if as_int else fallback


def sanitize_config(raw: Dict[str, Any]) -> Dict[str, Any]:
    c = _deep_merge(DEFAULT_CONFIG, raw if isinstance(raw, dict) else {})
    c["port"] = _clamp(c.get("port"), 1024, 65535, DEFAULT_PORT, as_int=True)
    try:
        mu = float(c.get("mutedUntil", 0.0) or 0.0)
        c["mutedUntil"] = -1.0 if mu < 0 else (0.0 if mu == 0 else mu)
    except (TypeError, ValueError):
        c["mutedUntil"] = 0.0
    c["autoStart"] = bool(c.get("autoStart", True))
    c["skipCanceled"] = bool(c.get("skipCanceled", True))
    c["notifyOnError"] = bool(c.get("notifyOnError", True))
    c["notifyOnRequest"] = bool(c.get("notifyOnRequest", True))

    hud = c["channels"]["hud"]
    hud["enabled"] = bool(hud.get("enabled", True))
    if hud.get("position") not in VALID_POSITIONS:
        hud["position"] = "top-right"
    hud["durationSeconds"] = _clamp(hud.get("durationSeconds"), 2.0, 25.0, 6.0)
    hud["opacity"] = _clamp(hud.get("opacity"), 0.5, 1.0, 0.94)

    fl = c["channels"]["flash"]
    fl["enabled"] = bool(fl.get("enabled", True))
    fl["thicknessPx"] = _clamp(fl.get("thicknessPx"), 4, 28, 10, as_int=True)
    fl["durationMs"] = _clamp(fl.get("durationMs"), 350, 2500, 900, as_int=True)
    fl["intensity"] = _clamp(fl.get("intensity"), 0.25, 1.0, 0.85)

    sd = c["channels"]["sound"]
    sd["enabled"] = bool(sd.get("enabled", True))
    sd["volume"] = _clamp(sd.get("volume"), 0.0, 1.0, 0.72)
    sd["donePreset"] = str(sd.get("donePreset") or "builtin:chime_done")
    sd["requestPreset"] = str(sd.get("requestPreset") or "builtin:chime_request")
    sd["errorPreset"] = str(sd.get("errorPreset") or "builtin:chime_error")

    c["channels"]["tts"]["enabled"] = bool(c["channels"]["tts"].get("enabled", False))

    apps = c.setdefault("apps", {})
    for key in APPS_META:
        item = apps.get(key) if isinstance(apps.get(key), dict) else {}
        apps[key] = {
            "enabled": bool(item.get("enabled", True)),
            "soundPreset": str(item.get("soundPreset") or ""),
        }
    return c


def atomic_write_json(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
            f.flush()
            try:
                os.fsync(f.fileno())
            except OSError:
                pass
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def load_config() -> Dict[str, Any]:
    with _LOCK:
        if not CONFIG_PATH.exists():
            return copy.deepcopy(DEFAULT_CONFIG)
        try:
            return sanitize_config(json.loads(CONFIG_PATH.read_text(encoding="utf-8")))
        except Exception:
            return copy.deepcopy(DEFAULT_CONFIG)


def save_config(cfg: Dict[str, Any]) -> Dict[str, Any]:
    clean = sanitize_config(cfg)
    with _LOCK:
        ensure_data_dir()
        atomic_write_json(CONFIG_PATH, clean)
    return clean


def update_config(patch: Dict[str, Any]) -> Dict[str, Any]:
    cur = load_config()
    return save_config(_deep_merge(cur, patch if isinstance(patch, dict) else {}))


def is_muted(cfg: Dict[str, Any] | None = None, now: float | None = None) -> bool:
    if cfg is None:
        cfg = load_config()
    now_ts = time.time() if now is None else now
    mu = float(cfg.get("mutedUntil", 0.0) or 0.0)
    return mu < 0 or (mu > 0 and now_ts < mu)
