"""Hardened local HTTP API + Webhook receiver + static Web UI + macOS stdio bridge."""

from __future__ import annotations

import argparse
import hmac
import json
import os
import platform
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, Optional
from urllib.parse import parse_qs, urlparse

from . import __version__, autostart, config, focus, hooks_manager, notifier, sounds, state
from .watchers import WatchHub, should_dedupe

WEB_DIR = Path(__file__).resolve().parent / "web"


def _build_api_state(hub: WatchHub) -> Dict[str, Any]:
    cfg = config.load_config()
    now = time.time()
    app_statuses = hub.get_statuses()
    apps_list = []
    for key, meta in config.APPS_META.items():
        st = app_statuses.get(key, {})
        apps_list.append(
            {
                "id": key,
                "name": meta["name"],
                "color": meta["color"],
                "mode": meta["mode"],
                "desc": meta["desc"],
                "enabled": cfg["apps"][key]["enabled"],
                "soundPreset": cfg["apps"][key]["soundPreset"],
                "detected": bool(st.get("detected")),
                "path": st.get("path", ""),
                "hook": st.get("hook", {"supported": False, "installed": False}),
                "note": st.get("note", ""),
                "webhookOnlyHint": bool(st.get("webhookOnlyHint", False)),
            }
        )
    return {
        "version": __version__,
        "platform": platform.system(),
        "port": cfg["port"],
        "muted": config.is_muted(cfg, now),
        "quietHoursActive": config.is_in_quiet_hours(cfg),
        "mutedUntil": cfg["mutedUntil"],
        "autoStart": autostart.is_autostart_enabled(),
        "config": cfg,
        "apps": apps_list,
        "sounds": sounds.list_sounds(),
        "history": state.load_history()[:120],
        "webhookUrl": f"http://127.0.0.1:{cfg['port']}/notify",
    }


def _is_loopback_host(host_header: str, port: int) -> bool:
    h = (host_header or "").strip().lower()
    if not h:
        return True
    return h in (
        f"127.0.0.1:{port}",
        f"localhost:{port}",
        "127.0.0.1",
        "localhost",
    )


def _is_allowed_origin(origin_header: str, port: int) -> bool:
    orig = (origin_header or "").strip().lower()
    if not orig:
        return True  # native clients / curl / hooks send no Origin header
    return orig in (f"http://127.0.0.1:{port}", f"http://localhost:{port}")


