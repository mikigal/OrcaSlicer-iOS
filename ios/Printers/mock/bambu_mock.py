#!/usr/bin/env python3
"""A pretended Bambu Lab printer in LAN mode: MQTT 3.1.1 over TLS, FTP with implicit TLS and a camera, on this Mac only.

    bambu_mock.py                                  free ports, runs until Ctrl-C
    bambu_mock.py --model P1S --mqtt-port 18883 --ftps-port 10990 --fault full
    bambu_mock.py --announce                       also announces itself, so that the app in the simulator finds it
    bambu_mock.py --control                        for tests: orders as JSON lines on stdin, see Control

It follows the sources named in ios/Printers/Bambu/README.md and is strict: what a client does against them lands in
"problems". The FTP side behaves like vsftpd, which the X1 is said to use. Where the sources are silent, the mock picks the
behaviour that is hardest for a client. So it proves that our client is careful, not that a real printer agrees.

Python's standard library only, and the openssl command for a certificate that exists only while the mock runs.
"""
import argparse
import copy
import hashlib
import json
import os
import re
import select
import shutil
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

# Nothing is left behind in the folder of the sources.
sys.dont_write_bytecode = True
import bambu_camera
import bambu_machine

FAULTS = {
    "silent": "keeps connections open and says nothing more, as after a loss of power",
    "mute": "takes the access code, but sends no reports and no answers",
    "developer-mode-off": "shows its state and refuses orders",
    "refuse": "refuses orders for another reason",
    "refuse-late": "confirms the start of a print and then refuses it with an error in its state, because filament is being changed",
    "ignore": "confirms the start of a print and does not start",
    "unreadable": "starts a print and finds the file damaged",
    "others": "another program gets a refusal just before every answer",
    "slow": "takes its time for every answer, see --delay",
    "full": "the storage is full halfway through a file",
    "cut-upload": "the network breaks halfway through a file",
    "lose-bytes": "says that a file is complete although its end is missing",
    "late-confirmation": "takes two seconds to write a file",
    "no-rename": "its FTP server cannot rename files",
    "rename-denied": "its FTP server knows how to rename files and never does it",
    "cut-rename": "the network breaks after a file was renamed, before the answer",
    "hang-up": "breaks the connection when an order arrives",
    "no-storage": "no SD card",
    "no-session-reuse": "its FTP server does not know TLS sessions",
    **bambu_camera.FAULTS,
    **bambu_machine.FAULTS,
}

MODELS = {
    # name: product name, modules for get_version, how it reports, has an AMS
    "X1C": ("", [{"name": "ota", "project_name": "", "hw_ver": "OTA"}, {"name": "ap", "project_name": "", "hw_ver": "AP05"}], "full"),
    "X1E": ("", [{"name": "ota", "project_name": "", "hw_ver": "OTA"}, {"name": "ap", "project_name": "", "hw_ver": "AP02"}], "full"),
    "P1S": ("Bambu Lab P1S", [{"name": "ota", "project_name": "C12", "product_name": "Bambu Lab P1S", "hw_ver": "OTA"},
                              {"name": "esp32", "project_name": "C12", "product_name": "", "hw_ver": "AP04"}], "changes"),
    "A1": ("Bambu Lab A1", [{"name": "ota", "project_name": "N2S", "product_name": "Bambu Lab A1", "hw_ver": "OTA"},
                            {"name": "esp32", "project_name": "N2S", "product_name": "", "hw_ver": "AP05"}], "changes"),
    "P2S": ("Bambu Lab P2S", [{"name": "ota", "product_name": "Bambu Lab P2S", "hw_ver": "N/A"}], "full"),
    "H2D": ("Bambu Lab H2D", [{"name": "ota", "product_name": "Bambu Lab H2D", "hw_ver": "N/A"}], "no-msg"),
}


# What the printers call their models when they announce themselves, as in resources/printers.
CODES = {"X1C": "BL-P001", "X1E": "C13", "P1S": "C12", "A1": "N2S", "P2S": "N7", "H2D": "O1D"}


