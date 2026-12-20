"""Cross-platform synthesized gentle alert chimes + OS sound catalog."""

from __future__ import annotations

import math
import platform
import struct
import wave
from pathlib import Path
from typing import Dict, List, Optional, Tuple

from . import config

SAMPLE_RATE = 44100

BUILTIN_CHIMES: Dict[str, Dict[str, object]] = {
    "chime_done": {
        "label": "清脆双音（默认完成）",
        "notes": [
            (587.33, 0.00, 0.28, 0.42),
            (880.00, 0.13, 0.48, 0.45),
        ],
    },
    "chime_soft": {
        "label": "温柔木琴",
        "notes": [
            (523.25, 0.00, 0.22, 0.36),
            (659.25, 0.10, 0.24, 0.36),
            (783.99, 0.20, 0.42, 0.40),
        ],
    },
    "chime_bell": {
        "label": "空灵风铃",
        "notes": [
            (1046.50, 0.00, 0.65, 0.36),
            (1318.51, 0.08, 0.55, 0.24),
        ],
    },
    "chime_pulse": {
        "label": "科技脉冲",
        "notes": [
            (698.46, 0.00, 0.14, 0.40),
            (932.33, 0.11, 0.30, 0.42),
        ],
    },
    "chime_request": {
        "label": "上扬提醒（等待确认 / 请求）",
        "notes": [
            (523.25, 0.00, 0.16, 0.44),
            (659.25, 0.13, 0.16, 0.46),
            (783.99, 0.28, 0.34, 0.48),
        ],
    },
    "chime_error": {
        "label": "低沉三拍（错误）",
        "notes": [
            (392.00, 0.00, 0.16, 0.48),
            (311.13, 0.15, 0.18, 0.50),
            (261.63, 0.32, 0.40, 0.52),
        ],
    },
}


def _synth_wav(path: Path, notes: List[Tuple[float, float, float, float]]) -> None:
    total = max(s + d for _, s, d, _ in notes) + 0.08
    n = int(SAMPLE_RATE * total)
    buf = [0.0] * n
    for freq, start, dur, gain in notes:
        i0 = int(start * SAMPLE_RATE)
        length = int(dur * SAMPLE_RATE)
        attack = min(int(0.012 * SAMPLE_RATE), max(1, length // 6))
        for k in range(length):
            idx = i0 + k
            if idx >= n:
                break
            t = k / SAMPLE_RATE
            env = (k / attack) if k < attack else math.exp(-4.2 * (t - attack / SAMPLE_RATE) / max(dur, 0.05))
            wave_val = (
                0.78 * math.sin(2.0 * math.pi * freq * t)
                + 0.16 * math.sin(4.0 * math.pi * freq * t) * math.exp(-5.0 * t)
                + 0.06 * math.sin(6.0 * math.pi * freq * t) * math.exp(-8.0 * t)
            )
            buf[idx] += gain * env * wave_val
    peak = max((abs(x) for x in buf), default=1.0)
    scale = 0.88 / peak if peak > 0.88 else 1.0
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(SAMPLE_RATE)
        out = bytearray()
        for x in buf:
            out.extend(struct.pack("<h", max(-32767, min(32767, int(x * scale * 32767)))))
        wf.writeframes(bytes(out))


def ensure_builtin_sounds() -> Dict[str, Path]:
    out: Dict[str, Path] = {}
    config.SOUNDS_DIR.mkdir(parents=True, exist_ok=True)
    for name, spec in BUILTIN_CHIMES.items():
        p = config.SOUNDS_DIR / f"{name}.wav"
        if not p.exists():
            _synth_wav(p, spec["notes"])  # type: ignore[arg-type]
        out[name] = p
    return out


def list_sounds() -> List[Dict[str, str]]:
    items: List[Dict[str, str]] = [
        {"id": f"builtin:{k}", "label": str(v["label"]), "group": "跨平台内置"}
        for k, v in BUILTIN_CHIMES.items()
    ]
    if platform.system() == "Darwin":
        sys_dir = Path("/System/Library/Sounds")
        if sys_dir.is_dir():
            for p in sorted(sys_dir.glob("*.aiff")):
                items.append({"id": f"system:{p.stem}", "label": f"macOS · {p.stem}", "group": "系统音效"})
    elif platform.system() == "Windows":
        for alias, label in [
            ("Asterisk", "Windows · Asterisk"),
            ("Exclamation", "Windows · Exclamation"),
            ("Hand", "Windows · Critical"),
            ("Beep", "Windows · Beep"),
        ]:
            items.append({"id": f"system:{alias}", "label": label, "group": "系统音效"})
    return items


def resolve_sound(preset_id: str) -> Tuple[str, Optional[Path]]:
    pid = (preset_id or "builtin:chime_done").strip()
    if pid.startswith("builtin:"):
        name = pid.split(":", 1)[1]
        if name not in BUILTIN_CHIMES:
            name = "chime_done"
        return ("file", ensure_builtin_sounds()[name])
    if pid.startswith("system:"):
        name = pid.split(":", 1)[1]
        if platform.system() == "Darwin":
            cand = Path("/System/Library/Sounds") / f"{name}.aiff"
            if cand.exists():
                return ("file", cand)
        elif platform.system() == "Windows":
            return ("win_alias", Path(name))
    else:
        cand = Path(pid).expanduser()
        if cand.exists() and cand.is_file():
            return ("file", cand)
    return ("file", ensure_builtin_sounds()["chime_done"])
