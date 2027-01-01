"""An application that restores its session, as a browser does: one process
opens every window. The first start opens the page one, the second the page
two, and the next ones restore both, the page one a second after the page two.
Ends with its last window."""

import os
import struct
import sys
import time
from pathlib import Path

sys.path.append(str(Path(__file__).resolve().parents[4] / "scenarios" / "clients"))
from wayland_client import WaylandClient  # noqa: E402


class Client(WaylandClient):
    def __init__(self):
        # The open windows: their toplevel, and the surface and xdg_surface.
        self.windows = {}
        super().__init__()

    def handle(self, sender, opcode, body):
        super().handle(sender, opcode, body)
        if sender in self.windows and opcode == 1:
            surface, xdg_surface = self.windows.pop(sender)
            self.request(sender, 0)
            self.request(xdg_surface, 0)
            self.request(surface, 0)
            return
        for surface, xdg_surface in self.windows.values():
            if sender == xdg_surface:
                self.request(xdg_surface, 4, "I", struct.unpack("I", body)[0])
                self.request(surface, 1, "Iii", self.buffer(), 0, 0)
                self.request(surface, 6)

    def open(self, title):
        surface = self.new_id()
        self.request(self.compositor, 0, "I", surface)
        xdg_surface = self.new_id()
        self.request(self.wm_base, 2, "II", xdg_surface, surface)
        toplevel = self.new_id()
        self.request(xdg_surface, 1, "I", toplevel)
        self.request(toplevel, 2, "s", title)
        self.request(toplevel, 3, "s", "probe-session")
        self.windows[toplevel] = (surface, xdg_surface)
        # Shown once configured.
        self.request(surface, 6)

    def run(self, seconds=float("inf")):
        """Serves the windows for [seconds], or until the last one closes."""
        end = time.monotonic() + seconds
        while self.windows and (left := end - time.monotonic()) > 0:
            self.dispatch(min(left, 1))


PAGE_ONE = "Restored page one - Session"
PAGE_TWO = "Restored page two - Session"

starts = os.path.join(os.environ["XDG_STATE_HOME"], "session-starts")
with open(starts, "a+") as file:
    file.write("start\n")
    file.seek(0)
    start = len(file.readlines())

client = Client()
if start == 1:
    client.open(PAGE_ONE)
elif start == 2:
    client.open(PAGE_TWO)
else:
    client.open(PAGE_TWO)
    client.run(seconds=1)
    client.open(PAGE_ONE)
client.run()