def create_handler(hub: WatchHub, port: int, api_token: str):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:
            return

        def _send_json(self, code: int, obj: Dict[str, Any]) -> None:
            raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(raw)

        def _check_loopback(self) -> bool:
            if not _is_loopback_host(self.headers.get("Host", ""), port):
                self._send_json(403, {"error": "forbidden host"})
                return False
            if not _is_allowed_origin(self.headers.get("Origin", ""), port):
                self._send_json(403, {"error": "forbidden origin"})
                return False
            return True

        def _check_api_auth(self, require_json: bool = False) -> bool:
            if not self._check_loopback():
                return False
            supplied = (self.headers.get("X-AgentPing-Token") or "").strip()
            if not supplied or not hmac.compare_digest(supplied, api_token):
                self._send_json(403, {"error": "invalid token"})
                return False
            if require_json:
                ctype = (self.headers.get("Content-Type") or "").split(";", 1)[0].strip().lower()
                if ctype != "application/json":
                    self._send_json(415, {"error": "Content-Type must be application/json"})
                    return False
            return True

        def _read_json(self) -> Dict[str, Any]:
            try:
                length = int(self.headers.get("Content-Length") or 0)
            except ValueError:
                length = 0
            if length <= 0 or length > 2 * 1024 * 1024:
                return {}
            body = self.rfile.read(length).decode("utf-8", errors="replace").strip()
            if not body:
                return {}
            try:
                val = json.loads(body)
                return val if isinstance(val, dict) else {}
            except Exception:
                return {}

        def do_GET(self) -> None:
            parsed = urlparse(self.path)
            if not self._check_loopback():
                return
            if parsed.path in ("/", "/index.html"):
                html_path = WEB_DIR / "index.html"
                if html_path.exists():
                    text = html_path.read_text(encoding="utf-8").replace("__AGENTPING_TOKEN__", api_token)
                    raw = text.encode("utf-8")
                else:
                    raw = b"<h3>AgentPing UI missing</h3>"
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(raw)))
                self.send_header("Cache-Control", "no-store")
                self.send_header("X-Content-Type-Options", "nosniff")
                self.end_headers()
                self.wfile.write(raw)
                return
            if parsed.path == "/api/state":
                if not self._check_api_auth():
                    return
                self._send_json(200, _build_api_state(hub))
                return
            if parsed.path == "/api/recent":
                if not self._check_api_auth():
                    return
                self._send_json(200, {"history": state.load_history()[:8]})
                return
            if parsed.path == "/health":
                self._send_json(200, {"ok": True, "version": __version__})
                return
            self._send_json(404, {"error": "not found"})

        def do_POST(self) -> None:
            parsed = urlparse(self.path)
            qs = parse_qs(parsed.query)

            # /notify stays loopback-friendly for 1-line curl/hook calls (still blocks cross-origin browser CSRF)
            if parsed.path == "/notify":
                if not self._check_loopback():
                    return
                body = self._read_json()
                src = str((qs.get("source") or [body.get("source") or "custom"])[0]).strip()
                if src not in config.APPS_META and src != "custom":
                    src = "custom"
                ev_kind = str((qs.get("event") or [body.get("event") or ""])[0]).strip().lower()
                notif_type = str(body.get("notification_type") or body.get("notificationType") or "").lower()
                app_name = config.APPS_META.get(src, {"name": src})["name"]

                raw_status = str(body.get("status") or "").lower()
                if raw_status in ("done", "request", "error", "pending", "test"):
                    status = raw_status
                elif ev_kind in ("notification", "permission_request", "request") or notif_type in (
                    "permission_prompt",
                    "elicitation_dialog",
                    "tool_permission",
                    "user_input_required",
                ):
                    status = "done" if notif_type == "idle_prompt" else "request"
                else:
                    status = "done"

                default_title = {
                    "request": f"{app_name} 等待你的确认 / 回复",
                    "error": f"{app_name} 任务失败",
                    "pending": f"{app_name} 阶段回复完成",
                }.get(status, f"{app_name} 任务已完成")
                title = str(body.get("title") or default_title)
                msg = str(
                    body.get("message")
                    or body.get("last_assistant_message")
                    or body.get("prompt_response")
                    or body.get("prompt")
                    or body.get("summary")
                    or ("需要你批准操作或回答问题" if status == "request" else "回复已就绪，请切回查看")
                )
                msg = " ".join(msg.strip().split())[:180]
                terminal_app = str((qs.get("terminal") or [body.get("terminalApp") or ""])[0]).strip()

                sid = str(body.get("session_id") or body.get("sessionId") or body.get("conversation_id") or "hook")
                if should_dedupe(f"{src}:{status}:{sid}", 3.5) and not body.get("force"):
                    self._send_json(200, {"ok": True, "deduped": True})
                    return

                res = notifier.notify_event(
                    source=src,
                    title=title,
                    message=msg,
                    meta=str(
                        body.get("meta")
                        or (
                            notif_type
                            if notif_type
                            else ("Hook 推送" if "AGENTPING_HOOK" in qs else "Webhook")
                        )
                    ),
                    status=status,
                    force=bool(body.get("force", False)),
                    target_app_override=terminal_app,
                )
                self._send_json(200, {"ok": True, "result": res})
                return

            # All management endpoints strictly require CSRF token + loopback Origin + application/json
            if not self._check_api_auth(require_json=True):
                return
            body = self._read_json()

            if parsed.path == "/api/config":
                patch = body.get("patch") if isinstance(body.get("patch"), dict) else body
                config.update_config(patch)
                self._send_json(200, _build_api_state(hub))
                return

            if parsed.path == "/api/mute":
                minutes = float(body.get("minutes", 0) or 0)
                mu = -1.0 if minutes < 0 else (0.0 if minutes == 0 else time.time() + minutes * 60.0)
                config.update_config({"mutedUntil": mu})
                self._send_json(200, _build_api_state(hub))
                return

            if parsed.path == "/api/test":
                src = str(body.get("source") or "antigravity")
                status = str(body.get("status") or "test")
                sound = body.get("sound") or None
                ch_override = body.get("channels") if isinstance(body.get("channels"), list) else None
                name = config.APPS_META.get(src, {"name": src})["name"]
                default_t = {
                    "error": f"{name} 任务失败",
                    "request": f"{name} 等待你的确认 / 回复",
                    "pending": f"{name} 阶段回复完成",
                }.get(status, f"{name} 任务已完成")
                default_m = (
                    "悬停在卡片上可暂停倒计时；点击卡片可跳转到对应应用，点 × 关闭。"
                    if status == "request"
                    else "极简高对比度卡片 + 渐变边缘柔光 + 直出音频（悬停暂停倒计时）。"
                )
                res = notifier.notify_event(
                    source=src,
                    title=str(body.get("title") or default_t),
                    message=str(body.get("message") or default_m),
                    meta="手动测试 · AgentPing",
                    status=status,
                    duration_seconds=42 if status in ("done", "test", "pending") else None,
                    force=True,
                    channels_override=ch_override,
                    sound_override=sound,
                    record_history=(ch_override != ["sound"]),
                )
                self._send_json(200, {"ok": True, "sent": res.get("sent"), "state": _build_api_state(hub)})
                return

            if parsed.path == "/api/history/clear":
                state.clear_history()
                self._send_json(200, _build_api_state(hub))
                return

            if parsed.path == "/api/open-app":
                app_name = str(body.get("app") or "").strip()
                ok = focus.open_app(app_name)
                self._send_json(200, {"ok": ok})
                return

            if parsed.path == "/api/hooks/install":
                app_id = str(body.get("appId") or "")
                res = hooks_manager.install_hook(app_id, port=config.load_config()["port"])
                self._send_json(200, {"ok": res.get("ok", False), "result": res, "state": _build_api_state(hub)})
                return

            if parsed.path == "/api/hooks/uninstall":
                app_id = str(body.get("appId") or "")
                res = hooks_manager.uninstall_hook(app_id)
                self._send_json(200, {"ok": res.get("ok", False), "result": res, "state": _build_api_state(hub)})
                return

            if parsed.path == "/api/autostart":
                enabled = bool(body.get("enabled", True))
                res = autostart.set_autostart(enabled)
                if res.get("ok"):
                    config.update_config({"autoStart": enabled})
                self._send_json(200, {"ok": res.get("ok", False), "result": res, "state": _build_api_state(hub)})
                return

            self._send_json(404, {"error": "not found"})

    return Handler


