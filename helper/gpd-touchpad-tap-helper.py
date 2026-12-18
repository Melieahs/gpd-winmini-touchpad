#!/usr/bin/python3
"""Standalone tap-to-click helper for the GPD Win Mini touchpad.

The touchpad stays owned by the kernel hid-multitouch driver. This helper only
reads the touchpad evdev node while gamescope is running and injects mouse
button events through uinput. It does not run (and does not create a uinput
device) in desktop mode.
"""

import glob
import logging
import os
import select
import signal
import time

from evdev import InputDevice, UInput, ecodes

CLICK_DELAY = 0.150
# Keep the first tap click held long enough that a quick second touch can turn
# it into a drag without releasing and re-pressing (which would look like a
# completed double-click before the drag starts).
RELEASE_DELAY = 0.180
# Time window after a tap lift in which a second touch starts a held drag.
DOUBLE_TAP_DELAY = 0.350
# Maximum duration of a clean two-finger tap for right click.
TWO_FINGER_TAP_DELAY = 0.250
RIGHT_RELEASE_DELAY = 0.050
# Same raw-distance limit as InputPlumber's GPD Win Mini driver, scaled to the
# actual axis range reported by the kernel device.
TAP_DISTANCE_NORM = 100.0 / 2559.0
SCAN_INTERVAL = 0.5
GAMESCOPE_CHECK_INTERVAL = 0.25
EVENT_POLL_TIMEOUT = 0.02

log = logging.getLogger("gpd-touchpad-tap-helper")
_running = True


def _handle_signal(signum, frame):
    global _running
    _running = False


def gamescope_running() -> bool:
    for cmdline_path in glob.glob("/proc/[0-9]*/cmdline"):
        try:
            with open(cmdline_path, "rb") as f:
                data = f.read()
        except OSError:
            continue
        if not data:
            continue
        argv0 = data.split(b"\0", 1)[0].decode(errors="ignore")
        if os.path.basename(argv0) in ("gamescope", "gamescope-wl"):
            return True
    return False


def find_touchpad_evdev():
    for name_path in glob.glob("/sys/class/input/event*/device/name"):
        try:
            with open(name_path, "r", encoding="utf-8") as f:
                name = f.read().strip()
        except OSError:
            continue
        if "HTIX5288" in name and "Touchpad" in name:
            event_dir = os.path.basename(os.path.dirname(os.path.dirname(name_path)))
            return os.path.join("/dev/input", event_dir), name
    return None, None


