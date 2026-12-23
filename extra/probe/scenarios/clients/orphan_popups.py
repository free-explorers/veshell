"""Popups whose window or parent popup is gone, as a client that closes or
crashes in the middle of opening a menu leaves them. Speaks the Wayland wire
protocol itself: toolkits send these requests only in a race.

Each sequence has a connection of its own, and prints `<name>-survived` once
the compositor answered after it."""

import array
import os
import socket
import struct
import time


class Client:
    def __init__(self):
        path = os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"])
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(5)
        self.socket.connect(path)
        self.last_id = 1
        self.globals = {}
        # The xdg_surfaces, with the serial of their last configure.
        self.serials = {}
        self.pending = b""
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

    def sync(self):
        callback = self.new_id()
        self.request(1, 0, "I", callback)
        while True:
            while len(self.pending) >= 8:
                sender, header = struct.unpack("II", self.pending[:8])
                size, opcode = header >> 16, header & 0xFFFF
                if len(self.pending) < size:
                    break
                body, self.pending = self.pending[8:size], self.pending[size:]
                if sender == 1 and opcode == 0:
                    raise RuntimeError(f"protocol error: {body[12:]!r}")
                if sender == self.registry and opcode == 0:
                    name, length = struct.unpack("II", body[:8])
                    self.globals[body[8 : 7 + length].decode()] = name
                if sender in self.serials and opcode == 0:
                    self.serials[sender] = struct.unpack("I", body)[0]
                if sender == callback:
                    return
            received = self.socket.recv(65536)
            if not received:
                raise RuntimeError("disconnected")
            self.pending += received

    def bind(self, interface, version):
        bound = self.new_id()
        self.request(
            self.registry, 0, "IsII", self.globals[interface], interface, version, bound
        )
        return bound

    def surface(self):
        surface = self.new_id()
        self.request(self.compositor, 0, "I", surface)
        xdg_surface = self.new_id()
        self.request(self.wm_base, 2, "II", xdg_surface, surface)
        self.serials[xdg_surface] = None
        return surface, xdg_surface

    def positioner(self):
        positioner = self.new_id()
        self.request(self.wm_base, 1, "I", positioner)
        self.request(positioner, 1, "ii", 50, 50)
        self.request(positioner, 2, "iiii", 0, 0, 10, 10)
        return positioner

    def buffer(self):
        size = 200
        fd = os.memfd_create("buffer")
        os.ftruncate(fd, size * size * 4)
        pool = self.new_id()
        self.request(self.shm, 0, "Ii", pool, size * size * 4, fd=fd)
        os.close(fd)
        buffer = self.new_id()
        self.request(pool, 0, "IiiiiI", buffer, 0, size, size, size * 4, 1)
        return buffer

    def window(self):
        surface, xdg_surface = self.surface()
        toplevel = self.new_id()
        self.request(xdg_surface, 1, "I", toplevel)
        self.commit(surface)
        self.sync()
        self.request(xdg_surface, 4, "I", self.serials[xdg_surface])
        self.request(surface, 1, "Iii", self.buffer(), 0, 0)
        self.commit(surface)
        self.sync()
        return xdg_surface, toplevel

    def commit(self, surface):
        self.request(surface, 6)

    def popup_on(self, xdg_surface, parent):
        positioner = self.positioner()
        popup = self.new_id()
        self.request(xdg_surface, 2, "III", popup, parent, positioner)
        return popup

    def popup(self, parent):
        surface, xdg_surface = self.surface()
        popup = self.popup_on(xdg_surface, parent)
        self.commit(surface)
        return surface, xdg_surface, popup

    def destroy(self, role):
        self.request(role, 0)


def without_parent(client, window, toplevel):
    # Never committed: that is a protocol error, which ends the client only.
    _, xdg_surface = client.surface()
    client.popup_on(xdg_surface, 0)


def on_closed_window(client, window, toplevel):
    client.destroy(toplevel)
    client.popup(window)


def window_closes_before_first_commit(client, window, toplevel):
    surface, xdg_surface = client.surface()
    client.popup_on(xdg_surface, window)
    client.destroy(toplevel)
    client.commit(surface)


def on_surface_without_role(client, window, toplevel):
    _, parent = client.surface()
    client.popup(parent)


def on_closed_popup(client, window, toplevel):
    _, parent, popup = client.popup(window)
    client.sync()
    client.destroy(popup)
    client.popup(parent)


def moved_after_its_parent_closed(client, window, toplevel):
    _, parent, popup = client.popup(window)
    _, _, child = client.popup(parent)
    client.sync()
    client.destroy(popup)
    client.request(child, 2, "II", client.positioner(), 1)


def in_a_loop(client, window, toplevel):
    surface, parent, popup = client.popup(window)
    _, child, _ = client.popup(parent)
    client.sync()
    client.destroy(popup)
    client.popup_on(parent, child)
    client.commit(surface)


for sequence in (
    without_parent,
    on_closed_window,
    window_closes_before_first_commit,
    on_surface_without_role,
    on_closed_popup,
    moved_after_its_parent_closed,
    in_a_loop,
):
    client = Client()
    sequence(client, *client.window())
    client.sync()
    time.sleep(0.2)
    client.sync()
    client.socket.close()
    print(f"{sequence.__name__}-survived", flush=True)
