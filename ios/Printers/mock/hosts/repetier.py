"""Repetier-Server. From https://www.repetier-server.com/manuals/programming/API/index.html; /printer/job, which is not described
there, from src/slic3r/Utils/Repetier.cpp.
"""
from server import Mock, Reply


class Repetier(Mock):
    def handle(self, request):
        slugs = self.options.get("printers", ["Delta"])
        if request.method == "GET" and request.path == "/printer/info":  # open to everybody, with the key
            raise Reply(200, {"apikey": self.options.get("key", ""), "name": "Repetier-Server", "software": "Repetier-Server", "version": "1.4.16",
                              "printers": [{"active": True, "name": slug, "online": 1, "slug": slug} for slug in slugs]})
        if (request.header("X-Api-Key") or "") != self.options.get("key", ""):
            raise Reply(200, {"error": "Authorization required"})
        if request.method == "GET" and request.path == "/printer/list":
            raise Reply(200, {"data": [{"active": True, "name": slug, "online": 1, "slug": slug} for slug in slugs]})
        for kind in ("model", "job"):
            if request.method == "POST" and request.path in ["/printer/%s/%s" % (kind, slug) for slug in slugs]:
                file = request.multipart({"a", "name", "group", "overwrite", "autostart"}, "filename")
                if request.fields.get("a") != "upload":
                    self.problem("no action")
                if self.fault("full"):
                    raise Reply(200, {"error": "No space left on device"})
                self.store(file["name"], file)
                if kind == "job":
                    if request.fields.get("autostart") != "true" or request.fields.get("name") != file["name"]:
                        self.problem("a job without autostart or name")
                    self.started = file["name"]
                raise Reply(200, {"ok": True})
