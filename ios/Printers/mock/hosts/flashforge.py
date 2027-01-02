"""Flashforge's printers since the Adventurer 5M. There is no public documentation. From src/slic3r/Utils/Flashforge.cpp and
tests/slic3rutils/test_printhost.cpp.
"""
import base64
import json

from server import Mock, Reply


class Flashforge(Mock):
    def __init__(self, options):
        super().__init__(options)
        self.ports["8898"] = self.port

    def login(self, serial, code):
        if serial != self.options.get("serial") or code != self.options.get("key"):
            raise Reply(200, {"code": 1, "message": "Access code is different"})

    def handle(self, request):
        where = request.method + " " + request.path
        if where == "POST /detail":
            data = json.loads(request.body())
            self.login(data.get("serialNumber"), data.get("checkCode"))
            raise Reply(200, {"code": 0, "message": "Success",
                              "detail": {"name": "Workshop", "model": "Adventurer 5M Pro", "firmwareVersion": "3.1.3", "status": "ready"}})
        if where == "POST /uploadGcode":
            self.login(request.header("serialNumber"), request.header("checkCode"))
            for name in ("printNow", "levelingBeforePrint", "flowCalibration", "firstLayerInspection", "timeLapseVideo", "useMatlStation"):
                if request.header(name) not in ("true", "false"):
                    self.problem("the header %s is missing" % name)
            if base64.b64decode(request.header("materialMappings")) != b"[]" or not request.header("gcodeToolCnt").isdigit():
                self.problem("bad headers for the material station")
            file = request.multipart(set(), "gcodeFile")
            if int(request.header("fileSize")) != file["size"]:
                self.problem("the size in the header is wrong")
            if self.fault("full"):
                raise Reply(200, {"code": 1, "message": "Not enough space"})
            if self.fault("busy"):
                raise Reply(200, {"code": 1, "message": "Printer is busy"})
            self.store(file["name"], file)
            if request.header("printNow") == "true":
                self.started = file["name"]
            raise Reply(200, {"code": 0, "message": "Success"})
