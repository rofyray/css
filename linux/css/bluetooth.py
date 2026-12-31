"""Finds, pairs and reconnects Bluetooth speakers through BlueZ.

The Pi has no screen to do this on, so CSS does it from the control page. Speakers are spread over
the Bluetooth adapters, because one adapter only has room for a few music streams.
"""

import asyncio
import logging
import threading
from pathlib import Path

from dbus_fast import BusType, DBusError, Message, MessageType, Variant
from dbus_fast.aio import MessageBus
from dbus_fast.service import ServiceInterface, method

log = logging.getLogger(__name__)

BLUEZ = "org.bluez"
AGENT_PATH = "/css/agent"
A2DP_SINK = "0000110b-0000-1000-8000-00805f9b34fb"
SCAN_SECONDS = 12
# What the Pi's built-in Bluetooth, and a USB adapter, can be asked to carry.
ROOM_BUILT_IN, ROOM_USB = 1, 3


class Agent(ServiceInterface):
    """Answers BlueZ's questions while pairing. Speakers have no way to show or type a code."""

    def __init__(self):
        super().__init__("org.bluez.Agent1")
        self.expected = None  # the only device allowed to pair

    def check(self, device):
        if device != self.expected:
            raise DBusError("org.bluez.Error.Rejected", "CSS did not ask to pair with this device")

    @method()
    def Release(self):
        pass

    @method()
    def Cancel(self):
        pass

    @method()
    def RequestPinCode(self, device: "o") -> "s":
        self.check(device)
        return "0000"  # what older speakers expect

    @method()
    def RequestConfirmation(self, device: "o", _passkey: "u"):
        self.check(device)

    @method()
    def RequestAuthorization(self, device: "o"):
        self.check(device)


def is_usb(adapter_path):
    return "/usb" in str(Path("/sys/class/bluetooth", adapter_path.rsplit("/", 1)[1]).resolve())


def pick_adapter(adapters):
    """The adapter with the most room left. `adapters` holds (path, is it USB, speakers it has)."""
    return max(adapters, key=lambda a: ((ROOM_USB if a[1] else ROOM_BUILT_IN) - a[2], a[1]))[0]


def plain(values):
    return {key: value.value if isinstance(value, Variant) else value for key, value in values.items()}


