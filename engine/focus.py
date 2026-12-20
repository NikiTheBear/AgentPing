"""Frontmost app detection & safe window activation helpers (macOS / Windows)."""

from __future__ import annotations

import ctypes
import os
import platform
import subprocess
from typing import Dict, Optional

# Cached frontmost app supplied by native macOS Swift wrapper (zero subprocess overhead)
_NATIVE_FRONTMOST: Dict[str, str] = {"name": "", "bundleId": ""}

CLI_TERMINAL_APPS_MAC = (
    "iTerm2",
    "Terminal",
    "Warp",
    "Ghostty",
    "WezTerm",
    "kitty",
    "Alacritty",
    "Visual Studio Code",
    "Cursor",
)


def set_native_frontmost(name: str, bundle_id: str = "") -> None:
    _NATIVE_FRONTMOST["name"] = (name or "").strip()
    _NATIVE_FRONTMOST["bundleId"] = (bundle_id or "").strip()


def get_frontmost_app() -> str:
    if _NATIVE_FRONTMOST.get("name"):
        return _NATIVE_FRONTMOST["name"]
    sys_name = platform.system()
    if sys_name == "Darwin":
        try:
            proc = subprocess.run(
                [
                    "/usr/bin/osascript",
                    "-e",
                    'tell application "System Events" to get name of first application process whose frontmost is true',
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                timeout=1.5,
            )
            return proc.stdout.decode("utf-8", errors="replace").strip()
        except Exception:
            return ""
    if sys_name == "Windows":
        try:
            user32 = ctypes.windll.user32  # type: ignore[attr-defined]
            hwnd = user32.GetForegroundWindow()
            if not hwnd:
                return ""
            length = user32.GetWindowTextLengthW(hwnd)
            if length > 0:
                buf = ctypes.create_unicode_buffer(length + 1)
                user32.GetWindowTextW(hwnd, buf, length + 1)
                return buf.value.strip()
        except Exception:
            return ""
    return ""


def is_app_focused(target_name: str, frontmost: Optional[str] = None) -> bool:
    """Return True if the alert's target application currently owns foreground focus."""
    target = (target_name or "").strip().lower()
    if not target:
        return False
    front = (frontmost if frontmost is not None else get_frontmost_app()).strip().lower()
    if not front:
        return False
    # Exact match or clean containment (e.g. "Google Chrome" / "Visual Studio Code" / "Cherry Studio")
    if front == target or target in front or front in target:
        return True
    # Handle macOS Antigravity Electron title variations
    if target == "antigravity" and "antigravity" in front:
        return True
    if target == "cherry studio" and "cherry" in front:
        return True
    if target == "codex" and "codex" in front:
        return True
    if target == "deepseek harness" and ("deepseek" in front or "dsh" in front):
        return True
    return False


def open_app(app_name: str) -> bool:
    name = (app_name or "").strip()
    if not name or "/" in name or "\\" in name or ".." in name:
        return False
    sys_name = platform.system()
    if sys_name == "Darwin":
        candidates = [
            f"/Applications/{name}.app",
            os.path.expanduser(f"~/Applications/{name}.app"),
        ]
        for c in candidates:
            if os.path.isdir(c):
                subprocess.Popen(
                    ["/usr/bin/open", "-a", c],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                return True
        try:
            subprocess.Popen(
                ["/usr/bin/open", "-a", name],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return True
        except Exception:
            return False
    if sys_name == "Windows":
        ps = (
            f"$p = Get-Process | Where-Object {{ $_.MainWindowTitle -like '*{name}*' -or $_.ProcessName -like '*{name}*' }} "
            "| Select-Object -First 1; "
            "if ($p -and $p.MainWindowHandle -ne 0) { "
            "Add-Type 'using System; using System.Runtime.InteropServices; "
            "public static class Fg { [DllImport(\"user32.dll\")] public static extern bool ShowWindow(IntPtr h, int c); "
            "[DllImport(\"user32.dll\")] public static extern bool SetForegroundWindow(IntPtr h); }'; "
            "[Fg]::ShowWindow($p.MainWindowHandle, 9) | Out-Null; "
            "[Fg]::SetForegroundWindow($p.MainWindowHandle) | Out-Null }"
        )
        try:
            subprocess.Popen(
                ["powershell", "-NoProfile", "-WindowStyle", "Hidden", "-Command", ps],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                creationflags=0x08000000,
            )
            return True
        except Exception:
            return False
    return False
