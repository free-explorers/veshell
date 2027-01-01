"""An application that restores its session, as a browser does: one process
opens every window. The first start opens the page one, the second the page
two, and the next ones restore both, the page one a second after the page two.
Ends with its last window.

Speaks the Wayland wire protocol itself: no toolkit gives this control over
when each window comes."""

import array
import os
import select
import socket
import struct
import time

SIZE = 200


class Client:
    def __init__(self):
        path = os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"])
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.connect(path)
        self.last_id = 1
        self.globals = {}
        self.pending = b""
        # The open windows: their toplevel, and the surface and xdg_surface.
        self.windows = {}
        self.synced = set()
        self.registry = self.new_id()
        self.request(1, 1, "I", self.registry)
        self.sync()
        self.compositor = self.bind("wl_compositor", 4)
        self.wm_base = self.bind("xdg_wm_base", 3)
        self.shm = self.bind("wl_shm", 1)

    def new_id(self):
        self.last_id += 1
        return self.last_id

    def request(self, target, opcode, signature="", *values, fd=None):
        body = b""
        for kind, value in zip(signature, values):
            if kind == "s":
                text = value.encode() + b"\0"
                body += struct.pack("I", len(text)) + text + b"\0" * (-len(text) % 4)
            else:
                body += struct.pack(kind, value)
        message = struct.pack("II", target, ((8 + len(body)) << 16) | opcode) + body
        ancillary = []
        if fd is not None:
            ancillary = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", [fd]))]
        self.socket.sendmsg([message], ancillary)

    def dispatch(self, timeout):
        """Handles the events that come within [timeout] seconds."""
        if not select.select([self.socket], [], [], timeout)[0]:
            return
        received = self.socket.recv(65536)
        if not received:
            raise SystemExit
        self.pending += received
        while len(self.pending) >= 8:
            sender, header = struct.unpack("II", self.pending[:8])
            size, opcode = header >> 16, header & 0xFFFF
            if len(self.pending) < size:
                break
            body, self.pending = self.pending[8:size], self.pending[size:]
            self.handle(sender, opcode, body)

    def handle(self, sender, opcode, body):
        if sender == 1 and opcode == 0:
            raise SystemExit(f"protocol error: {body[12:]!r}")
        if sender == self.registry and opcode == 0:
            name, length = struct.unpack("II", body[:8])
            self.globals[body[8 : 7 + length].decode()] = name
        elif sender in self.synced:
            self.synced.remove(sender)
        elif sender == getattr(self, "wm_base", None):
            self.request(self.wm_base, 3, "I", struct.unpack("I", body)[0])
        elif sender in self.windows and opcode == 1:
            surface, xdg_surface = self.windows.pop(sender)
            self.request(sender, 0)
            self.request(xdg_surface, 0)
            self.request(surface, 0)
        else:
            for surface, xdg_surface in self.windows.values():
                if sender == xdg_surface:
                    self.request(xdg_surface, 4, "I", struct.unpack("I", body)[0])
                    self.request(surface, 1, "Iii", self.buffer(), 0, 0)
                    self.request(surface, 6)

    def sync(self):
        callback = self.new_id()
        self.synced.add(callback)
        self.request(1, 0, "I", callback)
        while callback in self.synced:
            self.dispatch(1)

    def bind(self, interface, version):
        bound = self.new_id()
        self.request(
            self.registry, 0, "IsII", self.globals[interface], interface, version, bound
        )
        return bound

    def buffer(self):
        fd = os.memfd_create("buffer")
        os.ftruncate(fd, SIZE * SIZE * 4)
        pool = self.new_id()
        self.request(self.shm, 0, "Ii", pool, SIZE * SIZE * 4, fd=fd)
        os.close(fd)
        buffer = self.new_id()
        self.request(pool, 0, "IiiiiI", buffer, 0, SIZE, SIZE, SIZE * 4, 1)
        return buffer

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
