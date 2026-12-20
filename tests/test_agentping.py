"""Unit & integration tests for AgentPing (zero external dependencies)."""

from __future__ import annotations

import datetime
import json
import sqlite3
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock

from engine import config, focus, hooks_manager, icon_gen, notifier, server, sounds, state, watchers


class AgentPingBaseTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_dir = Path(self._tmp.name)
        self._orig_data_dir = config.DATA_DIR
        config.set_data_dir(self.tmp_dir / "data")
        config.ensure_data_dir()
        notifier.reset_cooldowns()
        self.captured = []
        notifier.set_event_listener(self.captured.append)

    def tearDown(self) -> None:
        notifier.set_event_listener(None)
        config.set_data_dir(self._orig_data_dir)
        self._tmp.cleanup()


class ConfigAndQuietHoursTests(AgentPingBaseTest):
    def test_overnight_quiet_hours(self) -> None:
        cfg = config.sanitize_config({"quietHours": {"enabled": True, "start": "23:00", "end": "08:00"}})
        self.assertTrue(config.is_in_quiet_hours(cfg, datetime.datetime(2026, 1, 1, 23, 30)))
        self.assertTrue(config.is_in_quiet_hours(cfg, datetime.datetime(2026, 1, 1, 3, 15)))
        self.assertFalse(config.is_in_quiet_hours(cfg, datetime.datetime(2026, 1, 1, 8, 0)))
        self.assertFalse(config.is_in_quiet_hours(cfg, datetime.datetime(2026, 1, 1, 14, 0)))

    def test_daytime_quiet_hours(self) -> None:
        cfg = config.sanitize_config({"quietHours": {"enabled": True, "start": "14:00", "end": "16:30"}})
        self.assertTrue(config.is_in_quiet_hours(cfg, datetime.datetime(2026, 1, 1, 15, 0)))
        self.assertFalse(config.is_in_quiet_hours(cfg, datetime.datetime(2026, 1, 1, 13, 59)))
        self.assertFalse(config.is_in_quiet_hours(cfg, datetime.datetime(2026, 1, 1, 16, 30)))

    def test_invalid_hhmm_falls_back(self) -> None:
        cfg = config.sanitize_config({"quietHours": {"enabled": True, "start": "99:99", "end": "bad"}})
        self.assertEqual(cfg["quietHours"]["start"], "23:00")
        self.assertEqual(cfg["quietHours"]["end"], "08:00")

    def test_sounds_and_ico_generation(self) -> None:
        chimes = sounds.ensure_builtin_sounds()
        self.assertIn("chime_done", chimes)
        self.assertIn("chime_request", chimes)
        self.assertIn("chime_error", chimes)
        ico = icon_gen.write_ico(self.tmp_dir / "agentping.ico")
        raw = ico.read_bytes()
        self.assertGreater(len(raw), 100)
        self.assertEqual(raw[:4], b"\x00\x00\x01\x00")


class FocusAndCooldownTests(AgentPingBaseTest):
    def test_frontmost_mute_and_soft_sound(self) -> None:
        config.update_config({"focusBehavior": "mute", "burstWindowSeconds": 0, "soundCooldownSeconds": 0})
        res = notifier.notify_event("antigravity", "Done", frontmost_override="Antigravity")
        self.assertFalse(res["sent"])
        self.assertEqual(res["reason"], "app_focused")

        config.update_config({"focusBehavior": "soft_sound"})
        res2 = notifier.notify_event("antigravity", "Done", frontmost_override="Antigravity")
        self.assertTrue(res2["sent"])
        self.assertEqual(res2["payload"]["channels"], ["sound"])
        self.assertLess(res2["payload"]["sound"]["volume"], 0.45)

    def test_burst_coalescing_and_sound_cooldown(self) -> None:
        config.update_config({"focusBehavior": "off", "burstWindowSeconds": 5.0, "soundCooldownSeconds": 5.0})
        r1 = notifier.notify_event("codex", "First", status="done")
        r2 = notifier.notify_event("codex", "Second", status="done")
        r3 = notifier.notify_event("cherry_studio", "Other", status="done")
        self.assertTrue(r1["sent"])
        self.assertFalse(r2["sent"])
        self.assertEqual(r2["reason"], "burst_coalesced")
        self.assertTrue(r3["sent"])
        # Sound cooldown drops chime on immediate second alert from another app
        self.assertIn("sound", r1["payload"]["channels"])
        self.assertNotIn("sound", r3["payload"]["channels"])


