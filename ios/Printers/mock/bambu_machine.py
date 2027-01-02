"""The hands of the pretended printer in bambu_mock.py: heaters, fans, light, speed and axes, as people move them by hand.

It knows exactly the orders that upstream sends (src/slic3r/GUI/DeviceCore and StatusPanel.cpp), each model only its own kind, and
carries them out. It says yes to everything that is well formed, as the real printers are said to do, and notes in "problems" what
would have done damage: moving before homing or during a print, pushing cold filament. A careful client gives it no reason.

The state fields and their values are those of the reports that ha-bambulab keeps for its own tests.
"""
import re
import threading
import time

FAULTS = {
    "no-answer": "carries out orders and does not confirm them",
    "deaf": "takes orders and does nothing",
    "unsigned": "drops orders because they are not signed, and says it only in its list of messages",
    "starts-at-ping": "somebody else starts a print in the moment in which the client asks for a sign of life",
    "gone-at-ping": "breaks the connection in this moment",
    "silent-at-ping": "says nothing more from this moment on",
    "pieces": "sends every change in several messages",
    "low-filament": "PLA is loaded, so the chamber stays cold",
}

OWN_MOVES, OWN_BED, OWN_HOMING, LOCKED = 1 << 38, 1 << 39, 1 << 32, 1 << 29
ALL_MODES = [{"modeId": 0, "ctrl": [16, 32, 48], "off": [96]}, {"modeId": 1, "ctrl": [16], "off": [32, 48]}, {"modeId": 2, "ctrl": [48], "off": []}]


class Model:
    """`fun` is what the printer says in this field, or None for firmware that has none of the newer fields."""

    def __init__(self, fun=None, home_flag=0, plate_moves=True, nozzles=1, chamber=False, modes=None, parts=(), fan_gear=False, second_light=False, kind="stainless_steel", info=None):
        self.fun, self.home_flag, self.plate_moves, self.nozzles, self.chamber = fun, home_flag, plate_moves, nozzles, chamber
        self.modes, self.parts, self.fan_gear, self.second_light, self.kind = modes, parts, fan_gear, second_light, kind
        # Of the AMS: its kind and its nozzle.
        self.info = info


MODELS = {
    # Newer fields, but of the newer commands only the one for homing.
    "X1C": Model(fun=0x11830F9CFB, home_flag=0xC065CD90, fan_gear=True, kind="hardened_steel", info="1001"),
    "X1E": Model(home_flag=0xC065CD90, chamber=True, fan_gear=True, kind="hardened_steel"),
    "P1S": Model(home_flag=0x0D614110),
    "A1": Model(home_flag=0x337D4598, plate_moves=False),
    "P2S": Model(fun=0x60029FD183FF9CB7, home_flag=0xC06555B8, kind="HS01", info="1003", parts=(16, 32),
                 modes=[{"modeId": 0, "ctrl": [16, 32, 160], "off": []}, {"modeId": 1, "ctrl": [16, 32], "off": [160]}]),
    "H2D": Model(fun=0x3EC18FFF9CFF, home_flag=0xC067DDF8, nozzles=2, chamber=True, kind="HS01", parts=(16, 32, 48, 96), modes=ALL_MODES, second_light=True, info="2103"),
}


