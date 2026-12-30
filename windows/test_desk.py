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
    head.rx.cal.scroll_buffer = 2.5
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


def flick(head, roll, ramp=4, hold=2):
    path = [roll * i / ramp for i in range(1, ramp + 1)] + [roll] * hold
    path += [roll * (ramp - i) / ramp for i in range(1, ramp + 1)]
    for r in path + [0.0] * 10:
        head.t += 0.04
        head.rx.handle(Sample(head.t, 2.0 if r else 0.0, 0.0, r))


def clicking():
    head = calibrated()
    head.mouse.clicks = []
    head.mouse.click = head.mouse.clicks.append
    head.look()
    return head


def test_quick_shoulder_flicks_click_without_moving():
    head = clicking()
    before = head.mouse.pos
    flick(head, 22)
    flick(head, -22)
    assert head.mouse.clicks == ["right", "left"]
    assert close(head.mouse.pos, before)


def test_slow_held_or_small_tilts_do_not_click():
    head = clicking()
    flick(head, 22, ramp=30)  # slow
    head.look(seconds=2)
    flick(head, 22, hold=40)  # held
    head.look(seconds=3)
    flick(head, 9)  # small
    assert head.mouse.clicks == []


def test_follow_scroll_style_stops_when_head_stops():
    head = Head()
    head.look()
    head.rx.toggle_head_clicks()
    head.rx.toggle_scroll()
    head.look()
    for i in range(1, 15):
        head.look(pitch=i, seconds=0.04)
    assert sum(head.mouse.wheel) > 0
    head.look(pitch=14)
    head.mouse.wheel.clear()
    head.look(pitch=14)
    assert head.mouse.wheel == []


def test_an_unfinished_calibration_never_leaves_the_cursor_stuck():
    for leave in ("f9", "timeout"):
        head = calibrated()
        head.look()
        head.rx.calibrate_step()
        stuck = head.look(20, 0)
        if leave == "f9":
            head.look()
            head.rx.recenter()
        else:
            head.look(seconds=31)
        assert head.rx._step is None
        assert head.look(20, 0) != stuck


def test_recenter_while_scrolling_sets_only_the_scroll_level():
    head = calibrated()
    before = head.look(10, 3)
    head.look()
    head.rx.toggle_scroll()
    head.look(pitch=8)
    head.rx.recenter()
    head.mouse.wheel.clear()
    head.look(pitch=8)
    assert head.mouse.wheel == []
    head.look(pitch=16)
    assert sum(head.mouse.wheel) > 0
    head.look()
    head.rx.toggle_scroll()
    assert close(head.look(10, 3), before)


def test_scroll_level_set_with_f9_is_saved_and_reused(tmp_path):
    path = tmp_path / "cal.json"

    def start():
        head = Head()
        head.rx = DeskReceiver(head.mouse, MapperConfig(1920, 1080), GestureConfig(), False,
                               path=path)
        return head

    head = start()
    head.look()
    head.rx.toggle_scroll()
    head.look(pitch=7)
    head.rx.recenter()
    again = start()  # a restart
    again.look(pitch=15)
    again.rx.toggle_scroll()  # F4 while looking somewhere else
    again.mouse.wheel.clear()
    again.look(pitch=7)
    assert again.mouse.wheel == []


def test_quick_glances_do_not_scroll_and_the_buffer_can_be_widened():
    head = Head()
    head.look()
    head.rx.toggle_scroll()
    head.look(pitch=4)  # inside the buffer
    head.look(pitch=12, seconds=0.3)  # a glance
    head.look()
    assert head.mouse.wheel == []
    head.look(pitch=8)
    assert sum(head.mouse.wheel) > 0
    for _ in range(5):
        head.rx.adjust_buffer(1.0)
    head.mouse.wheel.clear()
    head.look(pitch=8)
    assert head.mouse.wheel == []


def test_pings_are_answered_without_connecting():
    import json
    import socket
    import threading

    import receiver as receiver_module

    server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    server.bind(("127.0.0.1", 0))
    server.settimeout(0.05)
    head = Head()
    thread = threading.Thread(target=receiver_module.run, args=(server, head.rx, None, 1.0))
    thread.start()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as phone:
        phone.settimeout(1)
        phone.sendto(receiver_module.PING, server.getsockname())
        assert json.loads(phone.recv(1024))["pong"] == socket.gethostname()
    thread.join()
    server.close()
    assert head.rx._last_sample is None


def test_only_the_paired_phone_is_answered(tmp_path):
    import receiver as receiver_module

    head, path = Head(), tmp_path / "paired.json"
    mine = b'{"cmd":"ping","key":"0123456789abcdef-mine"}'
    other = b'{"cmd":"ping","key":"0123456789abcdef-them"}'
    assert receiver_module.answer_ping(mine, head.rx, path)["buffer"] == 5.0
    assert "pong" not in receiver_module.answer_ping(other, head.rx, path)
    assert "refused" in receiver_module.answer_ping(receiver_module.PING, head.rx, path)
    assert receiver_module.answer_ping(mine, head.rx, path) is not None


def test_phone_buttons_and_sliders():
    from protocol import parse_packet

    head = Head()
    head.look()
    head.rx.handle(parse_packet(b'{"cmd":"toggle_scroll"}'))
    head.rx.handle(parse_packet(b'{"set":"scroll_speed","value":99}'))
    head.rx.handle(parse_packet(b'{"set":"buffer","value":8}'))
    assert head.rx.scrolling and head.rx.cal.scroll_speed == 10.0
    assert head.rx.cal.scroll_buffer == 8


