"""Moonraker. From its documentation, https://moonraker.readthedocs.io/en/latest/external_api/introduction/, and Klipper's list of
what it reports, https://www.klipper3d.org/Status_Reference.html.
"""
import json
import urllib.parse

from server import Mock, Reply


def error(code, message, detail=None):
    line = "tornado.web.HTTPError: HTTP %d: %s%s" % (code, message, " (%s)" % detail if detail else "")
    return Reply(code, {"error": {"code": code, "message": message, "traceback": "Traceback (most recent call last):\n  ...\n" + line + "\n"}})


class Moonraker(Mock):
    def __init__(self, options):
        self.stats = {"state": "standby", "filename": "", "print_duration": 0.0, "total_duration": 0.0, "message": "",
                      "info": {"total_layer": None, "current_layer": None}}
        super().__init__(options)

    def status(self):
        status = {
            "webhooks": {"state": "ready", "state_message": "Printer is ready"},
            "print_stats": self.stats,
            "virtual_sdcard": {"progress": 0.25, "is_active": self.stats["state"] == "printing", "file_position": 2500, "file_size": 10000},
            "display_status": {"progress": 0.25, "message": None},
            "pause_resume": {"is_paused": self.stats["state"] == "paused"},
            "gcode_move": {"gcode_position": [10.0, 10.0, 2.2, 0.0]},
            "extruder": {"temperature": 219.8, "target": 220.0, "power": 0.4},
            "heater_bed": {"temperature": 60.1, "target": 60.0, "power": 0.2},
            "temperature_sensor chamber_temp": {"temperature": 35.5, "measured_min_temp": 20.0, "measured_max_temp": 36.0},
        }
        for name, change in self.options.get("status", {}).items():
            status.setdefault(name, {}).update(change)
        return status

    def handle(self, request):
        if self.options.get("key") and request.header("X-Api-Key") != self.options["key"]:
            raise error(401, "Unauthorized")
        klippy = self.options.get("klippy", "ready")
        where = request.method + " " + request.path
        if where == "GET /server/info":
            raise Reply(200, {"result": {"klippy_connected": klippy != "disconnected", "klippy_state": klippy, "moonraker_version": "v0.9.3-0"}})
        if where == "GET /server/files/metadata":
            if not self.options.get("metadata"):
                raise error(404, "Metadata not available for <%s>" % request.query.get("filename"))
            if request.query.get("filename") != self.stats["filename"]:
                self.problem("metadata for the wrong file")
            raise Reply(200, {"result": self.options["metadata"]})
        if where == "POST /server/files/upload":
            self.upload(request)
        if request.path.startswith("/printer/"):
            if klippy == "disconnected":
                raise error(503, "Klippy Host not connected")
            self.printer(where, request, klippy)
        raise error(404, "Not Found")

    def upload(self, request):
        file = request.multipart({"root", "path", "checksum", "print"}, "file")
        if request.fields.get("root", "gcodes") != "gcodes":
            self.problem("a folder nobody asked for")
        if self.fault("full"):
            raise error(500, "Internal Server Error", "[Errno 28] No space left on device")
        if self.fault("busy") == file["name"]:
            raise error(403, "Forbidden", "File is loaded, upload not permitted")
        if self.fault("error"):
            raise error(400, "Bad Request", "Unable to parse the file")
        name = file["name"].strip().lstrip("/")
        self.store(name, file)
        wants = request.fields.get("print") == "true"
        prints = wants and self.options.get("klippy", "ready") == "ready" and self.stats["state"] not in ("printing", "paused") and not self.fault("no_start")
        queued = wants and not prints and bool(self.fault("queue"))
        if prints:
            self.begin(name)
        raise Reply(201, {"item": {"path": name, "root": "gcodes", "modified": 1.0, "size": file["size"], "permissions": "rw"},
                          "print_started": prints, "print_queued": queued, "action": "create_file"})

    def begin(self, name):
        self.started = name
        self.stats.update(state="printing", filename=name, print_duration=10.0)

    def printer(self, where, request, klippy):
        if where == "GET /printer/info":
            raise Reply(200, {"result": {"state": klippy, "state_message": self.options.get("klippy_message", "Printer is ready"), "hostname": "voron",
                                         "software_version": "v0.12.0"}})
        if klippy != "ready":
            raise error(503, "Klippy Not Ready")
        if where == "GET /printer/objects/list":
            raise Reply(200, {"result": {"objects": list(self.status())}})
        if where == "GET /printer/objects/query":
            names = [urllib.parse.unquote(name) for name in request.raw_query.split("&")]
            status = self.status()
            raise Reply(200, {"result": {"eventtime": 1.0, "status": {name: status[name] for name in names if name in status}}})
        if where == "POST /printer/print/start":
            name = json.loads(request.body()).get("filename")
            if name not in self.files:
                raise error(400, "Unable to open file")
            if self.stats["state"] in ("printing", "paused"):
                raise error(400, "SD busy")
            self.begin(name)
            raise Reply(200, {"result": "ok"})
        state = self.stats["state"]
        for action, allowed, after in (("pause", ("printing",), "paused"), ("resume", ("paused",), "printing"), ("cancel", ("printing", "paused"), "cancelled")):
            if where == "POST /printer/print/" + action:
                self.messages.append(action)
                if state not in allowed:
                    self.problem("%s while %s" % (action, state))
                if self.fault("refuses"):
                    raise error(400, self.fault("refuses"))
                self.stats["state"] = after
                raise Reply(200, {"result": "ok"})