class TapHelper:
    def __init__(self, dev_path: str):
        self.dev_path = dev_path
        self.dev = None
        self.ui = None

        self.current_slot = 0
        self.slots = {}
        self.prev_count = 0

        self.touch_active = False
        self.single_finger = True
        self.suppress = False
        self.start_time = 0.0
        self.start_pos = None
        self.last_pos = None
        self.max_fingers = 0
        self.two_start_time = None
        self.two_start_pos = None
        self.two_last_pos = None
        self.two_moved = False

        self.click_held = False
        self.click_button = None
        self.drag_active = False
        self.release_deadline = None
        self.last_tap_lift_time = None

        self.tap_distance = TAP_DISTANCE_NORM
        self.x_scale = 1.0
        self.y_scale = 1.0

    def open(self):
        self.dev = InputDevice(self.dev_path)
        self.slots = {}
        self.current_slot = 0
        self.prev_count = 0
        self.touch_active = False
        self.single_finger = True
        self.suppress = False
        self.start_pos = None
        self.last_pos = None
        self.max_fingers = 0
        self.two_start_time = None
        self.two_start_pos = None
        self.two_last_pos = None
        self.two_moved = False
        self.click_held = False
        self.click_button = None
        self.drag_active = False
        self.release_deadline = None
        self.last_tap_lift_time = None

        x_info = None
        y_info = None
        for code in (ecodes.ABS_MT_POSITION_X, ecodes.ABS_X):
            try:
                x_info = self.dev.absinfo(code)
                break
            except Exception:
                pass
        for code in (ecodes.ABS_MT_POSITION_Y, ecodes.ABS_Y):
            try:
                y_info = self.dev.absinfo(code)
                break
            except Exception:
                pass
        if x_info is not None and x_info.max > x_info.min:
            self.x_scale = (x_info.max - x_info.min) / 2559.0
        if y_info is not None and y_info.max > y_info.min:
            self.y_scale = (y_info.max - y_info.min) / 1535.0

        events = {
            ecodes.EV_KEY: [ecodes.BTN_LEFT, ecodes.BTN_RIGHT],
            ecodes.EV_REL: [ecodes.REL_X, ecodes.REL_Y],
        }
        self.ui = UInput(
            events,
            name="GPD Win Mini Tap Helper",
            vendor=0x093A,
            product=0x0255,
            version=1,
            input_props=[ecodes.INPUT_PROP_POINTER],
        )
        log.info("Opened %s (%s), created uinput device", self.dev_path, self.dev.name)

    def close(self):
        if self.ui is not None:
            try:
                if self.click_held:
                    self.ui.write(ecodes.EV_KEY, self.click_button or ecodes.BTN_LEFT, 0)
                    self.ui.syn()
            except OSError:
                pass
            try:
                self.ui.close()
            except OSError:
                pass
            self.ui = None
        if self.dev is not None:
            try:
                self.dev.close()
            except OSError:
                pass
            self.dev = None
        self.click_held = False
        self.click_button = None
        self.release_deadline = None
        self.last_tap_lift_time = None
        log.info("Closed touchpad device and uinput device")

    def _press(self, button: int = ecodes.BTN_LEFT, reason: str = ""):
        if self.ui is None or self.click_held:
            return
        self.ui.write(ecodes.EV_KEY, button, 1)
        self.ui.syn()
        self.click_held = True
        self.click_button = button
        self.release_deadline = None
        log.info("BTN_%s press (%s)", "RIGHT" if button == ecodes.BTN_RIGHT else "LEFT", reason)

    def _release(self, now: float, reason: str = ""):
        if self.ui is not None and self.click_held:
            button = self.click_button or ecodes.BTN_LEFT
            self.ui.write(ecodes.EV_KEY, button, 0)
            self.ui.syn()
            log.info("BTN_%s release (%s)", "RIGHT" if button == ecodes.BTN_RIGHT else "LEFT", reason)
        self.click_held = False
        self.click_button = None
        self.release_deadline = None
        self.drag_active = False

    def _active_slots(self):
        return [(slot, state) for slot, state in sorted(self.slots.items()) if state.get("active")]

    def _position(self, slot_state):
        x = slot_state.get("x")
        y = slot_state.get("y")
        if x is None or y is None:
            return None
        return (x, y)

    def _within_tap_distance(self, pos):
        return self._within_distance(self.start_pos, pos)

    def _within_distance(self, start_pos, pos):
        if start_pos is None or pos is None:
            return False
        dx = (pos[0] - start_pos[0]) / self.x_scale
        dy = (pos[1] - start_pos[1]) / self.y_scale
        limit = TAP_DISTANCE_NORM * 2559.0
        return dx * dx + dy * dy <= limit * limit

    def _centroid(self, active):
        positions = [self._position(state) for _, state in active]
        positions = [p for p in positions if p is not None]
        if not positions:
            return None
        x = sum(p[0] for p in positions) / len(positions)
        y = sum(p[1] for p in positions) / len(positions)
        return (x, y)

    def _reset_touch_sequence(self):
        self.touch_active = False
        self.single_finger = True
        self.suppress = False
        self.start_pos = None
        self.last_pos = None
        self.max_fingers = 0
        self.two_start_time = None
        self.two_start_pos = None
        self.two_last_pos = None
        self.two_moved = False

    def handle_event(self, ev):
        now = time.monotonic()

        if ev.type == ecodes.EV_ABS:
            if ev.code == ecodes.ABS_MT_SLOT:
                self.current_slot = ev.value
            elif ev.code == ecodes.ABS_MT_TRACKING_ID:
                slot = self.slots.setdefault(self.current_slot, {"active": False, "x": None, "y": None})
                slot["active"] = ev.value >= 0
            elif ev.code == ecodes.ABS_MT_POSITION_X:
                slot = self.slots.setdefault(self.current_slot, {"active": False, "x": None, "y": None})
                slot["x"] = ev.value
            elif ev.code == ecodes.ABS_MT_POSITION_Y:
                slot = self.slots.setdefault(self.current_slot, {"active": False, "x": None, "y": None})
                slot["y"] = ev.value
            elif ev.code == ecodes.ABS_X:
                slot = self.slots.setdefault(0, {"active": False, "x": None, "y": None})
                slot["x"] = ev.value
            elif ev.code == ecodes.ABS_Y:
                slot = self.slots.setdefault(0, {"active": False, "x": None, "y": None})
                slot["y"] = ev.value
            return

        if ev.type == ecodes.EV_SYN and ev.code == ecodes.SYN_REPORT:
            self._process_frame(now)

    def _process_frame(self, now: float):
        active = self._active_slots()
        count = len(active)

        if self.prev_count == 0 and count > 0:
            self.touch_active = True
            self.single_finger = count == 1
            self.start_time = now
            self.start_pos = self._position(active[0][1]) if count == 1 else None
            self.last_pos = self.start_pos
            self.max_fingers = count
            self.two_start_time = None
            self.two_start_pos = None
            self.two_last_pos = None
            self.two_moved = False
            if count == 2:
                pos = self._centroid(active)
                self.two_start_time = now
                self.two_start_pos = pos
                self.two_last_pos = pos
            self.drag_active = False
            delta_tap = None if self.last_tap_lift_time is None else round(now - self.last_tap_lift_time, 3)
            log.info("touch start count=%d click_held=%s delta_tap=%s", count, self.click_held, delta_tap)
            if count == 1 and not self.suppress:
                if self.click_held and self.click_button == ecodes.BTN_LEFT:
                    # Second touch began while the tap click was still held:
                    # keep the button down for a drag.
                    self.release_deadline = None
                    self.drag_active = True
                    self.last_tap_lift_time = None
                    log.info("drag start (continued held click)")
                else:
                    if self.click_held:
                        self._release(now, "new touch during pending click")
                    if (self.last_tap_lift_time is not None
                            and now - self.last_tap_lift_time <= DOUBLE_TAP_DELAY):
                        self._press(ecodes.BTN_LEFT, "double-tap down")
                        self.drag_active = True
                        self.last_tap_lift_time = None
                        log.info("drag start (double-tap down)")
            elif count > 1 and self.click_held:
                self._release(now, "multi-finger start")

        elif self.prev_count > 0 and count > 0:
            if count > self.max_fingers:
                self.max_fingers = count
            if count == 2:
                pos = self._centroid(active)
                if self.two_start_time is None:
                    self.two_start_time = now
                    self.two_start_pos = pos
                    self.two_last_pos = pos
                elif pos is not None:
                    self.two_last_pos = pos
                    if not self._within_distance(self.two_start_pos, pos):
                        self.two_moved = True
            if count > 1:
                if not self.suppress:
                    log.info("multi-finger touch -> suppress")
                self.single_finger = False
                self.suppress = True
                self.last_tap_lift_time = None
                if self.click_held:
                    self._release(now, "multi-finger")
            elif count == 1:
                pos = self._position(active[0][1])
                if pos is not None:
                    self.last_pos = pos
                    if self.start_pos is None:
                        self.start_pos = pos

        elif self.prev_count > 0 and count == 0:
            self._on_lift(now)

        self.prev_count = count

    def _on_lift(self, now: float):
        duration = now - self.start_time
        two_tap = (
            self.max_fingers == 2
            and self.two_start_time is not None
            and not self.two_moved
            and duration <= TWO_FINGER_TAP_DELAY
        )
        log.info(
            "lift dur=%.3f single=%s suppress=%s drag=%s click_held=%s max_fingers=%d two_tap=%s",
            duration, self.single_finger, self.suppress, self.drag_active,
            self.click_held, self.max_fingers, two_tap,
        )
        if self.suppress:
            if self.click_held:
                self._release(now, "suppress lift")
            elif two_tap:
                self._press(ecodes.BTN_RIGHT, "two-finger tap lift")
                self.release_deadline = now + RIGHT_RELEASE_DELAY
            self._reset_touch_sequence()
            return

        if self.drag_active:
            # A drag is released as soon as the finger lifts.
            self._release(now, "drag lift")
        elif two_tap:
            if self.click_held:
                self._release(now, "re-tap")
            self._press(ecodes.BTN_RIGHT, "two-finger tap lift")
            self.release_deadline = now + RIGHT_RELEASE_DELAY
        elif (self.single_finger and self.touch_active
              and duration <= CLICK_DELAY
              and self._within_tap_distance(self.last_pos)):
            if self.click_held:
                self._release(now, "re-tap")
            self._press(ecodes.BTN_LEFT, "tap lift")
            self.last_tap_lift_time = now
            self.release_deadline = now + RELEASE_DELAY
        elif self.click_held:
            self.release_deadline = now + RELEASE_DELAY

        self._reset_touch_sequence()

    def tick(self, now: float):
        if (self.release_deadline is not None
                and not self.touch_active
                and now >= self.release_deadline):
            self._release(now, "click release timeout")


