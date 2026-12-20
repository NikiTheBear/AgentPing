"""Read-only background watchers for all 7 AI apps (zero-config where possible)."""

from __future__ import annotations

import json
import os
import platform
import sqlite3
import threading
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

from . import config, hooks_manager, notifier

_DEDUPE_LOCK = threading.Lock()
_RECENT_EVENTS: Dict[str, float] = {}


def should_dedupe(key: str, window_seconds: float = 4.0) -> bool:
    now = time.time()
    with _DEDUPE_LOCK:
        # Prune stale keys occasionally
        if len(_RECENT_EVENTS) > 200:
            cutoff = now - 60.0
            for k in [k for k, t in _RECENT_EVENTS.items() if t < cutoff]:
                _RECENT_EVENTS.pop(k, None)
        last = _RECENT_EVENTS.get(key, 0.0)
        if (now - last) < window_seconds:
            return True
        _RECENT_EVENTS[key] = now
        return False


def _clean_text(text: Any, limit: int = 80) -> str:
    s = " ".join(str(text or "").strip().split())
    if len(s) <= limit:
        return s
    return s[: max(1, limit - 1)] + "…"


def _ro_connect(db_path: Path) -> Optional[sqlite3.Connection]:
    if not db_path.exists():
        return None
    try:
        uri = db_path.resolve().as_uri() + "?mode=ro"
        con = sqlite3.connect(uri, uri=True, timeout=2.0)
        con.execute("PRAGMA query_only = ON;")
        return con
    except Exception:
        return None


def _cherry_db_candidates() -> List[Path]:
    home = Path.home()
    sys_name = platform.system()
    if sys_name == "Darwin":
        return [home / "Library" / "Application Support" / "CherryStudio" / "Data" / "cherrystudio.sqlite"]
    if sys_name == "Windows":
        appdata = Path(os.environ.get("APPDATA") or home)
        localapp = Path(os.environ.get("LOCALAPPDATA") or home)
        return [
            appdata / "CherryStudio" / "Data" / "cherrystudio.sqlite",
            appdata / "cherry-studio" / "Data" / "cherrystudio.sqlite",
            localapp / "CherryStudio" / "Data" / "cherrystudio.sqlite",
        ]
    return [home / ".config" / "CherryStudio" / "Data" / "cherrystudio.sqlite"]


def _antigravity_db_candidates() -> List[Path]:
    home = Path.home()
    return [
        home / ".gemini" / "antigravity" / "conversation_summaries.db",
        home / ".gemini" / "antigravity-ide" / "conversation_summaries.db",
    ]


def _workbuddy_roots() -> List[Path]:
    home = Path.home()
    roots = [home / ".workbuddy-ai", home / ".workbuddy"]
    if platform.system() == "Darwin":
        roots.append(home / "Library" / "Application Support" / "WorkBuddy")
    elif platform.system() == "Windows":
        localapp = Path(os.environ.get("LOCALAPPDATA") or home)
        appdata = Path(os.environ.get("APPDATA") or home)
        roots.extend([localapp / "WorkBuddy", appdata / "WorkBuddy"])
    return roots


def _dsh_roots() -> List[Path]:
    env_home = os.environ.get("DSH_HOME", "").strip()
    roots = [Path(env_home)] if env_home else []
    roots.append(Path.home() / ".dsh")
    return roots


_REQUEST_EVENT_TOKENS = (
    "permission_prompt",
    "elicitation",
    "request_user_input",
    "approval_required",
    "waiting_for_input",
    "awaiting_approval",
    "requires_action",
    "ask_user",
    "askuserquestion",
    "permission",
    "approval",
    "权限",
    "确认",
    "授权",
    "审批",
    "批准",
    "询问",
)


def _looks_like_request(text: str) -> bool:
    low = str(text or "").lower()
    return any(k in low for k in _REQUEST_EVENT_TOKENS)


