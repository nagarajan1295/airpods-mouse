"""Parse the UDP messages the iPhone app sends.

Each UDP packet is one small JSON object, either a head sample:
    {"t": 123.45, "yaw": 0.12, "pitch": -0.05, "roll": 0.01}   (radians)
or a command:
    {"cmd": "recenter"} | {"cmd": "pause"} | {"cmd": "resume"}
    {"cmd": "left_click"} | {"cmd": "right_click"} | {"cmd": "double_click"}
or, from the trackpad, keyboard and presenter tabs:
    {"move": [dx, dy]} | {"scroll": n} | {"button": "left", "down": true}
    {"key": "copy"} | {"text": "hello"}
A sample with "src": "phone" comes from the iPhone's own gyroscope.
"""

from __future__ import annotations

import json
import math
from dataclasses import dataclass

from head_mapper import Sample

MAX_PACKET_BYTES = 512
COMMANDS = frozenset({
    "recenter", "pause", "resume",
    "left_click", "right_click", "double_click",  # AirPods stem presses / app buttons
    "toggle_scroll", "calibrate",  # app buttons
    "faster", "slower", "wider", "narrower",  # AirPods swipes
})
# app sliders and switches
SETTINGS = frozenset({"sensitivity", "scroll_speed", "buffer", "assist", "snap",
                      "flick", "flick_angle", "flick_speed"})


KEY_NAMES = frozenset({
    "enter", "esc", "backspace", "tab", "space", "left", "right", "up", "down",
    "copy", "paste", "cut", "undo", "redo", "select_all", "save", "find",
    "new_tab", "close_tab", "back", "switch_app", "desktop", "start_menu",
    "play_pause", "volume_up", "volume_down", "mute",
    "show_start", "show_here", "black_screen", "laser",
    "delete", "home", "end", "page_up", "page_down", "print_screen",
    "run", "lock", "task_manager", "explorer", "settings", "snip", "clipboard", "search",
    "task_view", "close_window", "refresh", "maximize", "minimize", "snap_left", "snap_right",
    "next_desktop", "prev_desktop",
    *"abcdefghijklmnopqrstuvwxyz0123456789", *(f"f{n}" for n in range(1, 13)),
})
MODIFIERS = ("ctrl", "alt", "shift", "win")
MAX_TEXT = 100


class ProtocolError(ValueError):
    """Raised for any packet that isn't a valid sample or command."""


@dataclass(frozen=True)
class Command:
    name: str


@dataclass(frozen=True)
class Setting:
    name: str
    value: float


@dataclass(frozen=True)
class Input:
    """Direct mouse or keyboard input. Only accepted from the paired phone."""
    kind: str  # "move", "scroll", "hscroll", "zoom", "button", "key" or "text"
    value: object
    down: bool | None = None  # buttons: None is a whole click
    mods: tuple[str, ...] = ()  # keys held with a "key"


@dataclass(frozen=True)
class PhoneSample:
    sample: Sample


def _input(obj: dict) -> Input | None:
    if "move" in obj:
        pair = obj["move"]
        if not isinstance(pair, list) or len(pair) != 2:
            raise ProtocolError("'move' must be [dx, dy]")
        dx, dy = (_finite_number({"v": v}, "v") for v in pair)
        return Input("move", (max(-2000, min(2000, round(dx))), max(-2000, min(2000, round(dy)))))
    for kind in ("scroll", "hscroll", "zoom"):
        if kind in obj:
            return Input(kind, max(-2400, min(2400, round(_finite_number(obj, kind)))))
    if "button" in obj:
        down = obj.get("down")
        if obj["button"] not in ("left", "right") or down not in (None, True, False):
            raise ProtocolError("unknown button")
        return Input("button", obj["button"], down)
    if "key" in obj:
        if not isinstance(obj["key"], str) or obj["key"] not in KEY_NAMES:
            raise ProtocolError(f"unknown key: {obj['key']!r}")
        mods = obj.get("mods", [])
        if not isinstance(mods, list) or any(m not in MODIFIERS for m in mods):
            raise ProtocolError("unknown modifier")
        return Input("key", obj["key"], mods=tuple(m for m in MODIFIERS if m in mods))
    if "text" in obj:
        text = obj["text"]
        if not isinstance(text, str) or len(text) > MAX_TEXT:
            raise ProtocolError("'text' must be a short string")
        return Input("text", text)
    return None


def _finite_number(obj: dict, key: str) -> float:
    value = obj.get(key)
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ProtocolError(f"'{key}' must be a number")
    if not math.isfinite(value):
        raise ProtocolError(f"'{key}' must be finite")
    return float(value)


def parse_packet(data: bytes) -> Sample | Command | Setting | Input | PhoneSample:
    if len(data) > MAX_PACKET_BYTES:
        raise ProtocolError("packet too large")
    try:
        obj = json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ProtocolError(f"not valid JSON: {exc}") from exc
    if not isinstance(obj, dict):
        raise ProtocolError("packet must be a JSON object")

    if "set" in obj:
        if obj["set"] not in SETTINGS:
            raise ProtocolError(f"unknown setting: {obj['set']!r}")
        return Setting(obj["set"], _finite_number(obj, "value"))

    if "cmd" in obj:
        name = obj["cmd"]
        if name not in COMMANDS:
            raise ProtocolError(f"unknown command: {name!r}")
        return Command(name)

    direct = _input(obj)
    if direct is not None:
        return direct

    sample = Sample(
        t=_finite_number(obj, "t"),
        yaw=math.degrees(_finite_number(obj, "yaw")),
        pitch=math.degrees(_finite_number(obj, "pitch")),
        roll=math.degrees(_finite_number(obj, "roll")),
    )
    return PhoneSample(sample) if obj.get("src") == "phone" else sample
