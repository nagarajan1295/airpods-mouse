"""Calibrated "look where you want the cursor" mode for one or more monitors.

Head angle maps to a fixed spot on the desktop, measured from the pose taken at
the last recenter. Turning past a screen edge only pins the cursor there; turn
back and it is exactly where it was, so the alignment never slips.

F3 calibrates (the cursor jumps to each spot; look at it and press F3 again),
F9 recenters after you shift in your seat, F4 switches to tilt-to-scroll.
"""

from __future__ import annotations

import json
import logging
from dataclasses import asdict, dataclass, replace
from pathlib import Path

from assist import ClickAssist
from head_mapper import LEFT, RIGHT, GestureState, RelativeConfig, RelativeState, Sample, wrap_degrees
from receiver import Receiver
from snap import nearest_clickable

log = logging.getLogger("airpods-mouse")

CALIBRATION_FILE = Path(__file__).with_name("desk_calibration.json")
EDGE = 10  # pixels in from the desktop edge for calibration targets
MIN_ANGLE = 4.0  # a calibration point closer than this to centre is a mistake
SCROLL_GAIN = 60.0  # wheel units per second, per degree past the dead zone (120 = 1 notch)
SCROLL_MAX = 3000.0
SCROLL_DELAY = 0.35  # seconds outside the buffer before scrolling starts
STEPS = ("left", "right", "top", "bottom")


@dataclass
class Calibration:
    cx: int  # where the cursor sits when the head is at its neutral pose
    cy: int
    # head angle (degrees from neutral, signed) when looking at each edge
    left: float
    right: float
    top: float
    bottom: float
    sensitivity: float = 1.0  # above 1 = less head movement needed
    scroll_speed: float = 1.0
    scroll_style: str = "tilt"  # "tilt": keeps scrolling; "follow": moves as the head moves
    scroll_level: float | None = None  # head pitch that means "don't scroll", set by F9
    scroll_buffer: float = 5.0  # degrees either side of level with no scrolling (Shift+F6/F7)
    assist: float = 30.0  # hold radius in pixels once the cursor rests; 0 = off
    snap: bool = False  # move a near miss onto the nearest button
    flick: bool = True  # quick shoulder dips click
    flick_angle: float = 14.0  # how far the head must dip, degrees
    flick_speed: float = 40.0  # how fast it must start, degrees per second


class ShoulderFlick:
    """A quick dip toward a shoulder and back is a click; slow tilts are ignored.

    Roll is positive toward the right shoulder. It is measured from a resting
    angle that slowly follows how the head is actually being held.
    """

    START, REACH, END = 6.0, 14.0, 6.0  # degrees from rest
    SPEED = 40.0  # deg/s needed to count as the start of a flick
    WINDOW = 0.8  # seconds to get there and back

    def __init__(self) -> None:
        self.rest: float | None = None
        self.last: Sample | None = None
        self.start: float | None = None  # set while a flick is in progress
        self.peak = 0.0
        self.armed = True

    def step(self, s: Sample) -> str | None:
        """Returns LEFT or RIGHT when a flick completes."""
        last, self.last = self.last, s
        if self.rest is None or last is None or not 0.0 < s.t - last.t <= 0.3:
            self.rest = s.roll if self.rest is None else self.rest
            self.start = None
            return None
        off = s.roll - self.rest
        if self.start is None:
            fast = abs(s.roll - last.roll) / (s.t - last.t) >= self.SPEED
            if self.armed and fast and abs(off) >= self.START:
                self.start, self.peak = s.t, off
            else:
                self.rest += 0.03 * off
                self.armed = self.armed or abs(off) < self.END
            return None
        if off * self.peak > 0 and abs(off) > abs(self.peak):
            self.peak = off
        if abs(off) < self.END:
            self.start = None
            if abs(self.peak) >= self.REACH:
                return RIGHT if self.peak > 0 else LEFT
        elif s.t - self.start > self.WINDOW:
            self.start, self.armed = None, False  # held too long: not a flick
        return None


def default_calibration(screen: tuple[int, int]) -> Calibration:
    """Rough guess until F3 is used: the main screen is about 50 degrees wide."""
    w, h = screen
    per_degree = w / 50.0
    return Calibration(w // 2, h // 2, left=(w // 2) / per_degree, right=-(w // 2) / per_degree,
                       top=15.0, bottom=-15.0)