def _line_is_structured_request(line: str) -> bool:
    """Match structured request/permission/approval JSON events (avoids prose false positives)."""
    try:
        obj = json.loads(line)
    except Exception:
        return False
    if not isinstance(obj, dict):
        return False
    fields = [
        obj.get("type"),
        obj.get("event"),
        obj.get("notification_type"),
        obj.get("notificationType"),
        obj.get("status"),
        obj.get("name"),
    ]
    return any(isinstance(v, str) and _looks_like_request(v) for v in fields)


class AntigravityWatcher:
    def __init__(self) -> None:
        self._initialized: Set[str] = set()
        self._prev_status: Dict[str, Tuple[str, str, int]] = {}  # conv_id -> (db_key, status, not_fully_idle)
        self._started_at: Dict[str, float] = {}
        self._transcript_offsets: Dict[str, int] = {}
        self.detected = False
        self.active_db = ""

    def _poll_transcript_for_requests(self, db_path: Path, cid: str, title: str, preview: str) -> None:
        tp = db_path.parent / "brain" / cid / ".system_generated" / "logs" / "transcript.jsonl"
        if not tp.exists():
            return
        key = str(tp)
        try:
            size = tp.stat().st_size
        except OSError:
            return
        if key not in self._transcript_offsets:
            self._transcript_offsets[key] = size
            return
        prev = self._transcript_offsets[key]
        if size <= prev:
            if size < prev:
                self._transcript_offsets[key] = size
            return
        try:
            with tp.open("r", encoding="utf-8", errors="replace") as f:
                f.seek(prev)
                chunk = f.read(196 * 1024)
                self._transcript_offsets[key] = f.tell()
        except OSError:
            return

        for line in chunk.splitlines():
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except Exception:
                continue
            tcs = obj.get("tool_calls") or []
            if not isinstance(tcs, list):
                continue
            for tc in tcs:
                if isinstance(tc, dict) and tc.get("name") == "ask_question":
                    q_preview = ""
                    args = tc.get("args")
                    if isinstance(args, dict):
                        qs = args.get("questions")
                        if isinstance(qs, list) and qs and isinstance(qs[0], dict):
                            q_preview = _clean_text(qs[0].get("question"), 80)
                    if not should_dedupe(f"antigravity:req:{cid}", 5.0):
                        notifier.notify_event(
                            source="antigravity",
                            title="Antigravity 等待你的确认 / 回答",
                            message=q_preview or _clean_text(title or preview or "Agent 向你提出了问题", 72),
                            meta=f"#{cid[:6]} · ask_question",
                            status="request",
                        )

    def poll(self) -> None:
        dbs = [p for p in _antigravity_db_candidates() if p.exists()]
        self.detected = bool(dbs)
        if not dbs:
            return
        self.active_db = str(dbs[0])
        now = time.time()
        for db in dbs:
            key = str(db)
            con = _ro_connect(db)
            if con is None:
                continue
            try:
                rows = con.execute(
                    """
                    SELECT conversation_id, title, preview, status, not_fully_idle, killed,
                           parent_conversation_id, nesting_depth
                    FROM conversation_summaries
                    ORDER BY last_modified_time DESC
                    LIMIT 60
                    """
                ).fetchall()
            except Exception:
                con.close()
                continue
            con.close()

            first_run = key not in self._initialized
            for cid, title, preview, status, not_idle, killed, parent_id, depth in rows:
                cid = str(cid or "")
                st = str(status or "")
                nfi = int(not_idle or 0)
                if not cid:
                    continue
                if first_run:
                    self._prev_status[cid] = (key, st, nfi)
                    if st == "CASCADE_RUN_STATUS_RUNNING":
                        self._started_at[cid] = now
                        self._poll_transcript_for_requests(db, cid, str(title or ""), str(preview or ""))
                    continue

                prev = self._prev_status.get(cid)
                self._prev_status[cid] = (key, st, nfi)

                # Ignore subagents & killed conversations
                if int(killed or 0) == 1 or int(depth or 0) > 0 or (parent_id and str(parent_id).strip()):
                    continue

                prev_st = prev[1] if prev else ""
                st_up = st.upper()
                if st_up != prev_st.upper() and any(k in st_up for k in ("WAIT", "APPROV", "CONFIRM", "INPUT", "PERMISSION")):
                    if not should_dedupe(f"antigravity:req:{cid}", 5.0):
                        notifier.notify_event(
                            source="antigravity",
                            title="Antigravity 等待你的确认 / 授权",
                            message=_clean_text(title or preview or "需要你的操作以继续", 72),
                            meta=f"#{cid[:6]}",
                            status="request",
                        )

                if st == "CASCADE_RUN_STATUS_RUNNING":
                    if prev_st != "CASCADE_RUN_STATUS_RUNNING":
                        self._started_at[cid] = now
                    self._poll_transcript_for_requests(db, cid, str(title or ""), str(preview or ""))
                    continue

                if prev_st == "CASCADE_RUN_STATUS_RUNNING" and st == "CASCADE_RUN_STATUS_IDLE":
                    started = self._started_at.pop(cid, None)
                    elapsed = (now - started) if started else None
                    if not should_dedupe(f"antigravity:{cid}", 3.0):
                        label = _clean_text(title or preview or "对话任务完成", 64)
                        notifier.notify_event(
                            source="antigravity",
                            title="Antigravity 任务已完成",
                            message=label,
                            meta=f"#{cid[:6]}",
                            status="done",
                            duration_seconds=elapsed,
                        )

            self._initialized.add(key)


