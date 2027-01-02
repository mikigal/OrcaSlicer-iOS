"""Small boards with an SD card: MKS Wi-Fi, ESP3D and Toshiba's FlashAir.

- MKS: from src/slic3r/Utils/MKS.cpp and https://github.com/makerbase-mks/MKS-WIFI (the G-code port 8080 and /upload).
- ESP3D: from src/slic3r/Utils/ESP3D.cpp and https://github.com/luc-github/ESP3D (/command and /upload_serial of version 2).
- FlashAir: https://flashair-developers.github.io/website/docs/api/upload.cgi.html and .../command.cgi.html.
"""
import re

from server import Cut, Mock, Reply


class MKS(Mock):
    usual_ports = {"serve_console": 8080}

    def handle(self, request):
        if request.method == "POST" and request.path == "/upload":
            file = request.hash_body()
            if self.fault("full"):
                raise Reply(200, {"err": 1})
            self.store(request.query["X-Filename"], file)
            raise Reply(200, {"err": 0})

    def serve_console(self, connection):
        buffer, selected = b"", None
        while True:
            while b"\n" not in buffer:
                data = connection.recv(4096)
                if not data:
                    raise Cut("console")
                buffer += data
            line, _, buffer = buffer.partition(b"\n")
            line = line.decode().strip()
            with self.lock:
                self.messages.append(line)
            if line == "M105":
                connection.sendall(b"T:25 /0 B:25 /0 T0:25 /0 T1:25 /0 @:0 B@:0\r\n")
            elif line.startswith("M23 "):
                selected = line[4:]
                if selected not in self.files:
                    self.problem("M23 for a file that is not there: " + selected)
                connection.sendall(b"File opened\r\nFile selected\r\n")
            elif line == "M24":
                self.started = selected
            else:
                self.problem("unknown command " + line)
            if not self.fault("mute"):
                connection.sendall(b"ok\r\n")


class ESP3D(Mock):
    selected = None

    def handle(self, request):
        if request.method == "GET" and request.path == "/command":
            command = request.query.get("plain", "")
            self.messages.append(command)
            if command.startswith("M23 "):
                self.selected = command[4:]
                if self.selected not in self.files:
                    self.problem("M23 for a file that is not there: " + command)
            elif command == "M24":
                self.started = self.selected
            elif command != "M105":
                self.problem("unknown command " + command)
            raise Reply(200, "ok", kind="text/plain")
        if request.method == "POST" and request.path == "/upload_serial":
            file = request.multipart(set(), "file")
            if not re.fullmatch(r"[A-Za-z0-9_-]{1,8}\.[A-Za-z0-9]{1,3}", file["name"]):
                self.problem("the name can crash the printer: " + file["name"])
            if self.fault("full"):
                raise Reply(500, "SD card full", kind="text/plain")
            self.store(file["name"], file)
            raise Reply(200, '{"status":"Ok"}')


class FlashAir(Mock):
    def __init__(self, options):
        self.protected, self.folder_set = False, None
        super().__init__(options)

    def handle(self, request):
        if request.method == "GET" and request.path == "/command.cgi" and request.query == {"op": "118"}:
            raise Reply(200, "0" if self.fault("disabled") else "1", kind="text/plain")
        if request.path != "/upload.cgi":
            return
        if request.method == "GET":
            if request.query.get("WRITEPROTECT") == "ON":
                self.protected = True
            if "FTIME" in request.query and not re.fullmatch(r"0x[0-9a-fA-F]{8}", request.query["FTIME"]):
                self.problem("bad time " + request.query["FTIME"])
                raise Reply(200, "ERROR", kind="text/plain")
            if "UPDIR" in request.query:
                self.folder_set = request.query["UPDIR"]
            raise Reply(200, "SUCCESS", kind="text/plain")
        file = request.multipart(set(), "file")
        if not self.protected or self.folder_set != "/":
            self.problem("the card was not prepared")
        if self.fault("full"):
            raise Reply(200, "ERROR", kind="text/plain")
        self.store(file["name"], file)
        raise Reply(200, "<html><body>SUCCESS</body></html>", kind="text/html")
