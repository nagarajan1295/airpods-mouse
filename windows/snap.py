"""Move a click that just missed onto the nearest button (Windows UI Automation).

Only used when the spot itself isn't clickable, and only within a small radius,
much like the "bubble cursor" but applied at the moment of the click.
"""

from __future__ import annotations

import ctypes.wintypes
import logging
import time

log = logging.getLogger("airpods-mouse")

# UI Automation control types: button, checkbox, combo box, link, list item,
# menu item, radio button, tab, tree item, split button
CLICKABLE = {50000, 50002, 50003, 50005, 50007, 50011, 50013, 50019, 50024, 50031}
EDIT = 50004  # text boxes are left alone too
RINGS = (8, 16, 24, 32)  # pixels
BUDGET = 0.25  # seconds; a slow application just gets a normal click

_uia = None


def _element(x: int, y: int):
    global _uia
    if _uia is None:
        import comtypes.client
        comtypes.client.GetModule("UIAutomationCore.dll")
        from comtypes.gen import UIAutomationClient as api
        _uia = comtypes.client.CreateObject(api.CUIAutomation, interface=api.IUIAutomation)
    return _uia.ElementFromPoint(ctypes.wintypes.POINT(x, y))


def nearest_clickable(x: int, y: int, probe=None) -> tuple[int, int] | None:
    """A better point to click, or None to click where the cursor is."""
    probe = probe or (lambda px, py: _element(px, py))
    try:
        if probe(x, y).CurrentControlType in CLICKABLE | {EDIT}:
            return None
        deadline = time.monotonic() + BUDGET  # after the first call, which loads Windows parts
        for r in RINGS:
            d = round(r * 0.7)
            for dx, dy in ((r, 0), (-r, 0), (0, -r), (0, r), (d, -d), (-d, -d), (d, d), (-d, d)):
                if time.monotonic() > deadline:
                    return None
                element = probe(x + dx, y + dy)
                if element.CurrentControlType in CLICKABLE:
                    box = element.CurrentBoundingRectangle
                    if box.right - box.left <= 80 and box.bottom - box.top <= 80:
                        return (box.left + box.right) // 2, (box.top + box.bottom) // 2
                    return x + dx, y + dy
    except Exception as exc:  # COM errors come in many types; never lose the click
        log.warning("Couldn't look for a nearby button: %s", exc)
    return None
