# SPDX-License-Identifier: MIT
"""Run with python3 test_autorotate.py (PyGObject and dbus-daemon, no desktop)."""
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

from gi.repository import Gio, GLib

PROGRAM = Path(__file__).with_name('tb323fu-autorotate')
SENSOR = 'net.hadess.SensorProxy'
DISPLAY = 'org.gnome.Mutter.DisplayConfig'
LOCK = 'org.gnome.settings-daemon.peripherals.touchscreen'


def wait_for(check, seconds=3):
    until = time.monotonic() + seconds
    loop = GLib.MainLoop()

    def tick():
        if check() or time.monotonic() >= until:
            loop.quit()
            return False
        return True

    GLib.timeout_add(10, tick)
    loop.run()
    return check()


def serve(address, name, xml, method, get_property=None):
    flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
    bus = Gio.DBusConnection.new_for_address_sync(address, flags, None, None)
    info = Gio.DBusNodeInfo.new_for_xml(f'<node><interface name="{name}">{xml}</interface></node>')
    bus.register_object('/' + name.replace('.', '/'), info.interfaces[0], method, get_property, None)
    bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
                  'RequestName', GLib.Variant('(su)', (name, 0)), None, Gio.DBusCallFlags.NONE, 1000, None)
    return bus


class Autorotate(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.system = self.private_bus(tmp.name)
        session = self.private_bus(tmp.name)
        self.env = dict(os.environ, DBUS_SESSION_BUS_ADDRESS=session, DBUS_SYSTEM_BUS_ADDRESS=self.system,
                        XDG_CONFIG_HOME=tmp.name, GSETTINGS_BACKEND='keyfile', GIO_USE_VFS='local')
        self.queries = self.claims = 0
        self.configs = []
        self.display = serve(session, DISPLAY, '''
            <method name="GetCurrentState">
              <arg direction="out" type="u"/><arg direction="out" type="a((ssss)a(siiddada{sv})a{sv})"/>
              <arg direction="out" type="a(iiduba(ssss)a{sv})"/><arg direction="out" type="a{sv}"/>
            </method>
            <method name="ApplyMonitorsConfig">
              <arg type="u"/><arg type="u"/><arg type="a(iiduba(ssa{sv}))"/><arg type="a{sv}"/>
            </method>''', self.display_call)
        self.addCleanup(self.display.close_sync)

    def private_bus(self, directory):
        daemon = subprocess.Popen(['dbus-daemon', '--session', '--nofork', '--print-address',
                                   f'--address=unix:dir={directory}'], stdout=subprocess.PIPE, text=True)
        self.addCleanup(daemon.wait)
        self.addCleanup(daemon.terminate)
        address = daemon.stdout.readline().strip()
        daemon.stdout.close()
        self.assertTrue(address)
        return address

    def display_call(self, bus, sender, path, interface, method, args, request):
        if method == 'ApplyMonitorsConfig':
            self.configs.append(args.unpack())
            request.return_value(None)
            return
        self.queries += 1
        panel, dp = ('DSI-1', '', '', ''), ('DP-1', '', '', '')
        mode = [('native', 1920, 1200, 60., 1., [1.], {'is-current': GLib.Variant('b', True)})]
        monitors = [(panel, mode, {'is-builtin': GLib.Variant('b', True)}), (dp, mode, {})]
        logical = [(0, 0, 1., 0, True, [panel], {}), (-1920, 0, 1., 0, False, [dp], {})]
        request.return_value(GLib.Variant('(ua((ssss)a(siiddada{sv})a{sv})a(iiduba(ssss)a{sv})a{sv})',
                                          (42, monitors, logical, {})))

    def sensor(self, orientation, deny=False):
        self.orientation = orientation
        self.claimant = None

        def claim(bus, sender, path, interface, method, args, request):
            self.claims += 1
            if deny:
                request.return_dbus_error('org.freedesktop.DBus.Error.AccessDenied', 'test denial')
                return
            self.claimant = sender
            request.return_value(None)

        self.proxy = serve(self.system, SENSOR, '''
            <method name="ClaimAccelerometer"/>
            <property name="AccelerometerOrientation" type="s" access="read"/>''', claim,
                           lambda *_: GLib.Variant('s', self.orientation))
        self.addCleanup(lambda bus=self.proxy: bus.is_closed() or bus.close_sync())

    def turn(self, orientation):
        self.orientation = orientation
        props = {'AccelerometerOrientation': GLib.Variant('s', orientation)}
        self.proxy.emit_signal(self.claimant, '/net/hadess/SensorProxy', 'org.freedesktop.DBus.Properties',
                               'PropertiesChanged', GLib.Variant('(sa{sv}as)', (SENSOR, props, [])))

    def start(self, expected_error=None):
        self.client = subprocess.Popen([sys.executable, PROGRAM], env=self.env,
                                       stderr=subprocess.PIPE, text=True)

        def stop():
            self.client.terminate()
            _, errors = self.client.communicate(timeout=3)
            if expected_error:
                self.assertEqual(errors.count(expected_error), 1, errors)
            self.assertNotIn('Traceback', errors)

        self.addCleanup(stop)
        self.assertTrue(wait_for(lambda: self.queries))

    def expect_turn(self, transform):
        self.assertTrue(wait_for(lambda: self.configs), f'no rotation, claims={self.claims}')
        self.assertEqual(self.configs.pop(0), (42, 1, [
            (0, 0, 1., transform, True, [('DSI-1', 'native', {})]),
            (-1920, 0, 1., 0, False, [('DP-1', 'native', {})])], {}))

    def test_late_proxy(self):
        self.start()
        self.assertFalse(wait_for(lambda: self.client.poll() is not None, 0.25),
                         'exited before proxy arrived')
        self.sensor('left-up')
        self.expect_turn(1)
        self.turn('right-up')
        self.expect_turn(3)
        self.assertEqual(self.claims, 1)

    def test_restarted_proxy(self):
        self.sensor('left-up')
        self.start()
        self.expect_turn(1)
        self.turn('bottom-up')
        self.proxy.close_sync()
        self.assertFalse(wait_for(lambda: self.configs, 0.6))
        self.sensor('bottom-up')
        self.assertTrue(wait_for(lambda: self.claims == 2), 'missing claim on new owner')
        self.expect_turn(2)
        self.turn('right-up')
        self.expect_turn(3)

    def test_thaw_without_proxy(self):
        self.sensor('left-up')
        self.start()
        self.expect_turn(1)
        self.turn('bottom-up')
        self.assertFalse(wait_for(lambda: self.configs, 0.14))
        # Freeze the client while the sleep hook stops the proxy. The settle
        # timer can run before the name change is dispatched on thaw.
        self.client.send_signal(signal.SIGSTOP)
        try:
            os.waitpid(self.client.pid, os.WUNTRACED)
            self.proxy.close_sync()
            time.sleep(0.65)
        finally:
            self.client.send_signal(signal.SIGCONT)
        self.assertFalse(wait_for(lambda: self.configs, 0.6))
        self.sensor('right-up')
        self.expect_turn(3)
        self.assertEqual(self.claims, 2)

    def test_denied_until_next_owner(self):
        self.sensor('left-up', deny=True)
        self.start('AccessDenied')
        self.assertTrue(wait_for(lambda: self.claims))
        self.assertFalse(wait_for(lambda: self.configs, 0.6))
        self.proxy.close_sync()
        self.sensor('right-up')
        self.expect_turn(3)
        self.assertEqual(self.claims, 2)

    def test_orientation_lock(self):
        source = Gio.SettingsSchemaSource.get_default()
        if not source or not source.lookup(LOCK, True):
            self.skipTest('GNOME orientation lock schema not installed')
        cmd = ['gsettings', 'set', LOCK, 'orientation-lock']
        subprocess.run(cmd + ['true'], env=self.env, check=True)
        self.sensor('left-up')
        self.start()
        self.assertTrue(wait_for(lambda: self.claims))
        self.assertFalse(wait_for(lambda: self.configs, 0.8))
        subprocess.run(cmd + ['false'], env=self.env, check=True)
        self.expect_turn(1)


if __name__ == '__main__':
    unittest.main()
