"""Popups whose window or parent popup is gone, as a client that closes or
crashes in the middle of opening a menu leaves them. Speaks the Wayland wire
protocol itself: toolkits send these requests only in a race.

Each sequence has a connection of its own, and prints `<name>-survived` once
the compositor answered after it."""

import struct
import time

from wayland_client import WaylandClient


class Client(WaylandClient):
    def __init__(self):
        # The xdg_surfaces, with the serial of their last configure.
        self.serials = {}
        super().__init__()

    def handle(self, sender, opcode, body):
        super().handle(sender, opcode, body)
        if sender in self.serials and opcode == 0:
            self.serials[sender] = struct.unpack("I", body)[0]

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
