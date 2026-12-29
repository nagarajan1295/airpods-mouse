"""Calibration and tilt-to-scroll, with simulated head motion."""

from desk import DeskReceiver
from head_mapper import GestureConfig, MapperConfig, Sample


class Mouse:
    def __init__(self):
        self.pos, self.wheel = (960, 540), []

    def screen_size(self):
        return 1920, 1080

    def bounds(self):
        return -1366, 0, 1919, 1079

    def position(self):
        return self.pos

    def move(self, x, y):
        self.pos = (x, y)

    def scroll(self, amount):
        self.wheel.append(amount)

    def click(self, button):
        pass


class Head:
    def __init__(self):
        self.mouse, self.t = Mouse(), 0.0
        self.rx = DeskReceiver(self.mouse, MapperConfig(1920, 1080), GestureConfig(), False,
                               path=None)

    def look(self, yaw=0.0, pitch=0.0, seconds=1.0):
        for _ in range(int(seconds * 25)):
            self.t += 0.04
            self.rx.handle(Sample(self.t, yaw, pitch, 0.0))
        return self.mouse.pos


def calibrated():
    head = Head()
    head.look()
    head.rx.calibrate_step()
    for yaw, pitch in ((50, 0), (-30, 0), (0, 14), (0, -18)):
        head.look(yaw, pitch)
        head.rx.calibrate_step()
    return head


def close(a, b):
    return abs(a[0] - b[0]) <= 25 and abs(a[1] - b[1]) <= 25


def test_calibrated_angles_reach_each_edge():
    head = calibrated()
    assert close(head.look(), (960, 540))
    assert close(head.look(50, 0), (-1356, 540))
    assert close(head.look(-30, 0), (1909, 540))
    assert close(head.look(0, 14), (960, 10))
    assert close(head.look(0, -18), (960, 1070))


def test_turning_past_an_edge_does_not_shift_alignment():
    head = calibrated()
    before = head.look(-10, 3)
    head.look(-70, 40)
    assert close(head.look(-10, 3), before)


def test_recenter_keeps_the_edges():
    head = calibrated()
    head.look(8, -4)
    head.rx.recenter()
    assert close(head.mouse.pos, (960, 540))
    assert close(head.look(58, -4), (-1356, 540))


def test_wrong_direction_is_rejected():
    head = Head()
    head.look()
    head.rx.calibrate_step()
    head.look(40, 0)
    head.rx.calibrate_step()
    head.look(35, 0)  # "right" measured on the left side
    head.rx.calibrate_step()
    assert head.rx._step == 1


def test_scroll_runs_while_tilted_and_stops_when_level():
    head = Head()
    head.look(pitch=-6)
    head.rx.toggle_scroll()  # level is wherever the head is now
    head.look(pitch=-5)
    assert head.mouse.wheel == []
    head.look(pitch=-1, seconds=2)
    gentle = sum(head.mouse.wheel)
    head.mouse.wheel.clear()
    head.look(pitch=4, seconds=2)
    steep = sum(head.mouse.wheel)
    assert 0 < gentle < steep
    head.mouse.wheel.clear()
    head.look(pitch=-12, seconds=1)
    assert sum(head.mouse.wheel) < 0
    head.mouse.wheel.clear()
    head.look(pitch=-6)
    assert head.mouse.wheel == []