def test_swipes_change_the_setting_for_the_current_mode():
    from protocol import parse_packet

    head = Head()
    head.look()
    head.rx.handle(parse_packet(b'{"cmd":"faster"}'))
    assert head.rx.cal.sensitivity == 1.25 and head.rx.cal.scroll_speed == 1.0
    head.rx.handle(parse_packet(b'{"cmd":"toggle_scroll"}'))
    head.rx.handle(parse_packet(b'{"cmd":"slower"}'))
    head.rx.handle(parse_packet(b'{"cmd":"wider"}'))
    assert head.rx.cal.scroll_speed == 0.8 and head.rx.cal.scroll_buffer == 6


def test_cursor_holds_still_once_it_rests_and_lets_go_for_a_real_movement():
    from assist import ClickAssist

    assist, t = ClickAssist(), 0.0
    for _ in range(20):
        t += 0.04
        assert assist.update(t, (500, 500), 30) == (500, 500)
    assert assist.update(t + 0.04, (520, 510), 30) == (500, 500)  # a wobble
    moved = assist.update(t + 0.08, (700, 500), 30)
    assert 500 < moved[0] < 700  # glides rather than jumps
    for i in range(20):
        moved = assist.update(t + 0.12 + i * 0.04, (700, 500), 30)
    assert moved == (700, 500)


def test_press_lands_where_the_cursor_rested_before_the_nudge():
    from assist import ClickAssist

    assist, t = ClickAssist(), 0.0
    for _ in range(20):
        t += 0.04
        assist.update(t, (500, 500), 30)
    for _ in range(6):  # squeezing the stem drags the head away
        t += 0.04
        assist.update(t, (600, 540), 30)
    assert assist.aim(t) == (500, 500)
    assert assist.aim(t + 2) is None


def test_near_miss_moves_to_the_button_but_a_button_is_left_alone():
    from types import SimpleNamespace as NS

    from snap import nearest_clickable

    def probe(x, y):
        close = x >= 100
        return NS(CurrentControlType=50000 if close else 50033,
                  CurrentBoundingRectangle=NS(left=100, top=0, right=146, bottom=30))

    assert nearest_clickable(90, 15, probe) == (123, 15)
    assert nearest_clickable(110, 15, probe) is None
    assert nearest_clickable(20, 15, probe) is None


def test_flicks_can_be_switched_off_and_settings_are_reported():
    head = Head()
    head.look()
    head.rx.apply_setting("flick", 0)
    head.rx.apply_setting("flick_angle", 99)
    status = head.rx.status()
    assert status["flick"] is False and status["flick_angle"] == 28.0 and status["assist"] == 30.0


def test_phone_keeps_its_own_calibration_and_centre():
    from protocol import PhoneSample, parse_packet

    head = Head()
    head.look()
    airpods = head.rx.cal
    message = parse_packet(b'{"t":1,"yaw":0.5,"pitch":0,"roll":0,"src":"phone"}')
    assert isinstance(message, PhoneSample)
    head.rx.handle(message)
    assert head.rx.cal is not airpods and head.rx.cal.flick is False
    head.rx.apply_setting("sensitivity", 2.0)
    head.look()  # back on the AirPods
    assert head.rx.cal is airpods and airpods.sensitivity == 1.0
    head.rx.handle(message)
    assert head.rx.cal.sensitivity == 2.0


def test_every_key_is_mapped_and_bad_input_is_refused():
    import pytest

    from mouse_win import KEYS
    from protocol import KEY_NAMES, Input, ProtocolError, parse_packet

    assert set(KEYS) == KEY_NAMES
    assert parse_packet(b'{"move":[3.4,-2]}') == Input("move", (3, -2))
    for bad in (b'{"key":"format"}', b'{"move":[1]}', b'{"button":"middle"}', b'{"text":5}'):
        with pytest.raises(ProtocolError):
            parse_packet(bad)


def test_modifiers_and_extra_wheel_messages():
    import pytest

    from protocol import Input, ProtocolError, parse_packet

    assert parse_packet(b'{"key":"r","mods":["win","ctrl"]}') == Input("key", "r",
                                                                      mods=("ctrl", "win"))
    assert parse_packet(b'{"zoom":9999}') == Input("zoom", 2400)
    assert parse_packet(b'{"hscroll":-30}') == Input("hscroll", -30)
    with pytest.raises(ProtocolError):
        parse_packet(b'{"key":"a","mods":["hyper"]}')


def test_click_after_trackpad_use_stays_where_the_cursor_is():
    head = Head()
    now = [100.0]
    head.rx._clock = lambda: now[0]
    head.look()
    now[0] += 3
    head.mouse.move(100, 200)  # moved by the trackpad
    assert head.rx._aim() is None


def test_the_pc_mouse_wins_until_it_rests_and_the_head_moves():
    head = calibrated()
    head.rx._clock = lambda: head.t
    head.look(0, 0)
    head.mouse.move(100, 100)  # the desk mouse
    assert head.look(0, 0, seconds=3) == (100, 100)
    assert close(head.look(-30, 0, seconds=2), (1919, 540))


def test_an_aimed_click_does_not_look_like_the_pc_mouse():
    head = calibrated()
    head.look(0, 0)
    head.mouse.move(100, 100)
    head.rx._after_click((100, 100))
    assert close(head.look(0, 0, seconds=1), (960, 540))  # after the click's short hold


def test_a_restarted_app_is_centred_again():
    head = calibrated()
    head.look(0, 0)
    head.rx.forget_centre()
    assert close(head.look(90, 5), (960, 540))  # new starting angle
