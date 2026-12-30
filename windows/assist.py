"""Click assist: steady the cursor when you are aiming at something.

Two ideas from pointing research:
- Hold on settle (like Trewin's "Steady Clicks" and the gain lowering in PointAssist and
  the Angle Mouse): once the cursor comes to rest, small head movements are ignored.
  A larger movement lets go and the cursor glides back to following the head.
- Click rewind (the "Heisenberg effect", Wolf et al., CHI 2020): the act of clicking moves
  the pointer, so click where it was resting just before the press arrived.

The head-to-screen alignment is never changed, only what is shown of it.
"""

from __future__ import annotations

from math import dist

SETTLE = 0.35  # seconds of near-stillness before the cursor is held
STILL = 0.4  # "still" means staying within this fraction of the hold radius
GLIDE = 0.65  # how much of the gap remains after each reading once let go
REWIND = 0.25  # a press is felt this long after it began
MEMORY = 0.6  # a held spot this recent is still what you were aiming at
CLICK_HOLD = 0.4  # keep still after a click, for the release of the press

Point = tuple[int, int]


class ClickAssist:
    def __init__(self) -> None:
        self.reset()

    def reset(self) -> None:
        self.anchor: Point | None = None  # set while the cursor is being held
        self._gap = (0.0, 0.0)  # shown position minus true position, after letting go
        self._raw: list[tuple[float, Point]] = []
        self._shown: list[tuple[float, Point, bool]] = []
        self._until = 0.0

    def update(self, t: float, target: Point, radius: float) -> Point:
        """The position to show, given where the head is pointing now."""
        if radius <= 0:
            self.reset()
            return target
        if self._raw and not 0.0 <= t - self._raw[-1][0] <= 0.5:
            self.reset()  # a gap in the data: start afresh
        self._raw = [(when, p) for when, p in self._raw if t - when <= SETTLE + 0.1]
        self._raw.append((t, target))

        if self.anchor is not None:
            if t < self._until or dist(target, self.anchor) <= radius:
                return self._note(t, self.anchor, True)
            self._gap = (self.anchor[0] - target[0], self.anchor[1] - target[1])
            self.anchor = None
            self._raw = [(t, target)]

        self._gap = (self._gap[0] * GLIDE, self._gap[1] * GLIDE)
        shown = (round(target[0] + self._gap[0]), round(target[1] + self._gap[1]))
        if (t - self._raw[0][0] >= SETTLE and max(map(abs, self._gap)) < 0.5  # finished gliding
                and all(dist(p, target) <= radius * STILL for _, p in self._raw)):
            self.anchor, self._gap = shown, (0.0, 0.0)
            return self._note(t, shown, True)
        return self._note(t, shown, False)

    def _note(self, t: float, shown: Point, held: bool) -> Point:
        self._shown = [entry for entry in self._shown if t - entry[0] <= 1.0]
        self._shown.append((t, shown, held))
        return shown

    def aim(self, t: float) -> Point | None:
        """Where a press arriving at time t was meant to land."""
        recent = [entry for entry in self._shown if t - entry[0] <= MEMORY]
        for _, shown, held in reversed(recent):
            if held:
                return shown
        before = [shown for when, shown, _ in recent if t - when >= REWIND]
        return before[-1] if before else None

    def clicked(self, t: float, where: Point) -> None:
        self.anchor, self._until = where, t + CLICK_HOLD
        self._gap = (0.0, 0.0)
