"""Elegoo's printers, which speak one of two protocols.

- The Centauri Carbon: https://github.com/cbd-tech/SDCP-Smart-Device-Control-Protocol-V3.0.0 and src/slic3r/Utils/ElegooLink.cpp.
- With "second", the Centauri Carbon 2: only from ElegooLink.cpp, because there is no public documentation.
"""
import hashlib
import json

from server import Mock, Reply, WebSocket

PART = 1024 * 1024


class Elegoo(Mock):
    usual_ports = {"serve_control": 3030}

    def __init__(self, options):
        self.part = None  # the file that is arriving
        super().__init__(options)

    def handle(self, request):
        (self.handle_second if self.options.get("second") else self.handle_first)(request)

    def add_part(self, identity, offset, total, md5, data):
        """Returns False when it does not fit to the parts before."""
        if offset == 0:
            self.part = {"identity": identity, "total": total, "md5": hashlib.md5(), "sha256": hashlib.sha256(), "size": 0}
        part = self.part
        if part is None or part["identity"] != identity or part["size"] != offset or part["total"] != total:
            self.problem("a part that does not fit")
            return False
        if len(data) != min(PART, total - offset):
            self.problem("a part with %d bytes" % len(data))
        part["md5"].update(data)
        part["sha256"].update(data)
        part["size"] += len(data)
        if part["size"] == total:
            if part["md5"].hexdigest() != md5.lower():
                self.problem("the checksum is wrong")
                return False
            self.store(identity[0], {"size": total, "sha256": part["sha256"].hexdigest()})
            self.part = None
        return True

    # --- Centauri Carbon

    def handle_first(self, request):
        where = request.method + " " + request.path
        if where == "GET /":
            raise Reply(200, "<html><head><title>ELEGOO Centauri Carbon</title></head></html>", kind="text/html")
        if where == "POST /uploadFile/upload":
            received = []
            # The data is needed for the MD5, so this reads the form a second time by hand.
            body = request.body()
            request.left, request.stream = len(body), Replay(body)
            file = request.multipart({"Check", "S-File-MD5", "Offset", "Uuid", "TotalSize"}, "File")
            start = body.index(b"application/octet-stream\r\n\r\n") + len(b"application/octet-stream\r\n\r\n")
            received = body[start:start + file["size"]]
            fields = request.fields
            if self.fault("full") and int(fields["Offset"]) >= self.fault("full"):
                raise Reply(200, {"code": "111111", "messages": [{"field": "common_field", "message": "-3"}], "data": None, "success": False})
            if fields["Check"] != "1" or len(fields["Uuid"]) != 36:
                self.problem("bad fields")
            if not self.add_part((file["name"], fields["Uuid"]), int(fields["Offset"]), int(fields["TotalSize"]), fields["S-File-MD5"], received):
                raise Reply(200, {"code": "111111", "messages": [{"field": "common_field", "message": "-2"}], "data": None, "success": False})
            raise Reply(200, {"code": "000000", "messages": None, "data": {}, "success": True})
        raise Reply(404, "Not found", kind="text/plain")

    def serve_control(self, connection):
        if self.options.get("second"):
            self.problem("the second model has no WebSocket here")
            return
        connection = WebSocket(self, connection, "/websocket")
        while True:
            message = json.loads(connection.receive())
            with self.lock:
                self.messages.append(message)
            data = message["Data"]
            if self.fault("mute"):
                continue
            answer = 0
            if data["Cmd"] == 128:
                name = data["Data"]["Filename"]
                answer = 1 if self.fault("busy") else 0 if name.startswith("/local/") and name[len("/local/"):] in self.files else 2
                if answer == 0:
                    self.started = name[len("/local/"):]
            connection.send({"Id": "", "Data": {"Cmd": data["Cmd"], "Data": {"Ack": answer}, "RequestID": data["RequestID"], "MainboardID": "1c73"},
                             "Topic": "sdcp/response/1c73"})
            if data["Cmd"] == 0:
                connection.send({"Status": {"CurrentStatus": [0]}, "MainboardID": "1c73", "Topic": "sdcp/status/1c73"})

    # --- Centauri Carbon 2

    def handle_second(self, request):
        where = request.method + " " + request.path
        if request.header("X-Token") != self.options.get("key", "123456"):
            raise Reply(401, {"error_code": 401, "message": "Invalid token"})
        if where == "GET /system/info":
            if request.query.get("X-Token") != request.header("X-Token"):
                self.problem("the code is not in the address, too")
            raise Reply(200, {"error_code": 0, "system_info": {"sn": "CC2SERIAL"}})
        if where == "PUT /upload":
            unit, _, place = request.header("Content-Range").partition(" ")
            span, _, total = place.partition("/")
            first, _, last = span.partition("-")
            if unit != "bytes" or int(last) - int(first) + 1 != request.length:
                self.problem("bad Content-Range " + request.header("Content-Range"))
            if self.fault("full") and int(first) >= self.fault("full"):
                request.body()
                raise Reply(200, {"error_code": 1009, "message": "Not enough space"})
            name = request.header("X-File-Name").encode("latin-1").decode("utf-8")
            if not self.add_part((name, ""), int(first), int(total), request.header("X-File-MD5"), request.body()):
                raise Reply(200, {"error_code": 1010, "message": "Bad part"})
            raise Reply(200, {"error_code": 0})


class Replay:
    def __init__(self, data):
        self.data = data

    def recv(self, count):
        data, self.data = self.data[:count], self.data[count:]
        return data

    rest = b""
