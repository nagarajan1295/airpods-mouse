"""Tray icon for the receiver: runs it without a window and shows what it's doing.

    pip install pystray pillow
    pythonw tray.py

Grey = waiting for the phone, green = connected, blue = scroll mode,
orange = paused or calibrating, red = the receiver stopped.
"""

from __future__ import annotations

import ctypes
import os
import subprocess
import sys
import threading
import winreg
from pathlib import Path

import pystray
from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
LOG = HERE / "receiver.log"
PAIRED = HERE / "paired_phone.json"
RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
RUN_NAME = "AirPodsMouse"
COLOURS = {"waiting": "gray", "connected": "limegreen", "scroll": "dodgerblue",
           "paused": "orange", "calibrating": "orange", "stopped": "red"}
LABELS = {"waiting": "waiting for the phone", "connected": "connected", "scroll": "scroll mode",
          "paused": "paused", "calibrating": "calibrating", "stopped": "stopped (see the log)"}


class Tray:
    def __init__(self) -> None:
        self.proc: subprocess.Popen | None = None
        self.flags = {"connected": False, "scroll": False, "paused": False, "calibrating": False}
        self.icon = pystray.Icon("airpods-mouse", self.picture("waiting"), "AirPods Mouse",
                                 pystray.Menu(
            pystray.MenuItem(lambda _: f"AirPods Mouse: {LABELS[self.state()]}", None,
                             enabled=False),
            pystray.MenuItem("Start with Windows", self.toggle_autostart,
                             checked=lambda _: self.autostart_on()),
            pystray.MenuItem("Forget paired phone", lambda: PAIRED.unlink(missing_ok=True)),
            pystray.MenuItem("Open log", lambda: os.startfile(LOG)),
            pystray.MenuItem("Restart receiver", self.restart),
            pystray.MenuItem("Quit", self.quit),
        ))

    @staticmethod
    def picture(state: str) -> Image.Image:
        """The app icon with a coloured status dot in the corner."""
        with Image.open(HERE / "icon.ico") as ico:
            ico.size = (64, 64)
            image = ico.convert("RGBA")
        ImageDraw.Draw(image).ellipse((36, 36, 63, 63), fill=COLOURS[state], outline="white",
                                      width=3)
        return image

    def state(self) -> str:
        if self.proc is None or self.proc.poll() is not None:
            return "stopped"
        for name in ("calibrating", "paused", "scroll"):
            if self.flags[name]:
                return name
        return "connected" if self.flags["connected"] else "waiting"

    def refresh(self) -> None:
        state = self.state()
        self.icon.icon = self.picture(state)
        self.icon.title = f"AirPods Mouse: {LABELS[state]}"
        self.icon.update_menu()

    # ----- receiver -----

    def start_receiver(self) -> None:
        python = Path(sys.executable).with_name("python.exe")
        self.flags = dict.fromkeys(self.flags, False)
        self.proc = subprocess.Popen(
            [str(python), "-u", str(HERE / "receiver.py"), *sys.argv[1:]], cwd=HERE,
            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, errors="replace",
            creationflags=subprocess.CREATE_NO_WINDOW)
        threading.Thread(target=self.watch, args=(self.proc,), daemon=True).start()

    def watch(self, proc: subprocess.Popen) -> None:
        if LOG.exists():
            try:
                LOG.replace(HERE / "receiver.old.log")
            except OSError:
                pass
        with LOG.open("w", encoding="utf-8") as log:
            for line in proc.stderr:
                log.write(line)
                log.flush()
                if proc is self.proc:
                    self.read(line)
        if proc is self.proc:
            self.refresh()

    def read(self, line: str) -> None:
        f = self.flags
        before = self.state()
        if "Connected to device" in line:
            f["connected"] = True
        elif "Phone stopped sending" in line:
            f["connected"] = False
        elif "Scroll mode on" in line:
            f["scroll"], f["calibrating"] = True, False
        elif "Scroll mode off" in line:
            f["scroll"] = False
        elif "Paused" in line:
            f["paused"] = True
        elif "Resumed" in line:
            f["paused"] = False
        # calibration instructions would be invisible without a window: pop them up
        if "Look at the cursor" in line or "That didn't look like" in line:
            f["calibrating"], f["scroll"] = True, False
            self.icon.notify(line[10:].strip(), "AirPods Mouse calibration")
        elif "Refused a phone" in line:
            self.icon.notify("A reinstalled or different phone tried to connect. If it is yours, "
                             "right-click the icon and choose Forget paired phone.", "AirPods Mouse")
        elif "Calibrated:" in line or "Calibration cancelled" in line:
            f["calibrating"] = False
            self.icon.notify(line[10:].strip(), "AirPods Mouse")
        if self.state() != before:
            self.refresh()

    def stop_receiver(self) -> None:
        proc, self.proc = self.proc, None
        if proc is not None and proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=5)

    def restart(self) -> None:
        self.stop_receiver()
        self.start_receiver()
        self.refresh()

    # ----- menu -----

    @staticmethod
    def autostart_command() -> str:
        pythonw = Path(sys.executable).with_name("pythonw.exe")
        return f'"{pythonw}" "{HERE / "tray.py"}"'

    def autostart_on(self) -> bool:
        try:
            with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY) as key:
                return winreg.QueryValueEx(key, RUN_NAME)[0] == self.autostart_command()
        except OSError:
            return False

    def toggle_autostart(self) -> None:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as key:
            if self.autostart_on():
                winreg.DeleteValue(key, RUN_NAME)
            else:
                winreg.SetValueEx(key, RUN_NAME, 0, winreg.REG_SZ, self.autostart_command())

    def quit(self) -> None:
        self.stop_receiver()
        self.icon.stop()

    def run(self) -> None:
        self.start_receiver()

        def setup(icon: pystray.Icon) -> None:
            icon.visible = True
            self.refresh()
            icon.notify("Running in the tray. Right-click the icon for options.", "AirPods Mouse")

        self.icon.run(setup)


if __name__ == "__main__":
    mutex = ctypes.windll.kernel32.CreateMutexW(None, False, "AirPodsMouseTray")
    if ctypes.windll.kernel32.GetLastError() != 183:  # 183: already running
        Tray().run()
