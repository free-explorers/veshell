"""A Wayland client speaking the wire protocol itself, for the scenarios that
need requests toolkits never send, or control over when each one goes."""

import array
import os
import select
import socket
import struct
import time

# The sides of a window, in pixels.
SIZE = 200


class WaylandClient:
    def __init__(self):
        path = os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"])
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.connect(path)
        self.last_id = 1
        self.globals = {}
        self.pending = b""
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
            raise RuntimeError("disconnected")
        self.pending += received
        while len(self.pending) >= 8:
            sender, header = struct.unpack("II", self.pending[:8])
            size, opcode = header >> 16, header & 0xFFFF
            if len(self.pending) < size:
                break
            body, self.pending = self.pending[8:size], self.pending[size:]
            self.handle(sender, opcode, body)

    def handle(self, sender, opcode, body):
        """What an event does; a client adds its own objects' events."""
        if sender == 1 and opcode == 0:
            raise RuntimeError(f"protocol error: {body[12:]!r}")
        if sender == self.registry and opcode == 0:
            name, length = struct.unpack("II", body[:8])
            self.globals[body[8 : 7 + length].decode()] = name
        elif sender in self.synced:
            self.synced.remove(sender)
        elif sender == getattr(self, "wm_base", None):
            self.request(self.wm_base, 3, "I", struct.unpack("I", body)[0])

    def sync(self):
        callback = self.new_id()
        self.synced.add(callback)
        self.request(1, 0, "I", callback)
        deadline = time.monotonic() + 5
        while callback in self.synced:
            if time.monotonic() > deadline:
                raise TimeoutError("the compositor does not answer")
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
