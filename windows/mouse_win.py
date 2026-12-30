"""Thin wrappers over the Windows API (ctypes, no extra packages)."""

from __future__ import annotations

import ctypes
import ctypes.wintypes
import sys

from head_mapper import LEFT

_CTRL, _SHIFT, _ALT, _WIN = 0x11, 0x10, 0x12, 0x5B
# name -> keys held together
KEYS = {
    "enter": (0x0D,), "esc": (0x1B,), "backspace": (0x08,), "tab": (0x09,), "space": (0x20,),
    "left": (0x25,), "up": (0x26,), "right": (0x27,), "down": (0x28,),
    "copy": (_CTRL, 0x43), "paste": (_CTRL, 0x56), "cut": (_CTRL, 0x58), "undo": (_CTRL, 0x5A),
    "redo": (_CTRL, 0x59), "select_all": (_CTRL, 0x41), "save": (_CTRL, 0x53),
    "find": (_CTRL, 0x46), "new_tab": (_CTRL, 0x54), "close_tab": (_CTRL, 0x57),
    "back": (_ALT, 0x25), "switch_app": (_ALT, 0x09), "desktop": (_WIN, 0x44),
    "start_menu": (_WIN,), "play_pause": (0xB3,), "volume_up": (0xAF,),
    "volume_down": (0xAE,), "mute": (0xAD,),
    # PowerPoint
    "show_start": (0x74,), "show_here": (_SHIFT, 0x74), "black_screen": (0x42,),
    "laser": (_CTRL, 0x4C),
    "delete": (0x2E,), "home": (0x24,), "end": (0x23,), "page_up": (0x21,),
    "page_down": (0x22,), "print_screen": (0x2C,), "run": (_WIN, 0x52),
    "lock": (),  # Windows ignores an injected Win+L, so it is asked directly
    "task_manager": (_CTRL, _SHIFT, 0x1B), "explorer": (_WIN, 0x45),
    "settings": (_WIN, 0x49), "snip": (_WIN, _SHIFT, 0x53), "clipboard": (_WIN, 0x56),
    "search": (_WIN, 0x53), "task_view": (_WIN, 0x09), "close_window": (_ALT, 0x73),
    "refresh": (0x74,), "maximize": (_WIN, 0x26), "minimize": (_WIN, 0x28),
    "snap_left": (_WIN, 0x25), "snap_right": (_WIN, 0x27),
    "next_desktop": (_WIN, _CTRL, 0x27), "prev_desktop": (_WIN, _CTRL, 0x25),
    **{c: (ord(c.upper()),) for c in "abcdefghijklmnopqrstuvwxyz0123456789"},
    **{f"f{n}": (0x6F + n,) for n in range(1, 13)},
}
_MODIFIER_KEYS = {"ctrl": _CTRL, "alt": _ALT, "shift": _SHIFT, "win": _WIN}
_EXTENDED = {0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2C, 0x2E, _WIN}


class _KeyboardInput(ctypes.Structure):
    _fields_ = [("vk", ctypes.wintypes.WORD), ("scan", ctypes.wintypes.WORD),
                ("flags", ctypes.wintypes.DWORD), ("time", ctypes.wintypes.DWORD),
                ("extra", ctypes.c_size_t)]


class _InputUnion(ctypes.Union):
    # the padding makes the union as large as Windows' mouse variant
    _fields_ = [("keyboard", _KeyboardInput), ("pad", ctypes.c_byte * 32)]


class _Input(ctypes.Structure):
    _fields_ = [("type", ctypes.wintypes.DWORD), ("u", _InputUnion)]

VK_F2 = 0x71
VK_F3 = 0x72
VK_F4 = 0x73
VK_F6 = 0x75
VK_F7 = 0x76
VK_F8 = 0x77
VK_F9 = 0x78

_LEFTDOWN, _LEFTUP = 0x0002, 0x0004
_RIGHTDOWN, _RIGHTUP = 0x0008, 0x0010
_KEY_DOWN_BIT = 0x8000
# GetSystemMetrics indexes for the virtual desktop spanning every monitor
_SM_XVIRTUALSCREEN, _SM_YVIRTUALSCREEN = 76, 77
_SM_CXVIRTUALSCREEN, _SM_CYVIRTUALSCREEN = 78, 79


def _user32():
    if sys.platform != "win32":
        raise OSError("mouse_win only works on Windows; use --dry-run elsewhere")
    return ctypes.windll.user32