class Printer:
    """What both servers share: the state, the files, the faults and the record of what arrived."""

    def __init__(self, options):
        self.options = options
        self.lock = threading.RLock()
        self.faults = set(options.fault)
        self.directory = tempfile.mkdtemp(prefix="bambu-mock-")
        self.storage = os.path.join(self.directory, "storage")
        os.mkdir(self.storage)
        self.problems, self.orders, self.uploads = [], [], []
        self.counts = {"logins": 0, "refused_logins": 0, "pushall": 0, "handshakes_failed": 0, "resumed": 0, "disconnects": 0, "aborted": 0, "pings": 0, "ftp_logins": 0,
                       "camera_logins": 0, "camera_refused": 0, "camera_pings": 0, "camera_goodbyes": 0}
        self.clients, self.viewers = [], []
        self.job = None
        self.paused = threading.Event()
        self.stop = threading.Event()
        # What a print that ends early gives as the reason: that somebody stopped it.
        self.reason = 0x0300400C
        self.style = MODELS[options.model][2]
        self.machine = bambu_machine.Machine(self, options.model, locked=self.has("developer-mode-off"))
        # Of each nozzle, by the printer's number, what it has and what it shall get. The lower half of `extruders` says which one is in use.
        self.nozzles = [[25.5, 0.0], [31.0, 0.0]][:self.machine.model.nozzles]
        self.extruders = self.machine.model.nozzles
        self.state = self.first_state()
        self.sent = copy.deepcopy(self.state)
        self.new_certificate()

    # --- Certificate

    def new_certificate(self):
        """One made out to the serial number and signed by somebody else, as on the real printers."""
        folder = tempfile.mkdtemp(dir=self.directory)
        path = lambda name: os.path.join(folder, name)
        openssl = "/usr/bin/openssl" if os.path.exists("/usr/bin/openssl") else shutil.which("openssl")
        run = lambda *arguments: subprocess.run([openssl, *arguments], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, cwd=folder)
        run("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem", "-days", "30", "-subj", "/CN=Mock Printer CA")
        run("req", "-newkey", "rsa:2048", "-nodes", "-keyout", "leaf.key", "-out", "leaf.csr", "-subj", "/CN=" + self.options.serial)
        run("x509", "-req", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial", "-out", "leaf.pem", "-days", "30")
        with open(path("chain.pem"), "w") as chain:
            for name in ("leaf.pem", "ca.pem"):
                with open(path(name)) as part:
                    chain.write(part.read())
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(path("chain.pem"), path("leaf.key"))
        self.context = context
        with open(path("leaf.pem")) as leaf:
            digest = hashlib.sha256(ssl.PEM_cert_to_DER_cert(leaf.read())).hexdigest().upper()
        self.fingerprint = ":".join(digest[i:i + 2] for i in range(0, 64, 2))

    def secure(self, connection):
        try:
            connection.settimeout(20)
            secured = self.context.wrap_socket(connection, server_side=True)
            if secured.session_reused:
                self.count("resumed")
            return secured
        except (OSError, ssl.SSLError):
            self.count("handshakes_failed")
            connection.close()
            return None

    # --- Record

    def problem(self, text):
        with self.lock:
            self.problems.append(text)

    def count(self, name):
        with self.lock:
            self.counts[name] += 1

    def has(self, fault):
        return fault in self.faults

    def record(self):
        with self.lock:
            files = {}
            for name in sorted(os.listdir(self.storage)):
                with open(os.path.join(self.storage, name), "rb") as file:
                    data = file.read()
                files[name] = {"size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
            return {"problems": list(self.problems), "orders": list(self.orders), "uploads": list(self.uploads), "files": files,
                    "counts": dict(self.counts), "state": self.state["gcode_state"], "machine": self.machine.record(), "clients": len(self.clients), "viewers": len(self.viewers)}

    # --- State

    def first_state(self):
        def tray(number, **values):
            return {"id": str(number), **values}

        def filament(kind, color, index):
            return {"tray_type": kind, "tray_color": color, "tray_info_idx": index, "tray_sub_brands": "", "remain": -1,
                    "nozzle_temp_min": "190", "nozzle_temp_max": "240", "tag_uid": "0000000000000000"}

        state = {
            "gcode_state": "IDLE", "print_error": 0, "mc_percent": 0, "mc_remaining_time": 0, "mc_print_stage": "1", "stg": [], "stg_cur": -1,
            "layer_num": 0, "total_layer_num": 0, "subtask_name": "", "gcode_file": "", "gcode_file_prepare_percent": "0", "project_id": "", "profile_id": "",
            "task_id": "", "subtask_id": "", "print_type": "", "nozzle_temper": 25.5, "nozzle_target_temper": 0.0, "bed_temper": 24.0, "bed_target_temper": 0.0,
            "chamber_temper": 5.0 if self.options.model == "P1S" else 27.0, "wifi_signal": "-45dBm", "sdcard": not self.has("no-storage"), "hms": [],
            "ipcam": bambu_camera.state(self.options.model, self.faults),
            "online": {"ahb": False, "rfid": False, "version": 7}, "upgrade_state": {"status": "IDLE", "progress": "0", "err_code": 0, "dis_state": 0},
            "ams": {
                "ams": [{"id": "0", "humidity": "4", "humidity_raw": "31", "temp": "22.7", "tray": [
                    # A spool of Bambu Lab, with a chip.
                    tray(0, **{**filament("PLA", "1E90FFFF", "GFA00"), "tray_sub_brands": "PLA Basic", "remain": 62, "tag_uid": "A1B2C3D400000100"}),
                    tray(1, **filament("PETG", "000000FF", "GFG99")),
                    # A spool the printer knows nothing about, and an empty place.
                    tray(2, tray_type="", tray_color="00000000", tray_info_idx=""),
                    tray(3),
                ]}],
                "calibrate_remain_flag": True, "ams_exist_bits": "1", "tray_exist_bits": "7", "tray_is_bbl_bits": "7", "tray_now": "255", "tray_tar": "255", "version": 4,
            },
            "vt_tray": tray(254, **filament("TPU", "FF0000FF", "GFU99")),
        }
        if self.machine.model.info:
            state["ams"]["ams"][0]["info"] = self.machine.model.info
        state.update(self.machine.state())
        if self.machine.is_new:
            state["device"] = {"bed_temp": 24, "ctc": {"state": 0, "info": {"temp": 27}}, **self.machine.device()}
        if self.options.model == "H2D":
            state["ams"]["ams"].append({"id": "128", "info": "1104", "humidity": "4", "temp": "0.0", "tray": [tray(0, **filament("PA", "FFFFFFFF", "GFN99"))]})
            state["ams"]["ams"][0]["info"] = "1003"
            state["ams"]["ams_exist_bits"] = "11"
            state["ams"]["tray_exist_bits"] = "10007"
            state["vir_slot"] = [tray(254, **filament("PLA", "00FF00FF", "GFL99")), tray(255, tray_type="", tray_color="00000000", tray_info_idx="")]
            del state["vt_tray"]
            del state["chamber_temper"]
        self.put_temperatures(state)
        return state

    def put_temperatures(self, state):
        """The one of the nozzle in use, and on newer models all of them, packed in numbers."""
        used = self.extruders >> 4 & 15
        state["nozzle_temper"], state["nozzle_target_temper"] = self.nozzles[used if used < len(self.nozzles) else 0]
        if "device" in state:
            pack = lambda now, target: int(target) << 16 | int(now)
            device = copy.deepcopy(state["device"])
            device["bed_temp"] = pack(state["bed_temper"], state["bed_target_temper"])
            device["ctc"]["info"]["temp"] = pack(state.get("chamber_temper", 27), state.get("ctt", 0))
            device["extruder"] = {"state": self.extruders, "info": [{"id": n, "temp": pack(*values), "hnow": n} for n, values in enumerate(self.nozzles)]}
            state["device"] = device

    def heat(self, nozzle, **values):
        with self.lock:
            self.nozzles[nozzle] = [values.get("now", self.nozzles[nozzle][0]), float(values.get("target", self.nozzles[nozzle][1]))]
            self.change()

    def change(self, **values):
        """Changes the state and tells everybody, each model in its own way."""
        with self.lock:
            # A print uses the first one.
            for name, place in (("nozzle_temper", 0), ("nozzle_target_temper", 1)):
                if name in values:
                    self.nozzles[0][place] = values.pop(name)
            self.state.update(copy.deepcopy(values))
            self.put_temperatures(self.state)
            if self.style == "changes":
                changes = difference(self.state, self.sent)
                self.sent = copy.deepcopy(self.state)
                if self.has("pieces"):
                    for name, value in changes.items():
                        self.publish({"print": {name: value, "command": "push_status", "msg": 1, "sequence_id": "2021"}})
                elif changes:
                    self.publish({"print": {**changes, "command": "push_status", "msg": 1, "sequence_id": "2021"}})
            else:
                self.publish(self.full())

    def drop(self):
        for client in list(self.clients):
            client.close()

    def full(self):
        message = {**copy.deepcopy(self.state), "command": "push_status", "sequence_id": "2021"}
        if self.style != "no-msg":
            message["msg"] = 0
        return {"print": message}

    def publish(self, message):
        if self.has("mute") or self.has("silent"):
            return
        for client in list(self.clients):
            client.publish(message)

    # --- Printing

    def start(self, order):
        self.stop.clear()
        self.paused.clear()
        self.job = threading.Thread(target=self.run, args=(order,), daemon=True)
        self.job.start()

    def wait(self, ticks=1):
        """False when the print was stopped."""
        for _ in range(ticks):
            time.sleep(self.options.tick)
            while self.paused.is_set() and not self.stop.is_set():
                time.sleep(self.options.tick)
        return not self.stop.is_set()

    def run(self, order):
        path = os.path.join(self.storage, order["url"][len("ftp:///"):])
        name, layers = order["subtask_name"], self.options.layers
        # The X1 unpacks the file first.
        inside = "/data/" + order["param"] if self.options.model == "X1C" else os.path.basename(path)
        self.change(gcode_state="PREPARE", print_error=0, subtask_name=name, gcode_file=inside, gcode_file_prepare_percent="40", mc_percent=0, layer_num=0,
                    total_layer_num=0, print_type="local", stg_cur=-1)
        self.wait()
        try:
            if self.has("unreadable"):
                raise zipfile.BadZipFile()
            with zipfile.ZipFile(path) as archive:
                if archive.testzip() or not archive.read(order["param"]):
                    raise zipfile.BadZipFile()
        except (OSError, KeyError, zipfile.BadZipFile):
            return self.change(gcode_state="FAILED", print_error=0x05004003)
        hot = dict(nozzle_temper=120.0, nozzle_target_temper=220.0, bed_temper=40.0, bed_target_temper=55.0)
        self.change(gcode_state="RUNNING", gcode_file_prepare_percent="100", stg_cur=2, total_layer_num=layers, mc_remaining_time=layers, **hot)
        stages = ([1] if order["bed_leveling"] else []) + ([8] if order["flow_cali"] else [])
        for stage in stages:
            if not self.wait(2):
                return self.canceled()
            self.change(stg_cur=stage)
        if not self.wait(2):
            return self.canceled()
        hot = dict(nozzle_temper=220.0, nozzle_target_temper=220.0, bed_temper=55.0, bed_target_temper=55.0)
        for layer in range(1, layers + 1):
            self.change(stg_cur=0, layer_num=layer, mc_percent=layer * 100 // layers, mc_remaining_time=layers - layer, **hot)
            if not self.wait():
                return self.canceled()
        self.change(gcode_state="FINISH", mc_percent=100, mc_remaining_time=0, nozzle_temper=180.0, nozzle_target_temper=0.0, bed_temper=50.0, bed_target_temper=0.0)

    def canceled(self):
        reason, self.reason = self.reason, 0x0300400C
        self.change(gcode_state="FAILED", print_error=reason, stg_cur=-1, nozzle_temper=180.0, nozzle_target_temper=0.0, bed_temper=50.0, bed_target_temper=0.0)

    def is_printing(self):
        return self.state["gcode_state"] in ("PREPARE", "RUNNING", "PAUSE", "SLICING")

    # --- Orders

    def take(self, message, answer):
        """Checks an order and carries it out. `answer` sends to the topic for reports."""
        if not isinstance(message, dict) or len(message) != 1:
            return self.problem("a message has to have exactly one section")
        section, order = next(iter(message.items()))
        command = order.get("command")
        if not isinstance(order.get("sequence_id"), str) or not order["sequence_id"].isdigit():
            return self.problem(f"{command}: sequence_id has to be a text with a number")
        if self.has("slow"):
            time.sleep(self.options.delay)
        if (section, command) == ("pushing", "pushall"):
            self.count("pushall")
            if order.get("version") != 1 or order.get("push_target") != 1:
                self.problem("pushall without version and push_target")
            with self.lock:
                self.sent = copy.deepcopy(self.state)
                return answer(self.full())
        if (section, command) == ("info", "get_version"):
            modules = [{"sn": self.options.serial if module["name"] == "ota" else "", "sw_ver": "01.08.02.00", **module} for module in MODELS[self.options.model][1]]
            return answer({"info": {"command": "get_version", "sequence_id": order["sequence_id"], "module": modules}})
        by_hand = ("gcode_line", "print_speed", "set_nozzle_temp", "set_bed_temp", "set_ctt", "set_fan", "back_to_center", "xyz_ctrl", "set_extrusion_length")
        if (section, command) != ("system", "ledctrl") and (section != "print" or command not in ("pause", "resume", "stop", "project_file", *by_hand)):
            return self.problem(f"unknown order {section}.{command}")

        with self.lock:
            self.orders.append(order)
        if self.has("hang-up"):
            return self.drop()
        if self.has("others"):
            answer({section: {**order, "sequence_id": "20017", "result": "fail", "reason": "meant for somebody else"}})
        reply = lambda result, reason, **more: answer({section: {**order, "result": result, "reason": reason, **more}})
        if self.has("developer-mode-off"):
            return reply("failed", "mqtt message verify failed", err_code=0x0502400B)
        if self.has("refuse"):
            return reply("fail", "", err_code=0x05004005)
        if self.machine.take(section, order, reply):
            return None
        if command == "project_file":
            if not self.check(order):
                return reply("fail", "wrong parameters")
            if self.is_printing():
                return reply("fail", "", err_code=0x05004004)
            reply("success", "success")
            if self.has("refuse-late"):
                self.change(print_error=0x0502400D)
            elif not self.has("ignore"):
                self.start(order)
            return None
        if order.get("param") != "":
            self.problem(f"{command} without an empty param")
        reply("success", "success")
        state = self.state["gcode_state"]
        if command == "pause" and state == "RUNNING":
            self.paused.set()
            self.change(gcode_state="PAUSE", stg_cur=16)
        elif command == "resume" and state == "PAUSE":
            self.change(gcode_state="RUNNING", stg_cur=0, print_error=0)
            self.paused.clear()
        elif command == "stop" and self.is_printing():
            self.stop.set()
        return None

    def check(self, order):
        """Names and types of project_file, as the community notes and Bambu Studio's own structures have them."""
        before = len(self.problems)

        def expect(name, is_right, what):
            if name not in order or not is_right(order[name]):
                self.problem(f"project_file: {name} has to be {what}, but is {order.get(name)!r}")

        for name in ("project_id", "profile_id", "task_id", "subtask_id"):
            expect(name, lambda v: isinstance(v, str) and v.isdigit(), "a text with a number")
        for name in ("timelapse", "bed_leveling", "flow_cali", "vibration_cali", "layer_inspect", "use_ams"):
            expect(name, lambda v: isinstance(v, bool), "true or false")
        expect("param", lambda v: isinstance(v, str) and re.fullmatch(r"Metadata/plate_\d+\.gcode", v), "the G-code in the file")
        expect("subtask_name", lambda v: isinstance(v, str) and v, "a name")
        expect("bed_type", lambda v: v == "auto", "auto")
        expect("md5", lambda v: isinstance(v, str), "a text")
        expect("url", lambda v: isinstance(v, str) and v.startswith("ftp:///") and v.endswith(".3mf"), "ftp:///name.3mf")
        expect("ams_mapping", lambda v: isinstance(v, list) and v and all(type(x) is int for x in v), "a list of numbers")
        expect("ams_mapping2", lambda v: isinstance(v, list) and all(isinstance(x, dict) and set(x) == {"ams_id", "slot_id"} for x in v), "a list of places")
        if len(self.problems) > before:
            return False
        mapping, places = order["ams_mapping"], order["ams_mapping2"]
        if len(mapping) != len(places):
            self.problem("ams_mapping and ams_mapping2 have different lengths")
        for tray, place in zip(mapping, places):
            ams, slot = place["ams_id"], place["slot_id"]
            # Not used, or the spool holder; a place in an AMS; an AMS for one spool.
            right = [ams in (254, 255)] if tray == -1 else [ams == tray // 4 and slot == tray % 4] if tray < 128 else [ams == tray and slot == 0]
            if not all(right):
                self.problem(f"ams_mapping says {tray} and ams_mapping2 {place}")
        if order.get("bed_levelling") is not order["bed_leveling"] or order.get("auto_bed_leveling") != int(order["bed_leveling"]):
            self.problem("the fields about levelling the bed do not agree")
        if order.get("extrude_cali_flag") != int(order["flow_cali"]):
            self.problem("the fields about calibrating the flow do not agree")
        if order["use_ams"] != any(tray >= 0 for tray in mapping):
            self.problem("use_ams does not fit ams_mapping")
        return len(self.problems) == before


def difference(new, old):
    """What changed, as Bambu Lab's format has it: objects only with their changes, lists always whole."""
    result = {}
    for key, value in new.items():
        if key in old and isinstance(value, dict) and isinstance(old[key], dict):
            inner = difference(value, old[key])
            if inner:
                result[key] = inner
        elif key not in old or old[key] != value:
            result[key] = copy.deepcopy(value)
    return result


class Broker:
    """MQTT 3.1.1, the part that one printer needs. http://docs.oasis-open.org/mqtt/mqtt/v3.1.1/os/mqtt-v3.1.1-os.html"""

    def __init__(self, printer, connection):
        self.printer, self.connection = printer, connection
        # Python 3.9 breaks a TLS connection that one thread reads while another one writes.
        self.connection_lock = threading.Lock()
        self.is_subscribed = False
        # The client has cut the connection without closing it. Whoever reads or writes first gets to know.
        self.was_cut = False
        self.report = f"device/{printer.options.serial}/report"
        self.request = f"device/{printer.options.serial}/request"

    def read(self, count):
        data = b""
        while len(data) < count:
            if not self.connection.pending() and not select.select([self.connection], [], [], self.connection.gettimeout())[0]:
                raise socket.timeout
            with self.connection_lock:
                part = self.connection.recv(count - len(data))
            if not part:
                raise EOFError
            data += part
        return data

    def packet(self):
        first = self.read(1)[0]
        length = shift = 0
        while True:
            byte = self.read(1)[0]
            length |= (byte & 127) << shift
            if byte < 128:
                break
            shift += 7
            if shift > 21:
                raise ValueError("length of a packet")
        return first >> 4, first & 15, self.read(length)

    def send(self, kind, payload, flags=0):
        length, head = len(payload), bytes([kind << 4 | flags])
        while True:
            length, byte = length >> 7, length & 127
            head += bytes([byte | (128 if length else 0)])
            if not length:
                break
        try:
            with self.connection_lock:
                self.connection.sendall(head + payload)
        except ConnectionResetError:
            self.was_cut = True
        except OSError:
            pass

    def publish(self, message):
        if self.is_subscribed:
            topic = self.report.encode()
            self.send(3, struct.pack(">H", len(topic)) + topic + json.dumps(message).encode())

    @staticmethod
    def text(data, at):
        length = struct.unpack_from(">H", data, at)[0]
        value = data[at + 2:at + 2 + length]
        if len(value) != length:
            raise ValueError("length of a text")
        return value.decode(), at + 2 + length

    def serve(self):
        try:
            if not self.login():
                return
            with self.printer.lock:
                self.printer.clients.append(self)
            while self.printer.has("silent") or self.handle(*self.packet()):
                if self.printer.has("silent"):
                    time.sleep(0.05)
        except ConnectionResetError:
            self.was_cut = True
        except (EOFError, OSError):
            pass
        except (ValueError, IndexError, struct.error, UnicodeDecodeError) as error:
            self.printer.problem(f"MQTT: broken packet: {error}")
        finally:
            if self.was_cut:
                self.printer.count("aborted")
            self.close()

    def close(self):
        with self.printer.lock:
            if self in self.printer.clients:
                self.printer.clients.remove(self)
        try:
            self.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        self.connection.close()

    def login(self):
        kind, flags, data = self.packet()
        if kind != 1 or flags:
            raise ValueError("the first packet has to be CONNECT")
        name, at = self.text(data, 0)
        level, connect_flags, keep_alive = struct.unpack_from(">BBH", data, at)
        if (name, level) != ("MQTT", 4):
            raise ValueError("not MQTT 3.1.1")
        if connect_flags != 0b11000010:
            raise ValueError("CONNECT needs a user, a password and a clean session, and no will")
        client, at = self.text(data, at + 4)
        user, at = self.text(data, at)
        password, at = self.text(data, at)
        if at != len(data) or not client or not keep_alive:
            raise ValueError("CONNECT")
        self.printer.count("logins")
        if self.printer.has("slow"):
            time.sleep(self.printer.options.delay)
        if (user, password) != ("bblp", self.printer.options.code):
            self.printer.count("refused_logins")
            self.send(2, b"\0\5")
            return False
        # A client that stays silent for longer is gone, says the standard.
        self.connection.settimeout(keep_alive * 1.5)
        self.send(2, b"\0\0")
        return True

    def handle(self, kind, flags, data):
        if kind == 3:
            topic, at = self.text(data, 0)
            quality = flags >> 1 & 3
            if quality > 1 or flags & 1:
                raise ValueError("PUBLISH: only quality 0 and 1, and nothing to keep")
            if quality:
                identifier = data[at:at + 2]
                if identifier == b"\0\0":
                    raise ValueError("PUBLISH without a number")
                at += 2
                self.send(4, identifier)
            if topic != self.request:
                self.printer.problem(f"message to {topic}")
                return True
            if not self.printer.has("mute"):
                self.printer.take(json.loads(data[at:].decode()), self.publish)
            return True
        if kind == 8:
            if flags != 2:
                raise ValueError("SUBSCRIBE flags")
            topic, at = self.text(data, 2)
            if at + 1 != len(data) or data[at] > 1:
                raise ValueError("SUBSCRIBE")
            self.is_subscribed = topic == self.report
            self.send(9, data[:2] + bytes([data[at]]))
            return True
        if kind == 12 and not data:
            self.printer.count("pings")
            if self.printer.has("silent-at-ping"):
                self.printer.faults.add("silent")
                return True
            if self.printer.has("gone-at-ping"):
                return False
            if self.printer.has("starts-at-ping"):
                self.printer.change(gcode_state="RUNNING", stg_cur=2)
            self.send(13, b"")
            return True
        if kind == 14 and not data:
            self.printer.count("disconnects")
            return False
        raise ValueError(f"unexpected packet {kind}")


class FileServer:
    """FTP with TLS from the first byte, in the manner of vsftpd with ssl_enable, force_local_data_ssl and require_ssl_reuse."""

    def __init__(self, printer, connection):
        self.printer, self.connection = printer, connection
        self.user, self.is_in, self.is_protected, self.is_binary, self.has_buffer = None, False, False, False, False
        self.passive, self.renamed = None, None

    def reply(self, text):
        if self.printer.has("slow"):
            time.sleep(self.printer.options.delay)
        self.connection.sendall((text + "\r\n").encode())

    def serve(self):
        try:
            # More than one line, which the standard allows.
            self.reply("220-Welcome to\r\n the mock\r\n220 printer")
            with self.connection.makefile("rb") as lines:
                for line in lines:
                    if not line.endswith(b"\r\n"):
                        self.printer.problem("FTP: a command has to end with CR and LF")
                    command, _, argument = line.decode().rstrip("\r\n").partition(" ")
                    if not self.handle(command.upper(), argument):
                        break
        except (OSError, ValueError):
            pass
        finally:
            if self.passive:
                self.passive.close()
            self.connection.close()

    def path(self, name):
        name = name.lstrip("/")
        if not name or "/" in name or name.startswith("."):
            self.printer.problem(f"FTP: unexpected path {name!r}")
            return None
        return os.path.join(self.printer.storage, name)

    def handle(self, command, argument):
        if command == "QUIT":
            self.reply("221 Goodbye.")
            return False
        if command == "USER":
            self.user = argument
            self.reply("331 Please specify the password.")
            return True
        if command == "PASS":
            self.is_in = (self.user, argument) == ("bblp", self.printer.options.code)
            self.printer.count("ftp_logins")
            self.reply("230 Login successful." if self.is_in else "530 Login incorrect.")
            return True
        if not self.is_in:
            self.reply("530 Please login with USER and PASS.")
            return True
        handler = getattr(self, "do_" + command.lower(), None)
        if not handler or (command in ("RNFR", "RNTO") and self.printer.has("no-rename")):
            self.reply("500 Unknown command.")
            return True
        return handler(argument) is not False

    def do_pbsz(self, argument):
        self.has_buffer = argument == "0"
        self.reply("200 PBSZ set to 0.")

    def do_prot(self, argument):
        if not self.has_buffer:
            self.printer.problem("FTP: PROT before PBSZ")
            return self.reply("503 PROT needs PBSZ first.")
        self.is_protected = argument == "P"
        self.reply("200 PROT now Private." if self.is_protected else "200 PROT now Clear.")

    def do_type(self, argument):
        self.is_binary = argument == "I"
        self.reply("200 Switching to Binary mode." if self.is_binary else "200 Switching to ASCII mode.")

    def do_pasv(self, argument):
        if self.passive:
            self.passive.close()
        self.passive = socket.create_server(("127.0.0.1", 0))
        self.passive.settimeout(20)
        port = self.passive.getsockname()[1]
        # An address that leads nowhere, as behind a router. Clients must use the one they know.
        self.reply(f"227 Entering Passive Mode (0,0,0,0,{port >> 8},{port & 255}).")

    def do_size(self, argument):
        path = self.path(argument)
        if not self.is_binary or not path or not os.path.exists(path):
            return self.reply("550 Could not get file size.")
        self.reply(f"213 {os.path.getsize(path)}")

    def do_dele(self, argument):
        path = self.path(argument)
        if not path or not os.path.exists(path):
            return self.reply("550 Delete operation failed.")
        os.remove(path)
        self.reply("250 Delete operation successful.")

    def do_rnfr(self, argument):
        path = self.path(argument)
        if self.printer.has("rename-denied"):
            return self.reply("550 Permission denied.")
        self.renamed = path if path and os.path.exists(path) else None
        self.reply("350 Ready for RNTO." if self.renamed else "550 RNFR command failed.")

    def do_rnto(self, argument):
        path = self.path(argument)
        if not self.renamed:
            return self.reply("503 RNFR required first.")
        # The file system of an SD card may refuse to replace a file.
        if not path or os.path.exists(path):
            return self.reply("550 Rename failed.")
        os.rename(self.renamed, path)
        self.renamed = None
        if self.printer.has("cut-rename"):
            self.break_off(self.connection)
            return False
        return self.reply("250 Rename successful.")

    def do_stor(self, argument):
        printer, path = self.printer, self.path(argument)
        if not self.is_protected:
            printer.problem("FTP: STOR without a protected connection")
            return self.reply("522 Data connections must be encrypted.")
        if not self.passive:
            return self.reply("425 Use PORT or PASV first.")
        if not self.is_binary:
            printer.problem("FTP: STOR in ASCII mode")
        if not path or printer.has("no-storage"):
            return self.reply("553 Could not create file.")
        listener, self.passive = self.passive, None
        try:
            # vsftpd takes the connection now and encrypts it only after it has said so.
            connection, _ = listener.accept()
            listener.close()
            file = open(path, "wb")
            self.reply("150 Ok to send data.")
            return self.receive(connection, file, path)
        except socket.timeout:
            return self.reply("425 Failed to establish connection.")

    @staticmethod
    def break_off(connection):
        """Ends a connection as a broken network does, without the end of TLS and of TCP."""
        connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        socket.socket.close(connection)

    def receive(self, connection, file, path):
        printer = self.printer
        data = printer.secure(connection)
        if not data or not (data.session_reused or printer.has("no-session-reuse")):
            printer.problem("FTP: the data connection did not take up the TLS session")
            return self.reply("522 SSL connection failed; session reuse required: see require_ssl_reuse option in vsftpd.conf man page")
        size, half = 0, printer.options.half
        with file:
            while True:
                try:
                    part = data.recv(16384)
                except ssl.SSLError:
                    return self.reply("426 Failure reading network stream.")
                except OSError:
                    part = b""
                # vsftpd takes a connection that just ends for the end of the file (strict_ssl_read_eof is off).
                if not part:
                    break
                size += len(part)
                file.write(part)
                if printer.options.data_rate:
                    time.sleep(len(part) / printer.options.data_rate)
                if size > half and printer.has("cut-upload"):
                    self.break_off(data)
                    self.break_off(self.connection)
                    return False
                if size > half and printer.has("full"):
                    data.close()
                    return self.reply("552 Requested file action aborted. Exceeded storage allocation.")
            if printer.has("lose-bytes"):
                file.truncate(size - 1)
        data.close()
        if printer.has("late-confirmation"):
            time.sleep(2)
        with printer.lock:
            printer.uploads.append({"name": os.path.basename(path), "size": size})
        self.reply("226 Transfer complete.")
        return None


def serve(printer, port, handler):
    """Listens on this Mac only and returns the port."""
    listener = socket.create_server(("127.0.0.1", port))

    def accept():
        while True:
            connection, _ = listener.accept()
            threading.Thread(target=run, args=(connection,), daemon=True).start()

    def run(connection):
        if printer.has("silent"):
            time.sleep(60)
            return
        secured = printer.secure(connection)
        if secured:
            handler(printer, secured).serve()

    threading.Thread(target=accept, daemon=True).start()
    return listener.getsockname()[1]


def announce(printer, ports):
    """Sends what a real printer sends to everybody every few seconds (community notes). Here it goes to the group of SSDP on the
    loopback interface, so nobody outside of this Mac hears it. It never says goodbye. The address has no port, as on a real
    printer, so a client has to know the ports of this mock."""
    options = printer.options
    lines = ["NOTIFY * HTTP/1.1", "HOST: 239.255.255.250:1900", "Server: UPnP/1.0", "Location: 127.0.0.1", "NT: urn:bambulab-com:device:3dprinter:1",
             "USN: " + options.serial, "Cache-Control: max-age=1800", "DevModel.bambu.com: " + CODES[options.model], "DevName.bambu.com: " + options.name,
             "DevSignal.bambu.com: -44", "DevConnect.bambu.com: lan", "DevBind.bambu.com: free", "Devseclink.bambu.com: secure",
             "DevVersion.bambu.com: 01.07.00.00", "", ""]
    message = "\r\n".join(lines).encode()
    sender = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sender.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton("127.0.0.1"))

    def repeat():
        while True:
            for port in ports:
                sender.sendto(message, ("239.255.255.250", port))
            time.sleep(2)

    threading.Thread(target=repeat, daemon=True).start()


def control(printer):
    """Orders of a test, one JSON object in each line, each with one line as the answer:

    {"do": "record"}                              what arrived, and the files with their SHA-256
    {"do": "fault", "name": "full", "on": true}
    {"do": "certificate"}                         another certificate from now on
    {"do": "drop"}                                breaks all MQTT connections
    {"do": "pause", "error": 117473297, "stage": 6}    the printer pauses by itself
    {"do": "fail", "error": 50348044}                  the print fails
    {"do": "publish", "text": "..."}              any message on the topic for reports
    {"do": "camera"}                              tells again what the faults say about the camera
    {"do": "change", "values": {"stg_cur": 13}}   the state changes, and the printer tells it
    {"do": "air", "mode": 1}                      the air of the chamber goes into another mode
    {"do": "nozzles", "state": 274}               another nozzle is in use, or is being changed
    """
    for line in sys.stdin:
        order = json.loads(line)
        kind, answer = order["do"], {}
        if kind == "record":
            answer = printer.record()
        elif kind == "fault":
            (printer.faults.add if order["on"] else printer.faults.discard)(order["name"])
        elif kind == "certificate":
            printer.new_certificate()
            answer = {"fingerprint": printer.fingerprint}
        elif kind == "drop":
            printer.drop()
        elif kind == "pause":
            printer.paused.set()
            printer.change(gcode_state="PAUSE", print_error=order["error"], stg_cur=order["stage"])
        elif kind == "fail":
            printer.reason = order["error"]
            printer.stop.set()
        elif kind == "camera":
            printer.change(ipcam=bambu_camera.state(printer.options.model, printer.faults))
        elif kind == "change":
            printer.change(**order["values"])
        elif kind == "air":
            printer.machine.mode = order["mode"]
            printer.machine.tell()
        elif kind == "nozzles":
            printer.extruders = order["state"]
            printer.change()
        elif kind == "publish":
            for client in list(printer.clients):
                topic = client.report.encode()
                client.send(3, struct.pack(">H", len(topic)) + topic + order["text"].encode("latin-1"))
        print(json.dumps(answer), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
                                     epilog="faults:\n" + "\n".join(f"  {name:20} {text}" for name, text in FAULTS.items()))
    parser.add_argument("--model", choices=MODELS, default="X1C")
    parser.add_argument("--serial", default="00M00A000000001")
    parser.add_argument("--code", default="12345678", help="the access code")
    parser.add_argument("--mqtt-port", type=int, default=0)
    parser.add_argument("--ftps-port", type=int, default=0)
    parser.add_argument("--tick", type=float, default=0.5, help="seconds for a layer")
    parser.add_argument("--delay", type=float, default=1, help="seconds that an answer takes when it is slow")
    parser.add_argument("--layers", type=int, default=20)
    parser.add_argument("--half", type=int, default=100000, help="bytes of a file after which it breaks")
    parser.add_argument("--data-rate", type=int, default=0, help="bytes a second that it takes")
    parser.add_argument("--fault", choices=FAULTS, action="append", default=[])
    parser.add_argument("--picture-port", type=int, default=0, help="the camera of the A1 and P1")
    parser.add_argument("--video-port", type=int, default=0, help="the camera of the X1 and newer models")
    parser.add_argument("--camera-rate", type=float, default=15, help="pictures a second")
    parser.add_argument("--camera-after", type=int, default=0, help="pictures before a fault of the camera")
    parser.add_argument("--camera-login", choices=("digest", "digest-new", "basic", "both"), default="digest", help="how the video asks for the access code")
    parser.add_argument("--camera-sets", choices=("sdp", "stream", "both"), default="both", help="where the parameters of the video are")
    parser.add_argument("--camera-timeout", type=int, default=60, help="seconds until the video ends without a sign of life")
    parser.add_argument("--announce", type=int, nargs="*", metavar="PORT", help="announce the printer on this Mac, usually at the ports 2021 and 1990")
    parser.add_argument("--name", default="Mock Printer", help="how it announces itself")
    parser.add_argument("--control", action="store_true", help="take orders on stdin")
    printer = Printer(parser.parse_args())
    try:
        options = printer.options
        ports = {"mqtt": serve(printer, options.mqtt_port, Broker), "ftps": serve(printer, options.ftps_port, FileServer),
                 "pictures": serve(printer, options.picture_port, bambu_camera.PictureServer), "video": serve(printer, options.video_port, bambu_camera.VideoServer)}
        if printer.options.announce is not None:
            announce(printer, printer.options.announce or [2021, 1990])
        print(json.dumps({**ports, "serial": printer.options.serial, "fingerprint": printer.fingerprint}), flush=True)
        if printer.options.control:
            control(printer)
        else:
            threading.Event().wait()
    except KeyboardInterrupt:
        pass
    finally:
        shutil.rmtree(printer.directory, ignore_errors=True)


if __name__ == "__main__":
    main()