class WatchersTests(AgentPingBaseTest):
    def test_antigravity_completion_and_ask_question(self) -> None:
        config.update_config({"focusBehavior": "off", "burstWindowSeconds": 0, "soundCooldownSeconds": 0})
        ag_dir = self.tmp_dir / "ag"
        db = ag_dir / "conversation_summaries.db"
        tlog = ag_dir / "brain" / "c1" / ".system_generated" / "logs" / "transcript.jsonl"
        tlog.parent.mkdir(parents=True, exist_ok=True)
        tlog.write_text("", encoding="utf-8")

        con = sqlite3.connect(db)
        con.execute(
            """CREATE TABLE conversation_summaries (
                conversation_id TEXT, title TEXT, preview TEXT, status TEXT,
                not_fully_idle INT, killed INT, parent_conversation_id TEXT,
                nesting_depth INT, last_modified_time TEXT
            )"""
        )
        con.execute(
            "INSERT INTO conversation_summaries VALUES ('c1','My Task','','CASCADE_RUN_STATUS_RUNNING',1,0,'',0,'2026-01-01')"
        )
        con.execute(
            "INSERT INTO conversation_summaries VALUES ('sub1','Sub','','CASCADE_RUN_STATUS_RUNNING',1,0,'c1',1,'2026-01-01')"
        )
        con.commit()
        con.close()

        w = watchers.AntigravityWatcher()
        with mock.patch("engine.watchers._antigravity_db_candidates", return_value=[db]):
            w.poll()  # baseline
            self.assertEqual(len(self.captured), 0)

            # Append ask_question
            with tlog.open("a", encoding="utf-8") as f:
                f.write(
                    json.dumps(
                        {
                            "type": "PLANNER_RESPONSE",
                            "tool_calls": [
                                {"name": "ask_question", "args": {"questions": [{"question": "要继续吗？"}]}}
                            ],
                        }
                    )
                    + "\n"
                )
            w.poll()
            self.assertEqual(len(self.captured), 1)
            self.assertEqual(self.captured[-1]["status"], "request")
            self.assertIn("要继续吗", self.captured[-1]["message"])

            # Transition both main and subagent to IDLE -> only main alerts!
            con = sqlite3.connect(db)
            con.execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE', not_fully_idle=0")
            con.commit()
            con.close()
            w.poll()
            self.assertEqual(len(self.captured), 2)
            self.assertEqual(self.captured[-1]["status"], "done")

    def test_structured_request_classifier_avoids_prose(self) -> None:
        self.assertTrue(watchers._line_is_structured_request('{"type":"permission_prompt"}'))
        self.assertTrue(watchers._line_is_structured_request('{"notification_type":"elicitation_dialog"}'))
        self.assertFalse(
            watchers._line_is_structured_request('{"type":"assistant","content":"这里讨论 permission 与 确认"}')
        )

    def test_hooks_install_and_uninstall_preserve_existing(self) -> None:
        fake = self.tmp_dir / "settings.json"
        fake.write_text(
            json.dumps({"theme": "dark", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo keep"}]}]}}),
            encoding="utf-8",
        )
        orig = hooks_manager._target_info
        hooks_manager._target_info = lambda app_id: {
            "path": fake,
            "events": [
                {"name": "Stop", "kind": "stop", "matcher": None, "timeout": 5},
                {"name": "Notification", "kind": "notification", "matcher": None, "timeout": 5},
            ],
        }
        try:
            r1 = hooks_manager.install_hook("claude_code", port=47831)
            self.assertTrue(r1["ok"])
            self.assertEqual(set(r1["events"]), {"Stop", "Notification"})
            self.assertTrue(hooks_manager.get_hook_status("claude_code")["installed"])
            r2 = hooks_manager.uninstall_hook("claude_code")
            self.assertTrue(r2["ok"])
            self.assertFalse(hooks_manager.get_hook_status("claude_code")["installed"])
            saved = json.loads(fake.read_text(encoding="utf-8"))
            self.assertEqual(saved["theme"], "dark")
            self.assertEqual(len(saved["hooks"]["Stop"]), 1)
            self.assertNotIn("Notification", saved["hooks"])
        finally:
            hooks_manager._target_info = orig


class HttpSecurityAndWebhookTests(AgentPingBaseTest):
    def setUp(self) -> None:
        super().setUp()
        config.update_config({"focusBehavior": "off", "burstWindowSeconds": 0, "soundCooldownSeconds": 0})
        self.hub = watchers.WatchHub()
        self.token = "test-secret-token-1234567890abcdef"
        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), server.create_handler(self.hub, 0, self.token))
        self.port = self.srv.server_address[1]
        # Recreate handler with actual bound port for strict Origin/Host checks
        self.srv.RequestHandlerClass = server.create_handler(self.hub, self.port, self.token)
        self.thread = threading.Thread(target=self.srv.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.srv.shutdown()
        self.srv.server_close()
        super().tearDown()

    def _req(self, method: str, path: str, body: bytes | None = None, headers: dict | None = None):
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}{path}",
            data=body,
            headers=headers or {},
            method=method,
        )
        try:
            with urllib.request.urlopen(req, timeout=3) as resp:
                return resp.status, resp.read().decode("utf-8")
        except urllib.error.HTTPError as err:
            return err.code, err.read().decode("utf-8")

    def test_csrf_and_content_type_protection(self) -> None:
        # Missing token -> 403
        code, _ = self._req("POST", "/api/config", b'{"patch":{}}', {"Content-Type": "application/json"})
        self.assertEqual(code, 403)
        # Foreign Origin -> 403 even with valid token
        code, _ = self._req(
            "POST",
            "/api/config",
            b'{"patch":{}}',
            {
                "Content-Type": "application/json",
                "X-AgentPing-Token": self.token,
                "Origin": "https://evil.example",
            },
        )
        self.assertEqual(code, 403)
        # text/plain simple POST -> 415 even with valid token
        code, _ = self._req(
            "POST",
            "/api/config",
            b'{"patch":{}}',
            {"Content-Type": "text/plain", "X-AgentPing-Token": self.token},
        )
        self.assertEqual(code, 415)
        # Valid token + application/json -> 200
        code, body = self._req(
            "POST",
            "/api/config",
            b'{"patch":{"skipCanceled":false}}',
            {"Content-Type": "application/json", "X-AgentPing-Token": self.token},
        )
        self.assertEqual(code, 200)
        self.assertFalse(json.loads(body)["config"]["skipCanceled"])

    def test_notify_webhook_classifies_request_and_blocks_foreign_origin(self) -> None:
        code, _ = self._req(
            "POST",
            "/notify?source=claude_code",
            b'{"notification_type":"permission_prompt"}',
            {"Content-Type": "application/json", "Origin": "https://evil.example"},
        )
        self.assertEqual(code, 403)

        code, _ = self._req(
            "POST",
            "/notify?source=claude_code&event=notification&terminal=iTerm",
            b'{"notification_type":"permission_prompt","message":"Allow bash?"}',
            {"Content-Type": "application/json"},
        )
        self.assertEqual(code, 200)
        self.assertEqual(self.captured[-1]["status"], "request")
        self.assertEqual(self.captured[-1]["macApp"], "iTerm")
        self.assertIn("Allow bash?", self.captured[-1]["message"])


if __name__ == "__main__":
    unittest.main()