class WindowsMouse:
    def __init__(self) -> None:
        self._u = _user32()
        # Without this, Windows display scaling (125%, 150%) shifts the cursor.
        try:
            ctypes.windll.shcore.SetProcessDpiAwareness(2)
        except (AttributeError, OSError):
            self._u.SetProcessDPIAware()

    def screen_size(self) -> tuple[int, int]:
        return self._u.GetSystemMetrics(0), self._u.GetSystemMetrics(1)

    def bounds(self) -> tuple[int, int, int, int]:
        """(left, top, right, bottom) of the whole desktop across all monitors."""
        left = self._u.GetSystemMetrics(_SM_XVIRTUALSCREEN)
        top = self._u.GetSystemMetrics(_SM_YVIRTUALSCREEN)
        width = self._u.GetSystemMetrics(_SM_CXVIRTUALSCREEN)
        height = self._u.GetSystemMetrics(_SM_CYVIRTUALSCREEN)
        return left, top, left + width - 1, top + height - 1

    def position(self) -> tuple[int, int]:
        point = ctypes.wintypes.POINT()
        self._u.GetCursorPos(ctypes.byref(point))
        return point.x, point.y

    def move(self, x: int, y: int) -> None:
        self._u.SetCursorPos(int(x), int(y))

    def scroll(self, amount: int) -> None:
        """Turn the mouse wheel; 120 is one notch, positive scrolls up."""
        self._u.mouse_event(0x0800, 0, 0, int(amount), 0)  # MOUSEEVENTF_WHEEL

    def button(self, button: str, down: bool) -> None:
        pair = (_LEFTDOWN, _LEFTUP) if button == LEFT else (_RIGHTDOWN, _RIGHTUP)
        self._u.mouse_event(pair[0] if down else pair[1], 0, 0, 0, 0)

    def hscroll(self, amount: int) -> None:
        self._u.mouse_event(0x1000, 0, 0, int(amount), 0)  # MOUSEEVENTF_HWHEEL

    def zoom(self, amount: int) -> None:
        """Ctrl + wheel, which most programs treat as pinch to zoom."""
        self._u.keybd_event(_CTRL, 0, 0, 0)
        self.scroll(amount)
        self._u.keybd_event(_CTRL, 0, 2, 0)

    def key(self, name: str, mods: tuple = ()) -> None:
        if name == "lock":
            self._u.LockWorkStation()
            return
        held = [_MODIFIER_KEYS[m] for m in mods]
        keys = held + [vk for vk in KEYS[name] if vk not in held]
        for vk in keys:
            self._u.keybd_event(vk, 0, 1 if vk in _EXTENDED else 0, 0)
        for vk in reversed(keys):
            self._u.keybd_event(vk, 0, (1 if vk in _EXTENDED else 0) | 2, 0)  # 2 = key up

    def type_text(self, text: str) -> None:
        units = text.replace("\n", "\r").encode("utf-16-le")
        for i in range(0, len(units), 2):
            code = int.from_bytes(units[i:i + 2], "little")
            for flags in (0x0004, 0x0006):  # unicode down, unicode up
                event = _Input(1, _InputUnion(keyboard=_KeyboardInput(0, code, flags, 0, 0)))
                self._u.SendInput(1, ctypes.byref(event), ctypes.sizeof(event))

    def click(self, button: str) -> None:
        down, up = (_LEFTDOWN, _LEFTUP) if button == LEFT else (_RIGHTDOWN, _RIGHTUP)
        self._u.mouse_event(down, 0, 0, 0, 0)
        self._u.mouse_event(up, 0, 0, 0, 0)


class PrintMouse:
    """Stand-in for --dry-run: prints instead of touching the real cursor."""

    def __init__(self, size: tuple[int, int] = (1920, 1080)) -> None:
        self._size = size
        self._last: tuple[int, int] = (size[0] // 2, size[1] // 2)

    def screen_size(self) -> tuple[int, int]:
        return self._size

    def bounds(self) -> tuple[int, int, int, int]:
        return 0, 0, self._size[0] - 1, self._size[1] - 1

    def position(self) -> tuple[int, int]:
        return self._last

    def move(self, x: int, y: int) -> None:
        if (x, y) != self._last:
            self._last = (x, y)
            print(f"move  {x:5d} {y:5d}")

    def scroll(self, amount: int) -> None:
        print(f"scroll {amount}")

    def click(self, button: str) -> None:
        print(f"CLICK {button}")

    def button(self, button: str, down: bool) -> None:
        print(f"BUTTON {button} {'down' if down else 'up'}")

    def hscroll(self, amount: int) -> None:
        print(f"hscroll {amount}")

    def zoom(self, amount: int) -> None:
        print(f"zoom {amount}")

    def key(self, name: str, mods: tuple = ()) -> None:
        print(f"KEY {'+'.join((*mods, name))}")

    def type_text(self, text: str) -> None:
        print(f"TYPE {len(text)} characters")


def shift_held() -> bool:
    return sys.platform == "win32" and bool(_user32().GetAsyncKeyState(0x10) & _KEY_DOWN_BIT)


class HotkeyWatcher:
    """Reports a key once per press (edge-triggered), polling GetAsyncKeyState."""

    def __init__(self, vk_codes: list[int]) -> None:
        self._u = _user32() if sys.platform == "win32" else None
        self._was_down = {vk: False for vk in vk_codes}

    def pressed(self) -> list[int]:
        if self._u is None:
            return []
        hits = []
        for vk, was_down in self._was_down.items():
            is_down = bool(self._u.GetAsyncKeyState(vk) & _KEY_DOWN_BIT)
            if is_down and not was_down:
                hits.append(vk)
            self._was_down[vk] = is_down
        return hits