def _watch_parent_stdin() -> None:
    """Read newline JSON control messages (e.g. frontmost app updates); exit immediately on EOF."""
    try:
        while True:
            line = sys.stdin.buffer.readline()
            if not line:
                break
            text = line.decode("utf-8", errors="replace").strip()
            if not text:
                continue
            try:
                msg = json.loads(text)
                if isinstance(msg, dict) and msg.get("type") == "frontmost":
                    focus.set_native_frontmost(
                        str(msg.get("name") or ""),
                        str(msg.get("bundleId") or ""),
                    )
            except Exception:
                pass
    except Exception:
        pass
    os._exit(0)


def main() -> int:
    parser = argparse.ArgumentParser(description="AgentPing background watcher & local API server")
    parser.add_argument("--stdio-bridge", action="store_true", help="Emit JSON alert events to stdout for native macOS app")
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()

    config.ensure_data_dir()
    sounds.ensure_builtin_sounds()
    api_token = config.load_or_create_token()

    if args.stdio_bridge:
        notifier.enable_stdout_bridge(True)
        threading.Thread(target=_watch_parent_stdin, name="agentping-parent-stdin", daemon=True).start()

    cfg = config.load_config()
    port = args.port or int(cfg.get("port", config.DEFAULT_PORT))

    hub = WatchHub()
    hub.start()

    try:
        server = ThreadingHTTPServer(("127.0.0.1", port), create_handler(hub, port, api_token))
    except OSError as exc:
        if args.stdio_bridge:
            sys.stdout.buffer.write(
                (json.dumps({"type": "error", "message": f"Port {port} busy: {exc}"}) + "\n").encode("utf-8")
            )
            sys.stdout.buffer.flush()
        return 1

    if args.stdio_bridge:
        sys.stdout.buffer.write(
            (json.dumps({"type": "ready", "port": port, "version": __version__, "token": api_token}) + "\n").encode("utf-8")
        )
        sys.stdout.buffer.flush()

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        hub.stop()
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