class CherryStudioWatcher:
    def __init__(self) -> None:
        self._initialized = False
        self._last_ts_ms = 0
        self._seen_ids: Set[str] = set()
        self.detected = False
        self.active_db = ""

    def poll(self) -> None:
        db = next((p for p in _cherry_db_candidates() if p.exists()), None)
        self.detected = db is not None
        if db is None:
            return
        self.active_db = str(db)
        con = _ro_connect(db)
        if con is None:
            return
        try:
            if not self._initialized:
                row = con.execute("SELECT MAX(created_at) FROM notification_record").fetchone()
                self._last_ts_ms = int(row[0] or 0) if row else 0
                recent = con.execute(
                    "SELECT id FROM notification_record WHERE created_at >= ?",
                    (max(0, self._last_ts_ms - 5000),),
                ).fetchall()
                self._seen_ids = {str(r[0]) for r in recent}
                self._initialized = True
                return

            rows = con.execute(
                """
                SELECT id, kind, title, message, created_at, target
                FROM notification_record
                WHERE created_at >= ?
                ORDER BY created_at ASC
                LIMIT 50
                """,
                (max(0, self._last_ts_ms - 1000),),
            ).fetchall()
        except Exception:
            return
        finally:
            con.close()

        cfg = config.load_config()
        for rid, kind, title, msg, created_at, target_raw in rows:
            rid_s = str(rid)
            ts_ms = int(created_at or 0)
            if ts_ms > self._last_ts_ms:
                self._last_ts_ms = ts_ms
            if rid_s in self._seen_ids:
                continue
            self._seen_ids.add(rid_s)
            if len(self._seen_ids) > 500:
                self._seen_ids = set(list(self._seen_ids)[-250:])

            kind_s = str(kind or "")
            if kind_s in ("announcement", "release"):
                continue

            target: Dict[str, Any] = {}
            if target_raw:
                try:
                    target = json.loads(str(target_raw))
                except Exception:
                    target = {}
            result = target.get("result") if isinstance(target.get("result"), dict) else {}
            r_status = str(result.get("status") or "").lower()
            title_s = str(title or "Cherry Studio 通知")

            if r_status == "cancelled" or "已取消" in title_s:
                if cfg.get("skipCanceled", True):
                    continue

            dur_s = None
            if result.get("durationMs"):
                try:
                    dur_s = float(result["durationMs"]) / 1000.0
                except (TypeError, ValueError):
                    dur_s = None

            if r_status == "failed" or "失败" in title_s:
                status = "error"
                display_msg = _clean_text(result.get("errorSummary") or result.get("name") or msg, 120)
            elif (
                kind_s not in ("task-completion", "queue-completion", "task-result")
                or _looks_like_request(title_s)
                or _looks_like_request(r_status)
            ):
                status = "request"
                display_msg = _clean_text(msg or result.get("name") or "请切回 Cherry Studio 确认", 120)
            else:
                status = "done"
                display_msg = _clean_text(target.get("replyPreview") or msg or result.get("name"), 120)

            if not should_dedupe(f"cherry_studio:{rid_s}", 5.0):
                notifier.notify_event(
                    source="cherry_studio",
                    title=f"Cherry Studio · {title_s}",
                    message=display_msg,
                    meta=str(result.get("name") or "")[:40],
                    status=status,
                    duration_seconds=dur_s,
                )