def main():
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(name)s %(levelname)s: %(message)s",
    )
    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    helper = None
    log.info("Starting standalone touchpad tap helper")

    try:
        while _running:
            gs = gamescope_running()

            if gs and helper is None:
                dev_path, dev_name = find_touchpad_evdev()
                if not dev_path:
                    log.warning("Touchpad evdev node not found; retrying")
                    time.sleep(SCAN_INTERVAL)
                    continue
                try:
                    helper = TapHelper(dev_path)
                    helper.open()
                    log.info("Game mode active; handling %s", dev_name)
                except Exception as exc:
                    log.exception("Failed to open touchpad/uinput: %s", exc)
                    if helper is not None:
                        helper.close()
                    helper = None
                    time.sleep(SCAN_INTERVAL)
                    continue

            elif not gs and helper is not None:
                helper.close()
                helper = None
                log.info("Desktop mode active; helper idle")

            if helper is None:
                time.sleep(SCAN_INTERVAL)
                continue

            try:
                last_gs_check = time.monotonic()
                while _running:
                    now = time.monotonic()
                    if now - last_gs_check >= GAMESCOPE_CHECK_INTERVAL:
                        last_gs_check = now
                        if not gamescope_running():
                            break

                    ready, _, _ = select.select([helper.dev.fd], [], [], EVENT_POLL_TIMEOUT)
                    if ready:
                        for ev in helper.dev.read():
                            helper.handle_event(ev)
                    helper.tick(time.monotonic())
            except OSError as exc:
                log.warning("Touchpad read error: %s; reopening", exc)
                if helper is not None:
                    helper.close()
                    helper = None
                time.sleep(0.5)
            else:
                if helper is not None:
                    helper.close()
                    helper = None
                log.info("Gamescope exited; helper idle")
    finally:
        if helper is not None:
            helper.close()
        log.info("Stopped standalone touchpad tap helper")


if __name__ == "__main__":
    main()
