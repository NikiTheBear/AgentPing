"""Persistent watcher cursors and notification history."""

from __future__ import annotations

import json
import os
import threading
import time
from typing import Any, Dict, List

from . import config

_LOCK = threading.Lock()
MAX_HISTORY = 200


def _read_json(path, default):
    if not path.exists():
        return default
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return default


def load_history() -> List[Dict[str, Any]]:
    with _LOCK:
        raw = _read_json(config.HISTORY_PATH, [])
        return raw if isinstance(raw, list) else []


def append_history(event: Dict[str, Any]) -> Dict[str, Any]:
    item = dict(event)
    item.setdefault("timestamp", time.time())
    item.setdefault("id", f"{int(item['timestamp'] * 1000)}-{os.getpid()}")
    with _LOCK:
        config.ensure_data_dir()
        items = _read_json(config.HISTORY_PATH, [])
        if not isinstance(items, list):
            items = []
        items.insert(0, item)
        items = items[:MAX_HISTORY]
        config.atomic_write_json(config.HISTORY_PATH, items)
    return item


def clear_history() -> None:
    with _LOCK:
        config.ensure_data_dir()
        config.atomic_write_json(config.HISTORY_PATH, [])


def load_state() -> Dict[str, Any]:
    with _LOCK:
        raw = _read_json(config.STATE_PATH, {})
        return raw if isinstance(raw, dict) else {}


def save_state(data: Dict[str, Any]) -> None:
    with _LOCK:
        config.ensure_data_dir()
        config.atomic_write_json(config.STATE_PATH, data)