class CodexWatcher:
    """Watches ~/.codex/thread_history_1.sqlite read-only (never edits config.toml)."""

    def __init__(self) -> None:
        self._initialized = False
        self._last_completed_at = 0
        self._last_item_ms = 0
        self._seen_turns: Set[str] = set()
        self._seen_items: Set[str] = set()
        self.detected = False
        self.active_db = ""

    def _lookup_thread_title(self, thread_id: str) -> str:
        state_db = Path.home() / ".codex" / "state_5.sqlite"
        con = _ro_connect(state_db)
        if con is None:
            return ""
        try:
            row = con.execute(
                "SELECT title, first_user_message, preview FROM threads WHERE id = ?",
                (thread_id,),
            ).fetchone()
            if row:
                for val in row:
                    if val and str(val).strip():
                        return _clean_text(val, 60)
        except Exception:
            pass
        finally:
            con.close()
        return ""

    def poll(self) -> None:
        db = Path.home() / ".codex" / "thread_history_1.sqlite"
        self.detected = db.exists()
        if not db.exists():
            return
        self.active_db = str(db)
        con = _ro_connect(db)
        if con is None:
            return
        try:
            if not self._initialized:
                row = con.execute("SELECT MAX(completed_at) FROM thread_turns WHERE completed_at IS NOT NULL").fetchone()
                self._last_completed_at = int(row[0] or 0) if row else 0
                recent = con.execute(
                    "SELECT turn_id FROM thread_turns WHERE completed_at >= ?",
                    (max(0, self._last_completed_at - 10),),
                ).fetchall()
                self._seen_turns = {str(r[0]) for r in recent}
                irow = con.execute("SELECT MAX(created_at_ms) FROM thread_items").fetchone()
                self._last_item_ms = int(irow[0] or 0) if irow else 0
                self._initialized = True
                return

            rows = con.execute(
                """
                SELECT thread_id, turn_id, status, error_json, completed_at, duration_ms
                FROM thread_turns
                WHERE (completed_at IS NOT NULL AND completed_at >= ?)
                   OR lower(status) IN ('waiting', 'requires_action', 'awaiting_approval', 'pending_approval', 'paused')
                ORDER BY COALESCE(completed_at, started_at) ASC
                LIMIT 40
                """,
                (max(0, self._last_completed_at - 2),),
            ).fetchall()
            req_items = con.execute(
                """
                SELECT thread_id, item_id, item_type, item_json, created_at_ms
                FROM thread_items
                WHERE created_at_ms > ?
                ORDER BY created_at_ms ASC
                LIMIT 40
                """,
                (self._last_item_ms,),
            ).fetchall()
        except Exception:
            return
        finally:
            con.close()

        for tid, item_id, item_type, item_json, cms in req_items:
            cms_i = int(cms or 0)
            if cms_i > self._last_item_ms:
                self._last_item_ms = cms_i
            iid = str(item_id)
            if iid in self._seen_items:
                continue
            self._seen_items.add(iid)
            if len(self._seen_items) > 500:
                self._seen_items = set(list(self._seen_items)[-250:])
            itype = str(item_type or "")
            if any(k in itype.lower() for k in ("approval", "permission", "request_user_input", "elicitation", "question")):
                thread_title = self._lookup_thread_title(str(tid))
                if not should_dedupe(f"codex:req:{iid}", 5.0):
                    notifier.notify_event(
                        source="codex",
                        title="Codex 等待你的确认 / 授权",
                        message=_clean_text(thread_title or itype, 90),
                        meta=f"#{str(tid)[:6]}",
                        status="request",
                    )

        cfg = config.load_config()
        for tid, turn_id, status, err_json, completed_at, dur_ms in rows:
            turn_s = str(turn_id)
            st = str(status or "").lower()
            comp = int(completed_at or 0)
            if comp > self._last_completed_at:
                self._last_completed_at = comp
            dedupe_turn_key = f"{turn_s}:{st}"
            if dedupe_turn_key in self._seen_turns:
                continue
            self._seen_turns.add(dedupe_turn_key)
            if len(self._seen_turns) > 500:
                self._seen_turns = set(list(self._seen_turns)[-250:])

            if st == "interrupted" and cfg.get("skipCanceled", True):
                continue

            if st in ("waiting", "requires_action", "awaiting_approval", "pending_approval", "paused"):
                ev_status = "request"
            elif st == "failed":
                ev_status = "error"
            else:
                ev_status = "done"

            dur_s = (float(dur_ms) / 1000.0) if dur_ms else None
            thread_title = self._lookup_thread_title(str(tid))
            err_msg = ""
            if err_json:
                try:
                    ej = json.loads(str(err_json))
                    err_msg = str(ej.get("message") or ej)
                except Exception:
                    err_msg = str(err_json)

            if not should_dedupe(f"codex:{ev_status}:{turn_s}", 5.0):
                title_txt = {
                    "error": "Codex 任务失败",
                    "request": "Codex 等待你的确认 / 授权",
                }.get(ev_status, "Codex 任务已完成")
                notifier.notify_event(
                    source="codex",
                    title=title_txt,
                    message=_clean_text(err_msg or thread_title or "本轮执行已结束", 100),
                    meta=f"#{str(tid)[:6]}",
                    status=ev_status,
                    duration_seconds=dur_s,
                )


