"""Announces a mock host with Bonjour, on the loopback interface only: nobody outside of this Mac sees it.

The services are those of the real programs, see ios/Printers/Search/BonjourType.swift. They end with the process.
"""
import ctypes
import re
import socket

UNIQUE = 0x20  # kDNSServiceFlagsUnique
ADDRESS, INTERNET = 1, 1  # kDNSServiceType_A, kDNSServiceClass_IN

SERVICES = {
    # kind: type, name of the service, record. {name} is what a person calls the printer.
    # OctoPrint can have a user and a password in its record. Nobody may show or keep them.
    "octoprint": [("_octoprint._tcp", 'OctoPrint instance "{name}"', {"path": "/", "version": "1.10.2", "api": "0.1", "model": "Ender 3", "vendor": "Creality",
                                                                     "u": "mock-user", "p": "mock-password"}),
                  ("_http._tcp", 'OctoPrint instance "{name}"', {"path": "/"})],
    "prusalink": [(kind, "PrusaLink at {name}", {"path": "/"}) for kind in ("_http._tcp", "_octoprint._tcp", "_prusalink._tcp")],
    "moonraker": [("_moonraker._tcp", "Moonraker @ {name}", {"uuid": "0123456789abcdef", "https_port": "", "version": "v0.9.3", "route_prefix": ""})],
    "ultimaker": [("_ultimaker._tcp", "ultimakersystem-{name}", {"type": "printer", "name": "{name}"})],
    "duet": [("_http._tcp", "{name}", {"product": "DuetWiFi", "version": "3.4.6"})],
}


class Announcement:
    """Exists as long as this object."""

    def __init__(self, kind, name, port):
        if kind not in SERVICES:
            raise ValueError("%s does not announce itself. These do: %s" % (kind, " ".join(SERVICES)))
        # As on a printer, the address is the name of a device. The port is in it, so that two mocks do not have the same one.
        self.host = "mock-%s-%d.local" % (re.sub("[^a-z0-9]+", "-", name.lower()).strip("-")[:30], port)
        self.system = ctypes.CDLL(None)
        self.loopback = socket.if_nametoindex("lo0")
        self.references = []
        # The system calls back only when somebody reads its answers, which nobody does here.
        self.callback = ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_int32, ctypes.c_void_p)(lambda *_: None)
        self.name_the_device()
        for service, full_name, record in SERVICES[kind]:
            self.register(service, full_name.format(name=name), {key: value.format(name=name) for key, value in record.items()}, port)

    def call(self, function, *arguments):
        reference = ctypes.c_void_p()
        code = getattr(self.system, function)(ctypes.byref(reference), *arguments)
        if code:
            raise OSError("%s: error %d of Bonjour" % (function, ctypes.c_int32(code).value))
        self.references.append(reference)
        return reference

    def name_the_device(self):
        connection, record = self.call("DNSServiceCreateConnection"), ctypes.c_void_p()
        code = self.system.DNSServiceRegisterRecord(connection, ctypes.byref(record), ctypes.c_uint32(UNIQUE), ctypes.c_uint32(self.loopback), self.host.encode(),
                                                    ctypes.c_uint16(ADDRESS), ctypes.c_uint16(INTERNET), ctypes.c_uint16(4), socket.inet_aton("127.0.0.1"),
                                                    ctypes.c_uint32(120), self.callback, None)
        if code:
            raise OSError("DNSServiceRegisterRecord: error %d of Bonjour" % ctypes.c_int32(code).value)

    def register(self, service, name, record, port):
        entries = [("%s=%s" % entry).encode() for entry in record.items()]
        text = b"".join(bytes([len(entry)]) + entry for entry in entries)
        self.call("DNSServiceRegister", ctypes.c_uint32(0), ctypes.c_uint32(self.loopback), name.encode(), service.encode(), b"local.", self.host.encode(),
                  ctypes.c_uint16(socket.htons(port)), ctypes.c_uint16(len(text)), text, None, None)
