"""Repetier-Server. From https://www.repetier-server.com/manuals/programming/API/index.html; /printer/job, which is not described
there, from src/slic3r/Utils/Repetier.cpp. The entries of /printer/list are those of the command listPrinter there, and that they
are in "data" is from the same file of upstream.

"printers" are slugs, or objects with "slug", "name" and what else an entry has: {"slug": "Delta", "name": "Delta 2", "online": 0}.
"refusal": 401 answers a wrong API key with this status instead of an error in a normal answer, and "list": "..." is all that
/printer/list says.
"""
from server import Mock, Reply


class Repetier(Mock):
    def handle(self, request):
        printers = [printer if isinstance(printer, dict) else {"active": True, "job": "none", "name": printer, "online": 1, "slug": printer}
                    for printer in self.options.get("printers", ["Delta"])]
        slugs = [printer["slug"] for printer in printers]
        if request.method == "GET" and request.path == "/printer/info":  # open to everybody, with the key
            raise Reply(200, {"apikey": self.options.get("key", ""), "name": "Repetier-Server", "software": "Repetier-Server", "version": "1.4.16",
                              "printers": printers})
        if (request.header("X-Api-Key") or "") != self.options.get("key", ""):
            raise Reply(self.options.get("refusal", 200), {"error": "Authorization required"})
        if request.method == "GET" and request.path == "/printer/list":
            raise Reply(200, self.options.get("list", {"data": printers}))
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
