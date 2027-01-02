"""Duet boards with RepRapFirmware, and with "dsf" Duet's software on a Raspberry Pi.

From https://github.com/Duet3D/RepRapFirmware/wiki/HTTP-requests and, for quotes in G-code,
https://docs.duet3d.com/User_manual/Reference/Gcodes ("quoted strings"). The second from src/slic3r/Utils/Duet.cpp.
"""
import urllib.parse

from server import Mock, Reply


def unquote_gcode(text):
    """In a string in quotes, "" is one quote and ' makes the next letter a small one; '' is one '."""
    if len(text) < 2 or text[0] != '"' or text[-1] != '"':
        return None
    result, at, inner = "", 0, text[1:-1]
    while at < len(inner):
        if inner[at] == '"':
            if inner[at:at + 2] != '""':
                return None
            at += 1
        elif inner[at] == "'" and at + 1 < len(inner):
            at += 1
            result += inner[at] if inner[at] == "'" else inner[at].lower()
            at += 1
            continue
        result += inner[at]
        at += 1
    return result


class Duet(Mock):
    connected = False

    def start(self, code):
        name = unquote_gcode(code[4:]) if code.startswith("M32 ") else None
        prefix = "0:/gcodes/"
        if name is None or not name.startswith(prefix) or name[len(prefix):] not in self.files:
            self.problem("M32 for a file that is not there: " + code)
        else:
            self.started = name[len(prefix):]

    def handle(self, request):
        (self.handle_dsf if self.options.get("dsf") else self.handle_rrf)(request)

    def handle_rrf(self, request):
        where = request.method + " " + request.path
        if where == "GET /rr_connect":
            if request.query.get("password") != (self.options.get("key") or "reprap"):
                raise Reply(200, {"err": 1})
            if self.fault("sessions"):
                raise Reply(200, {"err": 2})
            self.connected = True
            raise Reply(200, {"err": 0, "sessionTimeout": 8000, "boardType": "duet3mini5plus"})
        if not request.path.startswith("/rr_"):
            return
        if not self.connected:
            raise Reply(401, "")
        if where == "GET /rr_disconnect":
            self.connected = False
            raise Reply(200, {"err": 0})
        if where == "POST /rr_upload":
            file = request.hash_body()
            name, prefix = request.query.get("name", ""), "0:/gcodes/"
            if not name.startswith(prefix) or "/" in name[len(prefix):]:
                self.problem("a folder nobody asked for: " + name)
            if self.fault("full") or self.fault("error"):
                raise Reply(200, {"err": 1})
            self.store(name[len(prefix):], file)
            raise Reply(200, {"err": 0})
        if where == "GET /rr_gcode":
            self.start(request.query.get("gcode", ""))
            raise Reply(200, {"buff": 255})

    def handle_dsf(self, request):
        where = request.method + " " + request.path
        if where == "GET /machine/status":
            raise Reply(200, {"state": {"status": "idle"}})
        if request.method == "PUT" and request.path.startswith("/machine/file/gcodes/"):
            file = request.hash_body()
            if self.fault("full"):
                raise Reply(500, "There is not enough space on the disk", kind="text/plain")
            self.store(urllib.parse.unquote(request.path[len("/machine/file/gcodes/"):]), file)
            raise Reply(201, "")
        if where == "POST /machine/code":
            self.start(request.body().decode())
            raise Reply(200, "", kind="text/plain")