class ClaudeCodeWatcher:
    """Passive JSONL tail watcher for ~/.claude/projects/**/*.jsonl (plus optional Stop Hook)."""

    def __init__(self) -> None:
        self._initialized = False
        self._file_offsets: Dict[str, int] = {}
        self.detected = False

    def poll(self) -> None:
        root = Path.home() / ".claude" / "projects"
        self.detected = root.exists()
        if not root.exists():
            return
        files = list(root.glob("*/*.jsonl")) + list(root.glob("*.jsonl"))
        if not self._initialized:
            for p in files:
                try:
                    self._file_offsets[str(p)] = p.stat().st_size
                except OSError:
                    pass
            self._initialized = True
            return

        for p in files:
            key = str(p)
            try:
                size = p.stat().st_size
            except OSError:
                continue
            prev = self._file_offsets.get(key, 0)
            if size <= prev:
                if size < prev:
                    self._file_offsets[key] = size
                continue
            try:
                with p.open("r", encoding="utf-8", errors="replace") as f:
                    f.seek(prev)
                    chunk = f.read(256 * 1024)
                    self._file_offsets[key] = f.tell()
            except OSError:
                continue

            for line in chunk.splitlines():
                line = line.strip()
                if not line:
                    continue
                try:
                    obj = json.loads(line)
                except Exception:
                    continue
                msg = obj.get("message") if isinstance(obj.get("message"), dict) else obj
                role = msg.get("role") or obj.get("type")
                stop_reason = msg.get("stop_reason") or obj.get("stop_reason")
                sid = str(obj.get("sessionId") or p.stem)
                content = msg.get("content")
                if role == "assistant" and isinstance(content, list):
                    for block in content:
                        if (
                            isinstance(block, dict)
                            and block.get("type") == "tool_use"
                            and str(block.get("name") or "") in ("AskUserQuestion", "ask_user", "request_permission")
                        ):
                            if not should_dedupe(f"claude_code:request:{sid}", 4.0):
                                q_in = block.get("input") if isinstance(block.get("input"), dict) else {}
                                q_txt = ""
                                qs = q_in.get("questions")
                                if isinstance(qs, list) and qs and isinstance(qs[0], dict):
                                    q_txt = _clean_text(qs[0].get("question"), 80)
                                notifier.notify_event(
                                    source="claude_code",
                                    title="Claude Code 等待你的确认 / 回答",
                                    message=q_txt or "Agent 向你发起提问或请求",
                                    meta=p.parent.name[-24:],
                                    status="request",
                                )
                if role == "assistant" and stop_reason == "end_turn":
                    if not should_dedupe(f"claude_code:done:{sid}", 4.0):
                        preview = ""
                        if isinstance(content, list):
                            for block in content:
                                if isinstance(block, dict) and block.get("type") == "text":
                                    preview = _clean_text(block.get("text"), 80)
                                    break
                        notifier.notify_event(
                            source="claude_code",
                            title="Claude Code 任务已完成",
                            message=preview or "回复已生成",
                            meta=p.parent.name[-24:],
                            status="done",
                        )