class Bluetooth:
    """Runs its own event loop on its own thread. Every public call returns at once."""

    def __init__(self):
        self.bus = None
        self.agent = Agent()
        self.busy = set()  # addresses being connected
        self.loop = asyncio.new_event_loop()
        threading.Thread(target=self.loop.run_forever, name="css-bluetooth", daemon=True).start()

    def start(self, work, done):
        """Runs `work`, then calls done(result, problem) on the Bluetooth thread."""

        async def guarded():
            try:
                done(await work, None)
            except Exception as trouble:  # whoever asked must always get an answer
                log.warning("%s: %s", type(trouble).__name__, trouble)
                done(None, str(trouble) or type(trouble).__name__)

        asyncio.run_coroutine_threadsafe(guarded(), self.loop)

    def search(self, done):
        self.start(self._search(), done)

    def add(self, address, done):
        self.start(self._add(address), done)

    def forget(self, address):
        self.start(self._forget(address), lambda *_: None)

    def reconnect(self, address):
        """Asks a paired speaker to come back. Does nothing while an earlier try is still going."""
        if address in self.busy:
            return
        self.busy.add(address)
        self.start(self._reconnect(address), lambda *_: self.busy.discard(address))

    async def call(self, path, interface, member, signature="", *body):
        if self.bus is None or not self.bus.connected:
            self.bus = await MessageBus(bus_type=BusType.SYSTEM).connect()
            self.bus.export(AGENT_PATH, self.agent)
            await self.call("/org/bluez", "org.bluez.AgentManager1", "RegisterAgent", "os", AGENT_PATH, "NoInputNoOutput")
        reply = await asyncio.wait_for(
            self.bus.call(Message(destination=BLUEZ, path=path, interface=interface, member=member,
                                  signature=signature, body=list(body))), 45)
        if reply.message_type is MessageType.ERROR:
            raise DBusError(reply.error_name, str(reply.body[0]) if reply.body else reply.error_name)
        return reply.body[0] if reply.body else None

    async def set(self, path, interface, name, value):
        await self.call(path, "org.freedesktop.DBus.Properties", "Set", "ssv", interface, name, value)

    async def connect(self, path):
        try:
            await self.call(path, "org.bluez.Device1", "Connect")
        except DBusError as trouble:
            if trouble.type != "org.bluez.Error.AlreadyConnected":  # pairing can connect it too
                raise

    async def objects(self):
        """(adapters, devices), each as path to properties."""
        everything = await self.call("/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects")
        adapters, devices = {}, {}
        for path, interfaces in everything.items():
            if "org.bluez.Adapter1" in interfaces:
                adapters[path] = plain(interfaces["org.bluez.Adapter1"])
            if "org.bluez.Device1" in interfaces:
                devices[path] = plain(interfaces["org.bluez.Device1"])
        return adapters, devices

    async def scan(self, adapters, until=None):
        """Looks around on every adapter that works, and returns the devices BlueZ then knows."""
        if not adapters:
            raise OSError("No Bluetooth adapter found. Check that it is plugged in.")
        scanning = []
        trouble = None
        try:
            for path in adapters:
                try:
                    await self.set(path, "org.bluez.Adapter1", "Powered", Variant("b", True))
                    await self.call(path, "org.bluez.Adapter1", "SetDiscoveryFilter", "a{sv}",
                                    {"Transport": Variant("s", "bredr")})
                    await self.call(path, "org.bluez.Adapter1", "StartDiscovery")
                    scanning.append(path)
                except DBusError as problem:
                    log.warning("%s: %s", path, problem)
                    trouble = problem
            if not scanning:
                if trouble.type == "org.bluez.Error.Blocked":
                    raise OSError("Bluetooth is switched off. On the Pi, run: sudo rfkill unblock bluetooth")
                raise trouble
            for _ in range(SCAN_SECONDS):
                await asyncio.sleep(1)
                if until and await until():
                    break
            # Asked while still scanning: BlueZ forgets which devices are near as soon as that stops.
            return (await self.objects())[1]
        finally:
            for path in scanning:
                try:
                    await self.call(path, "org.bluez.Adapter1", "StopDiscovery")
                except DBusError:
                    pass  # it had already stopped

    async def _search(self):
        adapters, _ = await self.objects()
        devices = await self.scan(adapters)
        found = {}
        for device in devices.values():
            # Class 0x04xx is audio. The list of services often arrives only after pairing.
            is_audio = (device.get("Class", 0) >> 8) & 0x1F == 4 or A2DP_SINK in device.get("UUIDs", [])
            if is_audio and "RSSI" in device:
                found[device["Address"]] = device.get("Name") or device["Address"]
        return found

    async def _add(self, address):
        adapters, devices = await self.objects()
        if not adapters:
            raise OSError("No Bluetooth adapter found")
        # An adapter that is switched off can't take a speaker.
        adapters = [path for path, adapter in adapters.items() if adapter.get("Powered")] or list(adapters)
        paired = [d["Adapter"] for d in devices.values() if d.get("Paired") and d["Address"] != address]
        adapter = pick_adapter([(path, is_usb(path), paired.count(path)) for path in adapters])
        path = f"{adapter}/dev_{address.replace(':', '_')}"

        async def seen():
            return path in (await self.objects())[1]

        if not await seen():
            await self.scan([adapter], seen)
        self.agent.expected = path
        try:
            if not (await self.objects())[1].get(path, {}).get("Paired"):
                await self.call(path, "org.bluez.Device1", "Pair")
            await self.set(path, "org.bluez.Device1", "Trusted", Variant("b", True))
            await self.connect(path)
        finally:
            self.agent.expected = None

    async def _reconnect(self, address):
        _, devices = await self.objects()
        for path, device in devices.items():
            if device["Address"] == address and device.get("Paired") and not device.get("Connected"):
                await self.connect(path)
                return

    async def _forget(self, address):
        _, devices = await self.objects()
        for path, device in devices.items():
            if device["Address"] == address:
                await self.call(device["Adapter"], "org.bluez.Adapter1", "RemoveDevice", "o", path)
