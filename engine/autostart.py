"""Cross-platform Launch-at-Login management (macOS LaunchAgent, Windows Startup)."""

from __future__ import annotations

import os
import platform
import plistlib
import subprocess
from pathlib import Path
from typing import Dict

MAC_LABEL = "com.local.agentping"
MAC_PLIST_PATH = Path.home() / "Library" / "LaunchAgents" / f"{MAC_LABEL}.plist"
MAC_APP_PATH = Path.home() / "Applications" / "AgentPing.app"


def _win_startup_link() -> Path:
    appdata = os.environ.get("APPDATA") or str(Path.home())
    return Path(appdata) / "Microsoft" / "Windows" / "Start Menu" / "Programs" / "Startup" / "AgentPing.lnk"


def is_autostart_enabled() -> bool:
    sys_name = platform.system()
    if sys_name == "Darwin":
        if not MAC_PLIST_PATH.exists():
            return False
        try:
            data = plistlib.loads(MAC_PLIST_PATH.read_bytes())
            return bool(data.get("RunAtLoad", False))
        except Exception:
            return False
    if sys_name == "Windows":
        return _win_startup_link().exists()
    return False


def set_autostart(enabled: bool) -> Dict[str, object]:
    sys_name = platform.system()
    if sys_name == "Darwin":
        if enabled:
            MAC_PLIST_PATH.parent.mkdir(parents=True, exist_ok=True)
            app_bin = MAC_APP_PATH / "Contents" / "MacOS" / "AgentPing"
            if not app_bin.exists():
                return {"ok": False, "enabled": False, "error": f"未找到 {app_bin}"}
            plist_data = {
                "Label": MAC_LABEL,
                "ProgramArguments": [str(app_bin)],
                "RunAtLoad": True,
                "KeepAlive": False,
                "ProcessType": "Interactive",
            }
            MAC_PLIST_PATH.write_bytes(plistlib.dumps(plist_data))
            return {"ok": True, "enabled": True, "path": str(MAC_PLIST_PATH)}
        else:
            if MAC_PLIST_PATH.exists():
                try:
                    subprocess.run(
                        ["/bin/launchctl", "unload", str(MAC_PLIST_PATH)],
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        timeout=5,
                    )
                except Exception:
                    pass
                try:
                    MAC_PLIST_PATH.unlink()
                except OSError:
                    pass
            return {"ok": True, "enabled": False, "path": str(MAC_PLIST_PATH)}

    if sys_name == "Windows":
        lnk = _win_startup_link()
        if enabled:
            root = Path(__file__).resolve().parent.parent
            vbs = root / "windows" / "launch.vbs"
            target = str(vbs) if vbs.exists() else str(root / "windows" / "AgentPingTray.ps1")
            ps = (
                f"$ws = New-Object -ComObject WScript.Shell; "
                f"$s = $ws.CreateShortcut('{str(lnk)}'); "
                f"$s.TargetPath = 'wscript.exe'; "
                f"$s.Arguments = '\"{target}\"'; "
                f"$s.WorkingDirectory = '{str(root)}'; "
                f"$s.Save()"
            )
            try:
                subprocess.run(
                    ["powershell", "-NoProfile", "-Command", ps],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    creationflags=0x08000000,
                    timeout=8,
                )
                return {"ok": True, "enabled": True, "path": str(lnk)}
            except Exception as exc:
                return {"ok": False, "enabled": False, "error": str(exc)}
        else:
            try:
                if lnk.exists():
                    lnk.unlink()
                return {"ok": True, "enabled": False, "path": str(lnk)}
            except Exception as exc:
                return {"ok": False, "enabled": False, "error": str(exc)}

    return {"ok": False, "enabled": False, "error": f"不支持的系统: {sys_name}"}
