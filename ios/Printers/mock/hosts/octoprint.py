"""OctoPrint, and AstroBox, which is made from it.

From OctoPrint's documentation: https://docs.octoprint.org/en/master/api/version.html and .../api/files.html. What upstream
expects from AstroBox is in src/slic3r/Utils/AstroBox.cpp; its maker's API pages are gone.
"""
from server import Mock, Reply


class OctoPrint(Mock):
    product = "OctoPrint"

    def handle(self, request):
        if (request.header("X-Api-Key") or "") != self.options.get("key", ""):
            raise Reply(403, {"error": "You don't have the permission to access the requested resource. It is either read-protected or not readable by the server."})
        if request.method == "GET" and request.path == "/api/version":
            raise Reply(200, {"api": "0.1", "server": "1.10.2", "text": self.options.get("text", self.product + " 1.10.2")})
        if request.method == "POST" and request.path == "/api/files/local":
            if self.fault("full") == "early":
                raise Reply(413, "<html><body>Request Entity Too Large</body></html>", kind="text/html")
            file = request.multipart({"path", "select", "print", "userdata"}, "file")
            if self.fault("full"):
                raise Reply(500, {"error": "[Errno 28] No space left on device"})
            if self.fault("error"):
                raise Reply(500, {"error": "The upload could not be processed" if self.fault("error") is True else self.fault("error")})
            if request.fields.get("path"):
                self.problem("a folder nobody asked for: " + request.fields["path"])
            if request.fields.get("print") not in ("true", "false"):
                self.problem("print is not true or false")
            name = file["name"]
            if not name.endswith((".gcode", ".gco", ".g")):
                raise Reply(415, {"error": "Could not upload file, invalid type"})
            if self.fault("busy") == name:
                raise Reply(409, {"error": "Trying to overwrite file that is currently being printed"})
            if self.fault("renames"):
                name = name.replace(" ", "_")
            self.store(name, file)
            prints = request.fields.get("print") == "true" and not self.fault("busy")
            if prints:
                self.started = name
            raise Reply(201, {"files": {"local": {"name": name, "display": name, "path": name, "origin": "local"}}, "done": True,
                              "effectiveSelect": prints, "effectivePrint": prints})


class AstroBox(OctoPrint):
    product = "AstroBox"
