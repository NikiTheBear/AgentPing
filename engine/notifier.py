"""Alert dispatcher: forwards to native macOS/Windows UI callback or plays directly."""

from __future__ import annotations

import json
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

from . import config, focus, sounds, state

# Optional callback registered by the native desktop wrapper (macOS Swift bridge or Windows tray).
# On macOS, Swift prints JSON events from stdout of this engine process directly!
_EVENT_LISTENER: Optional[Callable[[Dict[str, Any]], None]] = None
_EMIT_STDOUT_EVENTS = False
_COOLDOWN_LOCK = threading.Lock()
_LAST_SOUND_AT = 0.0
_LAST_BURST_AT: Dict[str, float] = {}


def reset_cooldowns() -> None:
    """Clear in-memory cooldowns (used by tests)."""
    global _LAST_SOUND_AT
    with _COOLDOWN_LOCK:
        _LAST_SOUND_AT = 0.0
        _LAST_BURST_AT.clear()


def enable_stdout_bridge(enabled: bool = True) -> None:
    global _EMIT_STDOUT_EVENTS
    _EMIT_STDOUT_EVENTS = enabled


def set_event_listener(fn: Optional[Callable[[Dict[str, Any]], None]]) -> None:
    global _EVENT_LISTENER
    _EVENT_LISTENER = fn


def format_duration(seconds: Optional[float]) -> str:
    if seconds is None or seconds < 0:
        return ""
    sec = int(round(seconds))
    if sec < 60:
        return f"{sec} 秒"
    mins, rem = divmod(sec, 60)
    if mins < 60:
        return f"{mins} 分 {rem} 秒" if rem else f"{mins} 分钟"
    hrs, mins = divmod(mins, 60)
    return f"{hrs} 小时 {mins} 分"


def _emit_stdout_event(payload: Dict[str, Any]) -> None:
    line = json.dumps({"type": "alert", "payload": payload}, ensure_ascii=False) + "\n"
    try:
        sys.stdout.buffer.write(line.encode("utf-8"))
        sys.stdout.buffer.flush()
    except Exception:
        pass