class Machine:
    def __init__(self, printer, model, locked):
        self.printer, self.model = printer, MODELS[model]
        self.is_new = self.model.fun is not None
        self.fun = (self.model.fun or 0x3EC18FFF9CFF) | (LOCKED if locked else 0)
        self.fans, self.speed = {1: 0, 2: 0, 3: 0}, 2
        self.lights = {"chamber_light": True, **({"chamber_light2": True} if self.model.second_light else {})}
        self.mode = 0
        # Coordinates. Where they are at the start, only the mock knows.
        self.position, self.is_home = {"X": 60.0, "Y": 70.0, "Z": 30.0}, False
        self.filament = [0.0] * self.model.nozzles
        self.heating = None

    def record(self):
        """`distance` is the one between nozzle and plate. `plate` and `head` are heights in the room: one of them stays."""
        z = self.position["Z"]
        return {**{axis.lower(): value for axis, value in self.position.items()}, "distance": z, "plate": -z if self.model.plate_moves else 0,
                "head": 0 if self.model.plate_moves else z, "home": self.is_home, "filament": self.filament, "fans": {str(k): v for k, v in self.fans.items()},
                "lights": self.lights, "speed": self.speed}

    # --- State

    def flag(self):
        value = self.model.home_flag | (7 if self.is_home else 0)
        # The printers send 32 bits with a sign.
        return value - (1 << 32) if value >> 31 else value

    def state(self):
        state = {
            "home_flag": self.flag(), "ams_status": 0, "spd_lvl": self.speed, "nozzle_diameter": "0.4", "nozzle_type": self.model.kind,
            "lights_report": [*({"node": name, "mode": "on" if is_on else "off"} for name, is_on in self.lights.items()), {"node": "work_light", "mode": "flashing"}],
            # From 0 to 15, as texts.
            "cooling_fan_speed": self.fifteenth(1), "big_fan1_speed": self.fifteenth(2), "big_fan2_speed": self.fifteenth(3), "heatbreak_fan_speed": "0",
        }
        if self.model.fan_gear:
            state["fan_gear"] = self.fans[1] * 255 // 100 | self.fans[2] * 255 // 100 << 8 | self.fans[3] * 255 // 100 << 16
        if self.is_new or self.fun & LOCKED:
            state["fun"] = f"{self.fun:X}"
        if self.is_new:
            state.update(cfg=f"{0x3C5F0019 | self.lights['chamber_light'] << 7 | self.speed << 8:X}", aux="2001004", stat="7A58000")
        return state

    def fifteenth(self, fan):
        return str(-(-self.fans[fan] * 15 // 100))

    def device(self):
        """What newer firmware has in `device` beside the temperatures."""
        device = {"type": 1, "nozzle": {"exist": 1, "state": 0, "info": [{"id": n, "type": self.model.kind if len(self.model.kind) == 4 else "HX01", "diameter": 0.4, "wear": 0}
                                                                     for n in range(self.model.nozzles)]}}
        if self.model.modes:
            device["airduct"] = {"modeCur": self.mode, "modeList": self.model.modes,
                                 "parts": [{"func": n, "id": part, "range": 6553600, "state": self.fans.get(part >> 4, 0)} for n, part in enumerate(self.model.parts)]}
        return device

    def tell(self, **values):
        changes = {**self.state(), **values}
        if self.is_new:
            changes["device"] = {**self.printer.state["device"], **self.device()}
        self.printer.change(**changes)

    # --- Orders

    def take(self, section, order, reply):
        """False when this is no order for the machine."""
        command = order.get("command")
        gcode = self.gcodes(order["param"]) if command == "gcode_line" and isinstance(order.get("param"), str) else None
        work = {("print", "gcode_line"): lambda: gcode, ("system", "ledctrl"): lambda: self.light(order), ("print", "print_speed"): lambda: self.set_speed(order)}
        own = {"set_nozzle_temp": self.nozzle, "set_bed_temp": self.bed, "set_ctt": self.chamber, "set_fan": self.fan, "back_to_center": lambda order: self.home,
               "xyz_ctrl": self.move, "set_extrusion_length": self.extrude}
        if section == "print" and command in own:
            work[section, command] = lambda: own[command](order)
        if (section, command) not in work:
            return False
        if self.printer.has("deaf"):
            return True
        if self.printer.has("unsigned"):
            self.printer.change(hms=[{"attr": 0x05000500, "code": 0x00010007}])
            return True
        effect = work[section, command]()
        if effect is None:
            self.printer.problem(f"{command}: not as upstream sends it to this model: {order}")
            reply("fail", "wrong parameters")
            return True
        more = {}
        if command == "set_ctt" and self.printer.has("low-filament"):
            more, effect = {"errno": -2}, lambda: None
        elif command == "set_ctt" and 0 < order["ctt_val"] < 40:
            more, effect = {"errno": -4}, lambda: self.printer.change(ctt=0.0)
        if not self.printer.has("no-answer"):
            reply("success", "success", **more)
        effect()
        return True

    def has_all(self, order, **types):
        return set(order) == {"command", "sequence_id", *types} and all(type(order[name]) is kind for name, kind in types.items())

    def gcodes(self, text):
        """The line for a G-code, or None. Newer printers want commands of their own for some."""
        whole = lambda pattern: re.fullmatch(pattern, text)
        own = lambda bit: self.is_new and self.fun & bit
        if (m := whole(r"M104 S(\d+)\n")) and self.model.nozzles == 1:
            return lambda: self.heat("nozzle", int(m[1]))
        if (m := whole(r"M140 S(\d+)\n")) and not own(OWN_BED):
            return lambda: self.heat("bed", int(m[1]))
        if (m := whole(r"M106 P([123]) S(\d+) \n")) and not self.is_new and int(m[2]) <= 255:
            return lambda: self.blow(int(m[1]), round(int(m[2]) / 2.55))
        if whole(r"G28 \n") and not own(OWN_HOMING):
            return self.home
        if (m := whole(r"M211 S \nM211 X1 Y1 Z1\nM1002 push_ref_mode\nG91 \nG1 ([XYZ])(-?\d+\.\d) F(\d+)\nM1002 pop_ref_mode\nM211 R\n")) and not own(OWN_MOVES):
            if int(m[3]) == (900 if m[1] == "Z" else 3000):
                return lambda: self.go(m[1], float(m[2]))
        if (m := whole(r"M83 \nG0 E(-?\d+\.\d) F900\n")) and not self.is_new:
            return lambda: self.push(0, float(m[1]))
        return None

    def nozzle(self, order):
        is_right = self.model.nozzles == 2 and self.has_all(order, extruder_index=int, target_temp=int) and order["extruder_index"] in (0, 1)
        return (lambda: self.heat("nozzle", order["target_temp"], order["extruder_index"])) if is_right else None

    def bed(self, order):
        return (lambda: self.heat("bed", order["temp"])) if self.is_new and self.fun & OWN_BED and self.has_all(order, temp=int) else None

    def chamber(self, order):
        if not self.model.chamber or not self.has_all(order, ctt_val=int):
            return None
        if self.model.modes and self.mode != 1:
            self.printer.problem("heats the chamber in the cooling mode, without asking anybody")
        return lambda: self.heat("chamber", order["ctt_val"])

    def fan(self, order):
        if not self.is_new or not self.has_all(order, fan_index=int, speed=int) or order["speed"] not in range(0, 101, 10):
            return None
        number = order["fan_index"]
        mode = next((mode for mode in self.model.modes or [] if mode["modeId"] == self.mode), {"ctrl": [16, 32, 48], "off": []})
        if number << 4 not in mode["ctrl"]:
            self.printer.problem(f"sets fan {number}, which the printer sets itself")
        return lambda: self.blow(number, order["speed"])

    def light(self, order):
        if not self.has_all(order, led_node=str, led_mode=str, led_on_time=int, led_off_time=int, loop_times=int, interval_time=int):
            return None
        if order["led_node"] not in self.lights or order["led_mode"] not in ("on", "off"):
            return None

        def effect():
            self.lights[order["led_node"]] = order["led_mode"] == "on"
            self.tell()
        return effect

    def set_speed(self, order):
        if not self.has_all(order, param=str) or order["param"] not in ("1", "2", "3", "4"):
            return None
        if not self.printer.is_printing():
            self.printer.problem("sets the speed without a print")

        def effect():
            self.speed = int(order["param"])
            self.tell()
        return effect

    def move(self, order):
        is_right = self.is_new and self.fun & OWN_MOVES and self.has_all(order, axis=str, dir=int, mode=int)
        if not is_right or order["axis"] not in ("X", "Y", "Z") or order["dir"] not in (-1, 1) or order["mode"] not in (0, 1):
            return None
        return lambda: self.go(order["axis"], order["dir"] * (10 if order["mode"] else 1))

    def extrude(self, order):
        is_right = self.is_new and self.has_all(order, extruder_index=int, length=int) and order["extruder_index"] < self.model.nozzles
        return (lambda: self.push(order["extruder_index"], order["length"])) if is_right else None

    # --- What happens

    def check_rest(self, what):
        state = self.printer.state
        if self.printer.is_printing():
            self.printer.problem(f"{what} during a print")
        elif state["stg_cur"] not in (-1, 0, 255):
            self.printer.problem(f"{what} in stage {state['stg_cur']}")

    def blow(self, number, speed):
        self.fans[number] = speed
        self.tell()

    def heat(self, what, target, nozzle=0):
        if what == "nozzle":
            self.printer.heat(nozzle, target=target)
        elif what == "bed":
            self.printer.change(bed_target_temper=float(target), bed_temper=self.printer.state["bed_temper"])
        else:
            self.printer.change(ctt=float(target))
        if self.heating is None or not self.heating.is_alive():
            self.heating = threading.Thread(target=self.warm_up, daemon=True)
            self.heating.start()

    def warm_up(self):
        """Only as fast as a person can watch it: 10 degrees with every tick."""
        while True:
            time.sleep(self.printer.options.tick)
            with self.printer.lock:
                if self.printer.is_printing():
                    return
                near = lambda now, target: target if abs(target - now) < 10 else now + (10 if target > now else -10)
                steps = [(n, now, near(now, max(target, 25))) for n, (now, target) in enumerate(self.printer.nozzles)]
                bed = self.printer.state["bed_temper"]
                next_bed = near(bed, max(self.printer.state["bed_target_temper"], 24.0))
                if all(now == then for _, now, then in steps) and bed == next_bed:
                    self.heating = None
                    return
                for number, _, then in steps:
                    self.printer.nozzles[number][0] = then
                self.printer.change(bed_temper=next_bed, bed_target_temper=self.printer.state["bed_target_temper"])

    def home(self):
        self.check_rest("homes")
        self.is_home = False
        self.tell(stg_cur=13)

        def arrive():
            time.sleep(self.printer.options.tick * 4)
            self.position, self.is_home = {"X": 128.0, "Y": 128.0, "Z": 10.0}, True
            self.tell(stg_cur=-1)
        threading.Thread(target=arrive, daemon=True).start()

    def go(self, axis, distance):
        self.check_rest(f"moves {axis}")
        if not self.is_home:
            self.printer.problem(f"moves {axis} before homing")
        self.position[axis] = min(max(self.position[axis] + distance, 0), 250)

    def push(self, nozzle, length):
        self.check_rest("moves filament")
        if self.printer.nozzles[nozzle][0] < 170:
            self.printer.problem("moves filament in a cold nozzle")
        self.filament[nozzle] += length