class GeminiCliWatcher:
    """Passive watcher for Gemini CLI ~/.gemini/tmp/*/chats/* (plus optional AfterAgent Hook)."""

    def __init__(self) -> None:
        self._initialized = False
        self._mtimes: Dict[str, float] = {}
        self.detected = False

    def poll(self) -> None:
        tmp_root = Path.home() / ".gemini" / "tmp"
        gemini_app = Path("/Applications/Gemini.app").exists()
        self.detected = tmp_root.exists() or gemini_app
        if not tmp_root.exists():
            return
        files = list(tmp_root.glob("*/chats/*.json")) + list(tmp_root.glob("*/chats/*.jsonl"))
        if not self._initialized:
            for p in files:
                try:
                    self._mtimes[str(p)] = p.stat().st_mtime
                except OSError:
                    pass
            self._initialized = True
            return

        for p in files:
            key = str(p)
            try:
                mt = p.stat().st_mtime
            except OSError:
                continue
            prev_mt = self._mtimes.get(key, 0.0)
            if mt <= prev_mt:
                continue
            self._mtimes[key] = mt
            # Only fire if Gemini replied recently and file settled
            if not should_dedupe(f"gemini:{p.stem}", 4.0):
                notifier.notify_event(
                    source="gemini",
                    title="Gemini CLI 回复已完成",
                    message=p.name,
                    meta="会话更新",
                    status="done",
                )


class IdleDirWatcher:
    """Generic quiet-after-write watcher for WorkBuddy & DeepSeek Harness session logs."""

    def __init__(self, source: str, label: str, roots_fn, idle_seconds: float = 2.2) -> None:
        self.source = source
        self.label = label
        self._roots_fn = roots_fn
        self._idle_seconds = idle_seconds
        self._initialized = False
        self._known_sig: Dict[str, Tuple[float, int]] = {}
        self._pending: Dict[str, float] = {}
        self.detected = False
        self.active_dir = ""

    def _collect_files(self) -> List[Path]:
        found: List[Path] = []
        any_root = False
        for r in self._roots_fn():
            if r.exists():
                any_root = True
                if not self.active_dir:
                    self.active_dir = str(r)
                for sub in ("sessions", "projects", "chats", "logs"):
                    sub_p = r / sub
                    if sub_p.exists():
                        for pat in ("*.jsonl", "*.jsonl.zstd", "*.json"):
                            found.extend(list(sub_p.rglob(pat))[:100])
        self.detected = any_root
        return found

    def poll(self) -> None:
        files = self._collect_files()
        now = time.time()
        if not self._initialized:
            for p in files:
                try:
                    st = p.stat()
                    self._known_sig[str(p)] = (st.st_mtime, st.st_size)
                except OSError:
                    pass
            self._initialized = True
            return

        for p in files:
            key = str(p)
            try:
                st = p.stat()
            except OSError:
                continue
            sig = (st.st_mtime, st.st_size)
            old = self._known_sig.get(key)
            if old != sig:
                self._known_sig[key] = sig
                if p.name.startswith("startup-"):
                    continue
                # Immediately detect explicit request/permission/approval events in JSONL tails
                if p.suffix == ".jsonl" and old is not None and sig[1] > old[1]:
                    try:
                        with p.open("r", encoding="utf-8", errors="replace") as f:
                            f.seek(old[1])
                            chunk = f.read(64 * 1024)
                        if any(_line_is_structured_request(ln) for ln in chunk.splitlines() if ln.strip()):
                            if not should_dedupe(f"{self.source}:request:{p.stem}", 6.0):
                                notifier.notify_event(
                                    source=self.source,
                                    title=f"{self.label} 等待你的确认 / 授权",
                                    message=f"会话请求：{p.name}",
                                    meta="自动目录监听",
                                    status="request",
                                )
                                continue
                    except OSError:
                        pass
                self._pending[key] = now

        for key, changed_at in list(self._pending.items()):
            if (now - changed_at) >= self._idle_seconds:
                self._pending.pop(key, None)
                p = Path(key)
                if not should_dedupe(f"{self.source}:{p.stem}", 5.0):
                    notifier.notify_event(
                        source=self.source,
                        title=f"{self.label} 任务已完成",
                        message=f"会话更新：{p.name}",
                        meta="自动目录监听",
                        status="done",
                    )