def _play_sound_fallback(preset_id: str, volume: float) -> None:
    if volume <= 0.01:
        return
    kind, target = sounds.resolve_sound(preset_id)
    if target is None:
        return
    sys_name = platform.system()
    try:
        if sys_name == "Darwin":
            if kind == "file" and target.exists():
                subprocess.run(
                    ["/usr/bin/afplay", "-v", f"{max(0.05, min(2.0, volume)):.2f}", str(target)],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=10,
                )
        elif sys_name == "Windows":
            import winsound  # type: ignore

            if kind == "win_alias":
                alias = str(target)
                if alias == "Beep":
                    winsound.Beep(880, 220)
                else:
                    amap = {
                        "Asterisk": winsound.MB_ICONASTERISK,
                        "Exclamation": winsound.MB_ICONEXCLAMATION,
                        "Hand": winsound.MB_ICONHAND,
                    }
                    winsound.MessageBeep(amap.get(alias, winsound.MB_ICONASTERISK))
            elif kind == "file" and target.exists():
                winsound.PlaySound(str(target), winsound.SND_FILENAME)
        else:
            for player in ("paplay", "aplay"):
                exe = shutil.which(player)
                if exe and target.exists():
                    subprocess.run([exe, str(target)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10)
                    break
    except Exception:
        pass


def _run_windows_ps(script_name: str, payload: Dict[str, Any]) -> None:
    win_dir = Path(__file__).resolve().parent.parent / "windows"
    script = win_dir / script_name
    if not script.exists():
        return
    fd, tmp_name = tempfile.mkstemp(prefix="agentping-", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f, ensure_ascii=False)
        subprocess.run(
            [
                "powershell",
                "-NoProfile",
                "-ExecutionPolicy",
                "Bypass",
                "-WindowStyle",
                "Hidden",
                "-File",
                str(script),
                "-PayloadPath",
                tmp_name,
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=0x08000000,
            timeout=max(12.0, float(payload.get("durationSeconds", 6.0)) + 10.0),
        )
    except Exception:
        pass
    finally:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass


def _speak_tts(text: str) -> None:
    clean = (text or "").strip()[:120]
    if not clean:
        return
    sys_name = platform.system()
    try:
        if sys_name == "Darwin":
            subprocess.run(["/usr/bin/say", clean], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
        elif sys_name == "Windows":
            fd, tmp_name = tempfile.mkstemp(prefix="agentping-tts-", suffix=".json")
            try:
                with os.fdopen(fd, "w", encoding="utf-8") as f:
                    json.dump({"text": clean}, f, ensure_ascii=False)
                ps = (
                    f"$t = (Get-Content -LiteralPath '{tmp_name}' -Raw -Encoding UTF8 | ConvertFrom-Json).text; "
                    "Add-Type -AssemblyName System.Speech; "
                    "(New-Object System.Speech.Synthesis.SpeechSynthesizer).Speak($t)"
                )
                subprocess.run(
                    ["powershell", "-NoProfile", "-Command", ps],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    creationflags=0x08000000,
                    timeout=15,
                )
            finally:
                try:
                    os.unlink(tmp_name)
                except OSError:
                    pass
    except Exception:
        pass


def notify_event(
    source: str,
    title: str,
    message: str = "",
    meta: str = "",
    status: str = "done",  # done | request | error | pending | test
    duration_seconds: Optional[float] = None,
    force: bool = False,
    channels_override: Optional[List[str]] = None,
    sound_override: Optional[str] = None,
    record_history: bool = True,
    target_app_override: str = "",
    frontmost_override: Optional[str] = None,
) -> Dict[str, Any]:
    global _LAST_SOUND_AT
    cfg = config.load_config()
    src_key = source if source in config.APPS_META else "custom"
    app_meta = config.APPS_META.get(src_key, {"name": source or "Agent", "color": "#2EA07B", "macApp": ""})
    app_cfg = cfg["apps"].get(src_key, {"enabled": True, "soundPreset": ""})
    target_app = (target_app_override or app_meta.get("macApp") or "").strip()

    now_ts = time.time()
    soft_sound_only = False

    if not force:
        if config.is_muted(cfg, now=now_ts):
            return {"sent": False, "reason": "muted"}
        if src_key in cfg["apps"] and not app_cfg.get("enabled", True):
            return {"sent": False, "reason": "app_disabled"}
        if status == "error" and not cfg.get("notifyOnError", True):
            return {"sent": False, "reason": "errors_disabled"}
        if status == "request" and not cfg.get("notifyOnRequest", True):
            return {"sent": False, "reason": "requests_disabled"}

        # Frontmost app smart suppression (don't flash in your face when you're already looking at it)
        fb = str(cfg.get("focusBehavior") or "mute")
        if fb != "off" and target_app and focus.is_app_focused(target_app, frontmost=frontmost_override):
            if fb == "mute":
                return {"sent": False, "reason": "app_focused"}
            if fb == "soft_sound":
                soft_sound_only = True

        # Burst coalescing window for rapid repeated events from the same source + status
        burst_win = float(cfg.get("burstWindowSeconds", 1.2) or 0.0)
        if burst_win > 0:
            bkey = f"{src_key}:{status}"
            with _COOLDOWN_LOCK:
                last_b = _LAST_BURST_AT.get(bkey, 0.0)
                if (now_ts - last_b) < burst_win:
                    return {"sent": False, "reason": "burst_coalesced"}
                _LAST_BURST_AT[bkey] = now_ts

    ch_cfg = cfg["channels"]
    if channels_override is not None:
        channels = [c for c in channels_override if c in ("hud", "flash", "sound", "tts")]
    elif soft_sound_only:
        channels = ["sound"] if ch_cfg["sound"]["enabled"] else []
    else:
        channels = []
        if ch_cfg["hud"]["enabled"]:
            channels.append("hud")
        if ch_cfg["flash"]["enabled"]:
            channels.append("flash")
        if ch_cfg["sound"]["enabled"]:
            channels.append("sound")
        if ch_cfg["tts"]["enabled"]:
            channels.append("tts")

    # Global audio cooldown prevents stacked machine-gun chimes across concurrent tools
    if not force and "sound" in channels:
        s_cd = float(cfg.get("soundCooldownSeconds", 2.0) or 0.0)
        if s_cd > 0:
            with _COOLDOWN_LOCK:
                if (now_ts - _LAST_SOUND_AT) < s_cd:
                    channels = [c for c in channels if c != "sound"]
                else:
                    _LAST_SOUND_AT = now_ts

    if status == "error":
        accent = "#C2515A"
        badge = "失败/中断"
        pulses = 2
        preset = sound_override or ch_cfg["sound"]["errorPreset"]
    elif status == "request":
        accent = "#C98A2E"
        badge = "等待确认"
        pulses = 2
        preset = sound_override or ch_cfg["sound"]["requestPreset"]
    elif status == "pending":
        accent = "#4F7CAC"
        badge = "阶段回复"
        pulses = 1
        preset = sound_override or app_cfg.get("soundPreset") or ch_cfg["sound"]["donePreset"]
    else:
        accent = str(app_meta.get("color") or "#2EA07B")
        badge = "测试" if status == "test" else "已完成"
        pulses = 1
        preset = sound_override or app_cfg.get("soundPreset") or ch_cfg["sound"]["donePreset"]

    meta_parts = []
    if meta:
        meta_parts.append(meta)
    dur_str = format_duration(duration_seconds)
    if dur_str and dur_str not in meta:
        meta_parts.append(f"耗时 {dur_str}")
    full_meta = " · ".join(meta_parts)

    _, sound_path = sounds.resolve_sound(preset)

    sound_vol = float(ch_cfg["sound"]["volume"]) * (0.45 if soft_sound_only else 1.0)
    payload: Dict[str, Any] = {
        "source": src_key,
        "sourceName": app_meta.get("name", source),
        "macApp": target_app,
        "status": status,
        "title": title,
        "message": (message or "")[:240],
        "meta": full_meta,
        "badge": badge,
        "accent": accent,
        "pulses": pulses,
        "channels": channels,
        "durationSeconds": float(ch_cfg["hud"]["durationSeconds"]),
        "position": ch_cfg["hud"]["position"],
        "opacity": float(ch_cfg["hud"]["opacity"]),
        "flash": {
            "thicknessPx": int(ch_cfg["flash"]["thicknessPx"]),
            "durationMs": int(ch_cfg["flash"]["durationMs"]),
            "intensity": float(ch_cfg["flash"]["intensity"]),
            "pulses": pulses,
            "accent": accent,
        },
        "sound": {
            "preset": preset,
            "path": str(sound_path) if sound_path else "",
            "volume": round(sound_vol, 3),
        },
        "timestamp": now_ts,
    }

    if record_history:
        state.append_history(
            {
                "source": src_key,
                "sourceName": payload["sourceName"],
                "macApp": target_app,
                "status": status,
                "title": title,
                "message": payload["message"],
                "meta": full_meta,
                "badge": badge,
                "accent": accent,
                "channels": channels,
                "timestamp": payload["timestamp"],
            }
        )

    if not channels:
        return {"sent": False, "reason": "no_channels"}

    if _EMIT_STDOUT_EVENTS:
        _emit_stdout_event(payload)
        if "tts" in channels:
            threading.Thread(target=_speak_tts, args=(f"{payload['sourceName']} {title}",), daemon=True).start()
    elif _EVENT_LISTENER is not None:
        _EVENT_LISTENER(payload)
    else:
        # Standalone Python mode (Windows or headless CLI)
        if "flash" in channels and platform.system() == "Windows":
            threading.Thread(target=_run_windows_ps, args=("flash.ps1", payload["flash"]), daemon=True).start()
        if "hud" in channels and platform.system() == "Windows":
            hud_p = dict(payload)
            threading.Thread(target=_run_windows_ps, args=("hud.ps1", hud_p), daemon=True).start()
        if "sound" in channels:
            threading.Thread(
                target=_play_sound_fallback,
                args=(preset, sound_vol),
                daemon=True,
            ).start()
        if "tts" in channels:
            threading.Thread(target=_speak_tts, args=(f"{payload['sourceName']} {title}",), daemon=True).start()

    return {"sent": True, "channels": channels, "payload": payload}