def axis_position(angle: float, a_angle: float, a_px: int, b_angle: float, b_px: int,
                  centre: int, sensitivity: float) -> float:
    """Pixel for a head angle, interpolating between centre and whichever edge it leans to."""
    if angle * a_angle > 0:
        return centre + (a_px - centre) * min(1e3, angle / a_angle * sensitivity)
    return centre + (b_px - centre) * (angle / b_angle * sensitivity)


class DeskReceiver(Receiver):
    def __init__(self, *args, scroll_dead_zone: float | None = None, swap_tilt: bool = False,
                 path: Path | None = CALIBRATION_FILE) -> None:
        super().__init__(*args)
        # A relative config keeps the base class from auto-recentering on resume.
        self._relative_cfg = self._relative_cfg or RelativeConfig()
        self._path = self._airpods_path = path
        self._source = "airpods"
        self._zeros: dict[str, Sample | None] = {}
        screen = (self._mapper_cfg.screen_w, self._mapper_cfg.screen_h)
        self.cal = self._load() or default_calibration(screen)
        if scroll_dead_zone is not None:
            self.cal.scroll_buffer = scroll_dead_zone
        self._profiles: dict[str, Calibration] = {}
        self._past: tuple[bool, float] | None = None  # (upwards, since when)
        self._sample_at = float("-inf")
        self._seen: tuple[int, int] | None = None  # where the last sample left the cursor
        self._yield_until = 0.0  # the PC's own mouse has it until then
        self._yield_from: tuple[int, int] | None = None  # where the head aimed at that moment
        self._zero: Sample | None = None  # head pose that means "centre"
        self._scroll_zero = 0.0
        self._scroll_carry = 0.0
        self._scroll_t: float | None = None
        self._smooth = (0.0, 0.0)
        self._held = (0.0, 0.0)
        self._step: int | None = None  # calibration step in progress
        self._new: dict[str, float] = {}
        self._new_centre = (0, 0)
        self._step_t = 0.0  # when F3 was last pressed
        self._flick = ShoulderFlick()
        self._assist = ClickAssist()
        self._find_button = nearest_clickable
        self._swap_tilt = swap_tilt
        self._settle_until = 0.0
        self._recent: list[tuple[float, tuple[int, int]]] = []  # for undoing flick drift
        self._frozen: tuple[int, int] | None = None

    # ----- saved calibration -----

    def _load(self) -> Calibration | None:
        if self._path is None or not self._path.exists():
            return None
        try:
            return Calibration(**json.loads(self._path.read_text(encoding="utf-8")))
        except (OSError, ValueError, TypeError) as exc:
            log.warning("Ignoring unreadable calibration %s: %s", self._path, exc)
            return None

    def forget_centre(self) -> None:
        """A restarted app measures angles from a new starting point, so the next
        reading becomes the centre again."""
        self._zeros.clear()
        self._zero = self._center_roll = None
        self._seen = self._yield_from = None
        self._relative = RelativeState()

    def use_source(self, name: str) -> None:
        """AirPods and the iPhone each keep their own calibration and centre."""
        if name == self._source:
            return
        self._cancel_calibration()
        self._zeros[self._source] = self._zero
        self._source = name
        path = self._airpods_path
        if path is not None and name == "phone":
            path = path.with_name(path.stem + "_phone.json")
        self._path = path
        screen = (self._mapper_cfg.screen_w, self._mapper_cfg.screen_h)
        fallback = default_calibration(screen)
        fallback.flick = name != "phone"  # twisting the wrist shouldn't click
        previous = self._profiles.get(name)
        self._profiles["phone" if name == "airpods" else "airpods"] = self.cal
        self.cal = previous or self._load() or fallback
        self._zero = self._zeros.get(name)
        self._last_sample, self._center_roll = None, None
        self._smooth = self._held = (0.0, 0.0)
        self._frozen, self._settle_until, self._scroll_t, self._past = None, 0.0, None, None
        self._flick = ShoulderFlick()
        self._assist.reset()
        log.info("Pointing with the %s", "iPhone" if name == "phone" else "AirPods")

    def _save(self) -> None:
        if self._path is None:
            return
        try:
            self._path.write_text(json.dumps(asdict(self.cal)), encoding="utf-8")
        except OSError as exc:
            log.warning("Couldn't save calibration: %s", exc)

    # ----- keys -----

    def _cancel_calibration(self) -> None:
        """Leave an unfinished F3 run; the previous calibration stays in use."""
        if self._step is not None:
            self._step = None
            log.info("Calibration cancelled: keeping the previous one")

    def recenter(self) -> None:
        """F9: the way you're holding your head now means the calibrated centre."""
        self._seen = self._yield_from = None  # our own jump, not the desk mouse
        sample = self._last_sample
        if sample is None:
            return
        self._cancel_calibration()
        self._assist.reset()
        if self.scrolling:
            # only the scroll level changes; the cursor alignment is left alone
            self._scroll_zero = self.cal.scroll_level = sample.pitch
            self._scroll_carry = 0.0
            self._save()
            log.info("Scroll level set: no scrolling while you hold your head like this")
            return
        self._zero = sample
        self._center_roll = sample.roll
        self._smooth = self._held = (0.0, 0.0)
        self._scroll_zero = sample.pitch
        self._gestures = GestureState()
        if not self.scrolling and not self.paused:
            self._mouse.move(self.cal.cx, self.cal.cy)
        log.info("Recentered")

    def toggle_scroll(self) -> None:
        self._cancel_calibration()
        super().toggle_scroll()
        self._assist.reset()
        if self._last_sample is not None:
            # the level saved with F9, or failing that however you're looking now
            saved = self.cal.scroll_level
            self._scroll_zero = self._last_sample.pitch if saved is None else saved
        self._scroll_carry = 0.0
        self._scroll_t = None

    def toggle_head_clicks(self) -> None:
        """F2 in this mode: switch between the two ways of scrolling."""
        self.cal.scroll_style = "follow" if self.cal.scroll_style == "tilt" else "tilt"
        self._relative = RelativeState()
        self._scroll_t = None
        self._scroll_carry = 0.0
        self._save()
        log.info("Scroll style: %s", "tilt and hold" if self.cal.scroll_style == "tilt"
                 else "follow head movement (original)")

    def _handle_command(self, name: str) -> None:
        if name == "recenter":
            log.info("The phone app asked to recenter")
        super()._handle_command(name)

    def adjust_speed(self, factor: float) -> None:
        """F6/F7: scroll speed in scroll mode, otherwise cursor sensitivity."""
        if self.scrolling:
            self.cal.scroll_speed = min(10.0, max(0.1, self.cal.scroll_speed * factor))
            log.info("Scroll speed %.2fx", self.cal.scroll_speed)
        else:
            self.cal.sensitivity = min(3.0, max(0.4, self.cal.sensitivity * factor))
            log.info("Cursor sensitivity %.2fx", self.cal.sensitivity)
        self._save()

    # app setting -> (saved field, lowest, highest); switches arrive as 0 or 1
    SETTINGS = {"sensitivity": ("sensitivity", 0.4, 3.0), "scroll_speed": ("scroll_speed", 0.1, 10.0),
                "buffer": ("scroll_buffer", 1.0, 20.0), "assist": ("assist", 0.0, 80.0),
                "snap": ("snap", 0, 1), "flick": ("flick", 0, 1),
                "flick_angle": ("flick_angle", 8.0, 28.0), "flick_speed": ("flick_speed", 15.0, 90.0)}

    def apply_setting(self, name: str, value: float) -> None:
        """The sliders and switches in the app."""
        field, low, high = self.SETTINGS[name]
        value = min(high, max(low, value))
        setattr(self.cal, field, bool(value) if name in ("snap", "flick") else value)
        log.info("%s set to %s from the phone", name, getattr(self.cal, field))
        self._save()

    def status(self) -> dict:
        return {**super().status(), "calibrating": self._step is not None,
                **{name: getattr(self.cal, field) for name, (field, _, _) in self.SETTINGS.items()}}

    def _aim(self) -> tuple[int, int] | None:
        # After trackpad use the pointing history is old: click where the cursor is now.
        if self._clock() - self._sample_at > 0.5:
            self._history.clear()
            return None
        aim = None
        if self._last_sample is not None and self.cal.assist > 0 and not self.scrolling:
            aim = self._assist.aim(self._last_sample.t)
        aim = aim or super()._aim()
        if self.cal.snap:
            aim = self._find_button(*(aim or self._mouse.position())) or aim
        return aim

    def _after_click(self, aim: tuple[int, int] | None) -> None:
        self._seen = self._yield_from = None  # aiming the click moved it, not the desk mouse
        if self._last_sample is not None and not self.scrolling:
            self._assist.clicked(self._last_sample.t, aim or self._mouse.position())

    def adjust_buffer(self, degrees: float) -> None:
        """Shift+F6/F7: narrow or widen the no-scroll zone."""
        self.cal.scroll_buffer = min(20.0, max(1.0, self.cal.scroll_buffer + degrees))
        log.info("Scroll buffer %.0f degrees each way", self.cal.scroll_buffer)
        self._save()

    # ----- calibration -----

    def _target(self, step: str) -> tuple[int, int]:
        left, top, right, bottom = self._bounds
        cx, cy = self._new_centre
        # top and bottom are those of the main screen, where the centre normally is
        screen_h = self._mapper_cfg.screen_h
        return {"left": (left + EDGE, cy), "right": (right - EDGE, cy),
                "top": (cx, EDGE), "bottom": (cx, screen_h - EDGE)}[step]

    def calibrate_step(self) -> None:
        """F3: start calibrating, or record the head angle for the current spot."""
        sample = self._last_sample
        if sample is None:
            log.info("No head data yet: tap Start in the iPhone app first")
            return
        self._step_t = sample.t
        if self._step is None:
            self.scrolling = False
            self._new_centre = self._mouse.position()
            self._zero = sample
            self._new = {}
            self._step = 0
        else:
            name = STEPS[self._step]
            if name in ("left", "right"):
                angle = wrap_degrees(sample.yaw - self._zero.yaw)
            else:
                angle = sample.pitch - self._zero.pitch
            opposite = self._new.get({"right": "left", "bottom": "top"}.get(name, ""))
            if abs(angle) < MIN_ANGLE or (opposite is not None and angle * opposite > 0):
                log.info("That didn't look like the %s spot (%.0f degrees). Look at the "
                         "cursor and press F3 again.", name, angle)
                return
            self._new[name] = angle
            self._step += 1
        if self._step < len(STEPS):
            name = STEPS[self._step]
            self._mouse.move(*self._target(name))
            log.info("Look at the cursor (%s), hold still, press F3 (F9 cancels)", name)
            return
        self.cal = replace(self.cal, scroll_level=None, cx=self._new_centre[0], cy=self._new_centre[1], **self._new)
        self._step = None
        self._save()
        log.info("Calibrated: left %.0f, right %.0f, top %.0f, bottom %.0f degrees",
                 self.cal.left, self.cal.right, self.cal.top, self.cal.bottom)
        self.recenter_to(self._zero)

    def recenter_to(self, zero: Sample) -> None:
        self._zero = zero
        self._smooth = self._held = (0.0, 0.0)

    # ----- head samples -----

    def _scroll_sample(self, sample: Sample) -> None:
        if self.cal.scroll_style == "follow":
            self.scroll_speed = self.cal.scroll_speed
            super()._scroll_sample(sample)
            return
        last, self._scroll_t = self._scroll_t, sample.t
        if last is None or not 0.0 < sample.t - last <= 0.3 or self.paused:
            return
        tilt = sample.pitch - self._scroll_zero
        past = abs(tilt) - self.cal.scroll_buffer
        if past <= 0:
            self._scroll_carry = 0.0
            self._past = None
            return
        if self._past is None or self._past[0] != (tilt > 0):
            self._past = (tilt > 0, sample.t)
        if sample.t - self._past[1] < SCROLL_DELAY:
            return  # a quick glance, so far
        rate = min(SCROLL_MAX, past * SCROLL_GAIN * self.cal.scroll_speed)
        self._scroll_carry += (rate if tilt > 0 else -rate) * (sample.t - last)
        amount = int(self._scroll_carry)
        if amount:
            self._scroll_carry -= amount
            self._mouse.scroll(amount)  # head up -> page up

    def _cursor_for(self, sample: Sample) -> tuple[int, int]:
        raw = (wrap_degrees(sample.yaw - self._zero.yaw), sample.pitch - self._zero.pitch)
        # smooth a lot when nearly still (less jitter), little when turning (less lag)
        moved = max(abs(raw[0] - self._smooth[0]), abs(raw[1] - self._smooth[1]))
        a = min(0.85, 0.2 + moved * 0.2)
        self._smooth = tuple(s + a * (r - s) for s, r in zip(self._smooth, raw))
        self._held = tuple(h if abs(s - h) <= 0.25 else s - (0.25 if s > h else -0.25)
                           for h, s in zip(self._held, self._smooth))
        c = self.cal
        left, top, right, bottom = self._bounds
        x = axis_position(self._held[0], c.left, left, c.right, right, c.cx, c.sensitivity)
        y = axis_position(self._held[1], c.top, top, c.bottom, self._mapper_cfg.screen_h - 1,
                          c.cy, c.sensitivity)
        return (round(max(left, min(right, x))), round(max(top, min(bottom, y))))

    def _handle_sample(self, sample: Sample) -> None:
        if not (self.scrolling or self._step is not None) and self._mouse_has_it(sample):
            return
        self._drive(sample)
        self._seen = self._mouse.position()

    def _mouse_has_it(self, sample: Sample) -> bool:
        """The PC's own mouse wins: stay out of its way until it rests and the head moves."""
        cursor = self._mouse.position()
        moved = self._seen is not None and (abs(cursor[0] - self._seen[0]) > 6
                                            or abs(cursor[1] - self._seen[1]) > 6)
        self._seen = cursor
        if not moved and self._yield_from is None:
            return False
        self._sample_at = self._clock()
        self._last_sample = sample
        aim = self._cursor_for(sample)
        if moved:
            if self._yield_from is None:
                log.info("Cursor moved by the PC mouse or trackpad: head pointing waits")
            self._yield_until, self._yield_from = self._clock() + 0.6, aim
            self._assist.reset()
            self._history.clear()
            self._recent = []
            return True
        if self._clock() < self._yield_until or (abs(aim[0] - self._yield_from[0]) < 30
                                                 and abs(aim[1] - self._yield_from[1]) < 30):
            return True
        self._yield_from = None
        log.info("Head pointing resumed")
        return False

    def _drive(self, sample: Sample) -> None:
        self._last_sample = sample
        self._sample_at = self._clock()
        if self._center_roll is None:
            self._center_roll = sample.roll
        if self._zero is None:
            self._zero = sample
        if self._step is not None:
            if sample.t - self._step_t <= 30.0:
                return  # calibrating: the cursor is the target, don't move it
            self._cancel_calibration()
        button = None
        if self.cal.flick:
            self._flick.REACH, self._flick.SPEED = self.cal.flick_angle, self.cal.flick_speed
            button = self._flick.step(sample)
        else:
            self._flick = ShoulderFlick()
        if self._flick.start is not None:
            if self._frozen is None:
                # go back to where the cursor was just before the head started to dip
                before = [p for t, p in self._recent if sample.t - t >= 0.2]
                self._frozen = before[-1] if before else self._mouse.position()
                if not self.scrolling and not self.paused:
                    self._mouse.move(*self._frozen)
            return
        if self._frozen is not None:
            where, self._frozen = self._frozen, None
            self._settle_until = sample.t + 0.25
            self._scroll_t = None
            self._relative = RelativeState()
            if button is not None and not self.paused:
                if self._swap_tilt:
                    button = LEFT if button == RIGHT else RIGHT
                if self.cal.snap:
                    where = self._find_button(*where) or where
                if not self.scrolling:
                    self._mouse.move(*where)
                    self._assist.clicked(sample.t, where)
                self._mouse.click(button)
                self.on_click(button)
                log.info("%s click (shoulder flick)", button)
        if sample.t < self._settle_until:
            return
        if self.scrolling:
            self._scroll_sample(sample)
            return
        target = self._cursor_for(sample)
        if self.paused:
            return
        target = self._assist.update(sample.t, target, self.cal.assist)
        if target != self._mouse.position():
            self._mouse.move(*target)
        self._remember_cursor()
        self._recent = [(t, p) for t, p in self._recent if sample.t - t < 1.0]
        self._recent.append((sample.t, target))
        if self._clicks_enabled:
            self._head_gesture_click(sample, target)