class WatchHub:
    def __init__(self) -> None:
        self.antigravity = AntigravityWatcher()
        self.cherry = CherryStudioWatcher()
        self.codex = CodexWatcher()
        self.claude = ClaudeCodeWatcher()
        self.gemini = GeminiCliWatcher()
        self.workbuddy = IdleDirWatcher("workbuddy", "WorkBuddy", _workbuddy_roots, idle_seconds=2.2)
        self.dsh = IdleDirWatcher("deepseek_harness", "DeepSeek Harness", _dsh_roots, idle_seconds=2.5)
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None

    def start(self) -> None:
        if self._thread is not None and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._loop, name="agentping-watchers", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()

    def _loop(self) -> None:
        tick = 0
        while not self._stop.is_set():
            try:
                self.antigravity.poll()
                self.cherry.poll()
                self.codex.poll()
                if tick % 2 == 0:
                    self.claude.poll()
                    self.gemini.poll()
                    self.workbuddy.poll()
                    self.dsh.poll()
            except Exception:
                pass
            tick += 1
            self._stop.wait(timeout=1.2)

    def get_statuses(self) -> Dict[str, Dict[str, Any]]:
        return {
            "antigravity": {
                "detected": self.antigravity.detected,
                "path": self.antigravity.active_db,
                "hook": {"supported": False, "installed": False},
            },
            "cherry_studio": {
                "detected": self.cherry.detected,
                "path": self.cherry.active_db,
                "hook": {"supported": False, "installed": False},
            },
            "codex": {
                "detected": self.codex.detected,
                "path": self.codex.active_db,
                "hook": {"supported": False, "installed": False},
            },
            "claude_code": {
                "detected": self.claude.detected,
                "path": str(Path.home() / ".claude" / "projects"),
                "hook": hooks_manager.get_hook_status("claude_code"),
            },
            "gemini": {
                "detected": self.gemini.detected,
                "path": str(Path.home() / ".gemini" / "settings.json"),
                "hook": hooks_manager.get_hook_status("gemini"),
                "note": "Gemini CLI 支持 Hook 与本地会话；Gemini.app 桌面版无本地对话数据库",
            },
            "workbuddy": {
                "detected": self.workbuddy.detected,
                "path": self.workbuddy.active_dir or str(Path.home() / ".workbuddy-ai"),
                "hook": hooks_manager.get_hook_status("workbuddy"),
            },
            "deepseek_harness": {
                "detected": self.dsh.detected,
                "path": self.dsh.active_dir or str(Path.home() / ".dsh"),
                "hook": {"supported": False, "installed": False},
                "webhookOnlyHint": True,
            },
        }
