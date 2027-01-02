"""Creality's K1 and K2. There is no public documentation. From src/slic3r/Utils/CrealityPrint.cpp and the real answers in
tests/slic3rutils/test_creality_print.cpp.
"""
import json
import urllib.parse

from server import Mock, Reply, WebSocket


class Creality(Mock):
    usual_ports = {"serve_control": 9999}

    def handle(self, request):
        if self.options.get("key") and request.header("Authorization") != "Bearer " + self.options["key"]:
            raise Reply(401, {"code": 401, "message": "Unauthorized"})
        if request.method == "GET" and request.path == "/info":
            raise Reply(200, {"model": self.options.get("model", "F012"), "mac": "000000000000"})
        if request.method == "POST" and request.path.startswith("/upload/"):
            file = request.multipart({"path"}, "file")
            if self.fault("full"):
                raise Reply(500, {"code": 500, "message": "No space left on device"})
            name = urllib.parse.unquote(request.path[len("/upload/"):])
            if name != file["name"] or " " in name:
                self.problem("the names %s and %s" % (name, file["name"]))
            self.store(name, file)
            raise Reply(200, {"code": 200, "message": "OK"})

    def serve_control(self, connection):
        if self.fault("refuses"):
            return
        connection = WebSocket(self, connection, "/")
        connection.send({"cfsConnect": 0, "state": 0})
        connection.send({"ModeCode": "heart_beat"})
        while True:
            message = connection.receive()
            if message == "ok":
                continue
            message = json.loads(message)
            with self.lock:
                self.messages.append(message)
            if message.get("params", {}).get("reqGcodeFile"):
                folder = "/mnt/UDISK/printer_data/gcodes/"
                connection.send({"retGcodeFileInfo2": [{"path": folder + name, "name": name} for name in self.files]})
            command = message.get("params", {}).get("opGcodeFile", "")
            if command:
                name = command.rpartition("/")[2]
                if command != "printprt:/mnt/UDISK/printer_data/gcodes/" + name or name not in self.files:
                    self.problem("a start for a file that is not there: " + command)
                else:
                    self.started = name
                connection.send({"state": 1})
