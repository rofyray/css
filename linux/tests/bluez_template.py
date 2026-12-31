"""python-dbusmock's stand-in for BlueZ, made to forget which devices are near once it stops looking, as BlueZ does."""

import dbus
from dbusmock import mockobject
from dbusmock.templates import bluez5
from dbusmock.templates.bluez5 import *  # noqa: F403

BUS_NAME, MAIN_OBJ, SYSTEM_BUS, IS_OBJECT_MANAGER = (
    bluez5.BUS_NAME, bluez5.MAIN_OBJ, bluez5.SYSTEM_BUS, bluez5.IS_OBJECT_MANAGER)


@dbus.service.method(bluez5.ADAPTER_IFACE, in_signature="", out_signature="")
def StopDiscovery(adapter):
    bluez5.StopDiscovery(adapter)
    for item in mockobject.objects.values():
        item.props.get(bluez5.DEVICE_IFACE, {}).pop("RSSI", None)
