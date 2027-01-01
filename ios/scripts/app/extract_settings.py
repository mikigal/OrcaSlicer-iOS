#!/usr/bin/env python3
"""Generates the settings screens' data from upstream sources. Nothing here is written by hand, so an upgrade of
OrcaSlicer brings its new settings along.

    extract_settings.py --out DIR     write Settings/layout.json, Settings/definitions.json and settings-report.md
    extract_settings.py --check       only print the report

layout.json       pages, groups and lines, from src/slic3r/GUI/Tab.cpp
definitions.json  type, label, limits and so on, from src/libslic3r/PrintConfig.cpp. Temporary: contract version 2
                  will get these from the engine itself.
settings-report.md  coverage: every setting an FFF preset stores is on a page, on "Other", or excluded with a reason

The script fails when Tab.cpp builds a page in a way it does not understand. It never skips such a line silently.
"""
import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
TAB = ROOT / "src/slic3r/GUI/Tab.cpp"
CONFIG = ROOT / "src/libslic3r/PrintConfig.cpp"
PRESET = ROOT / "src/libslic3r/Preset.cpp"
CONSTANTS = ROOT / "src/libslic3r/PrintConfigConstants.hpp"
PUBLISH = ROOT / "src/libslic3r/PublishSettings.cpp"

# Builder functions of each preset kind, and the order of pages on the desktop where code inserts them.
BUILDERS = {
    "process": ["void TabPrint::build()"],
    "filament": ["void TabFilament::add_filament_overrides_page()", "void TabFilament::build()"],
    "printer": ["void TabPrinter::build_fff()", "PageShp TabPrinter::build_kinematics_page()",
                "void TabPrinter::build_unregular_pages("],
}
PAGE_ORDER = {
    "filament": ["Filament", "Cooling", "Setting Overrides", "Advanced", "Multimaterial", "Dependencies", "Notes"],
    "printer": ["Basic information", "Machine G-code", "Motion ability", "Extruder", "Multimaterial", "Notes"],
}

# Stored in presets, but not settings a person edits on a settings page.
EXCLUDED = {
    "inherits": "name of the parent preset",
    "print_settings_id": "name of the preset", "filament_settings_id": "name of the preset",
    "printer_settings_id": "name of the preset",
    "printer_model": "identifies the printer", "printer_variant": "identifies the printer",
    "printer_technology": "FFF or SLA",
    "print_extruder_id": "maps values to extruder variants", "print_extruder_variant": "maps values to extruder variants",
    "printer_extruder_id": "maps values to extruder variants",
    "printer_extruder_variant": "maps values to extruder variants",
    "filament_extruder_variant": "maps values to extruder variants",
    "filament_self_index": "maps values to extruder variants",
    "post_process": "post-processing scripts are not part of the app (PLAN.md, section 1)",
    "slicing_pipeline_plugin": "Python plugins are not part of the app",
    "print_plugin_config_overrides": "Python plugins are not part of the app",
    "filament_plugin_config_overrides": "Python plugins are not part of the app",
    "printer_plugin_config_overrides": "Python plugins are not part of the app",
}
PRINT_HOST = "connection to a printer; belongs to the printer screen of M3, with secrets in the Keychain"
EXCLUDED.update(dict.fromkeys([
    "host_type", "print_host", "print_host_webui", "printhost_apikey", "printhost_cafile", "printhost_port",
    "printhost_authorization_type", "printhost_user", "printhost_password", "printhost_ssl_ignore_revoke",
    "flashforge_serial_number"], PRINT_HOST))
# Lines that are not options of a preset.
NOT_PRESET_OPTIONS = {
    "extruders_count": "number of values in nozzle_diameter",
    "imex_pre_slice_warnings": "a preference of the desktop app",
}
# Options edited by a desktop widget that the source does not name in the line: group title -> (label, keys).
WIDGET_LINES = {
    ("printer", "IDEX/IQEX Configuration", "Modes"): ["imex_mode_names", "imex_mode_active_tools", "imex_mode_gcodes"],
}


class Unsupported(Exception):
    pass


# --- C++ text helpers -------------------------------------------------------------------------------------------------

STRING = r'(?:u8|L)?"(?:[^"\\\n]|\\.)*"'


def strip_comments(text):
    pattern = re.compile(STRING + r"|'(?:[^'\\]|\\.)'|//[^\n]*|/\*.*?\*/", re.S)
    return pattern.sub(lambda m: m.group(0) if m.group(0)[0] not in "/" else " ", text)


def strip_disabled(text):
    """Drops the dead side of `#if 0` and `#if 1`, and all other preprocessor lines."""
    out, stack = [], []
    for line in text.split("\n"):
        m = re.match(r"\s*#\s*(\w+)\s*(.*)", line)
        if m:
            word, cond = m.group(1), m.group(2).strip()
            if word in ("if", "ifdef", "ifndef"):
                stack.append({"0": False, "1": True}.get(cond, None))
            elif word in ("else", "elif") and stack and stack[-1] is not None:
                stack[-1] = not stack[-1]
            elif word == "endif" and stack:
                stack.pop()
            continue
        if False not in stack:
            out.append(line)
    return "\n".join(out)


def match_close(text, start):
    """Index after the bracket that closes the one at `start`."""
    pairs, depth = {"{": "}", "(": ")"}, 0
    opening, closing = text[start], pairs[text[start]]
    for m in re.compile(STRING + r"|'(?:[^'\\]|\\.)'|[{}()]").finditer(text, start):
        if m.group(0) == opening:
            depth += 1
        elif m.group(0) == closing:
            depth -= 1
            if depth == 0:
                return m.end()
    raise Unsupported("unbalanced brackets")


def function_body(text, signature):
    at = text.find(signature)
    if at < 0:
        raise Unsupported(f"{signature} not found in Tab.cpp")
    brace = text.index("{", text.index(")", at))
    return text[brace + 1:match_close(text, brace) - 1]


def literal(expr):
    """Value of adjacent C string literals, possibly inside L(), _L() or L_CONTEXT(); None if it is not one."""
    expr = expr.strip()
    m = re.match(r"^(?:_?u?8?L|L_CONTEXT|std::string)\s*\((.*)\)$", expr, re.S)
    if m:
        context = expr.startswith("L_CONTEXT")
        expr = m.group(1)
        if context:
            expr = split_args(expr)[0]
    parts = re.findall(STRING, expr)
    if not parts or re.sub(STRING, "", expr).strip():
        return None
    return "".join(unescape(p[p.index('"') + 1:-1]) for p in parts)


def unescape(s):
    table = {"n": "\n", "t": "\t", '"': '"', "\\": "\\", "'": "'", "r": "\r"}
    return re.sub(r"\\(u[0-9A-Fa-f]{4}|.)", lambda m: chr(int(m.group(1)[1:], 16)) if len(m.group(1)) == 5
                  else table.get(m.group(1), m.group(1)), s)


def split_args(text):
    args, depth, last = [], 0, 0
    for m in re.compile(STRING + r"|[(){}<>,]").finditer(text):
        c = m.group(0)
        if c in "({":
            depth += 1
        elif c in ")}":
            depth -= 1
        elif c == "," and depth == 0:
            args.append(text[last:m.start()])
            last = m.end()
    args.append(text[last:])
    return [a.strip() for a in args]


def split_statements(text):
    last = 0
    for m in re.compile(STRING + "|;").finditer(text):
        if m.group(0) == ";":
            yield text[last:m.start()].strip()
            last = m.end()


# --- Tab.cpp: layout --------------------------------------------------------------------------------------------------

LAMBDA = re.compile(r"\[[^\[\]]*\]\s*(?=\()")


def strip_lambdas(text):
    """Removes lambda bodies: event handlers, widgets and the helpers interpreted by name below."""
    pos, out = 0, []
    while True:
        m = LAMBDA.search(text, pos)
        if not m:
            break
        after = match_close(text, m.end())
        tail = re.compile(r"\s*(?:mutable\s*)?(?:->\s*[\w:<>*]+\s*)?\{").match(text, after)
        if not tail:
            out.append(text[pos:after])
            pos = after
            continue
        out.append(text[pos:m.start()] + "LAMBDA")
        pos = match_close(text, tail.end() - 1)
    return "".join(out) + text[pos:]


def publishable_options(function):
    text = strip_comments(PUBLISH.read_text(encoding="utf-8"))
    at = re.search(re.escape(function) + r"\(\)\s*\{", text)
    if not at:
        raise Unsupported(f"{function} not found in PublishSettings.cpp")
    body = text[at.end():match_close(text, at.end() - 1)]
    return re.findall(r'\{\s*"(\w+)"', body)


def expand_loops(text):
    """Unrolls `for (x : list)` over literal lists, so that every option name becomes a literal."""
    loop = re.compile(r"for\s*\(\s*(?:const\s+)?[\w:]+\s*&?\s*(\w+)\s*:\s*")
    pos, out = 0, []
    while True:
        m = loop.search(text, pos)
        if not m:
            return "".join(out) + text[pos:]
        head_end = match_close(text, text.index("(", m.start()))
        source = text[m.end():head_end - 1].strip()
        body_start = re.compile(r"\s*").match(text, head_end).end()
        body_end = match_close(text, body_start) if text[body_start] == "{" else text.index(";", body_start) + 1
        body = text[body_start:body_end]
        out.append(text[pos:m.start()])
        pos = body_end
        if "append" not in body:
            continue
        var = m.group(1)
        if source.startswith("{"):
            items = re.findall(r'"(\w+)"', source)
        elif source.endswith("()"):
            items = publishable_options(source[:-2])
        else:
            declared = re.search(rf"std::vector<std::string>\s+{source}\s*=?\s*\{{([^}}]*)\}}", text)
            items = re.findall(r'"(\w+)"', declared.group(1)) if declared else []
        if not items:
            raise Unsupported(f"loop over {source}")
        for item in items:
            step = re.sub(rf'"(\w*)"\s*\+\s*{var}\b', rf'"\g<1>{item}"', body)
            step = re.sub(rf"\b{var}\.key\b", f'"{item}"', step)
            step = re.sub(rf"\b{var}\.icon\b", '""', step)
            out.append(re.sub(rf"\b{var}\b(?!\")", f'"{item}"', step))


def statements(text):
    """Splits at ; { } outside strings and parentheses. Initialisers after = stay in their statement."""
    depth, last, i = 0, 0, 0
    token = re.compile(STRING + r"|[(){};]")
    while True:
        m = token.search(text, i)
        if not m:
            break
        c, i = m.group(0), m.end()
        if c == "(":
            i = match_close(text, m.start())
        elif c == "{" and re.search(r"(=\s*(Line)?\s*|\bLine\s+\w+\s*|>\s+\w+\s*)$", text[last:m.start()]):
            i = match_close(text, m.start())
        elif c in "{};":
            yield text[last:m.start()].strip()
            last = m.end()


class LayoutReader:
    def __init__(self, kind):
        self.kind, self.pages = kind, []
        self.page_vars, self.groups, self.options, self.lines = {}, {}, {}, {}

    def read(self, body):
        self.groups, self.options, self.lines = {}, {}, {}
        for s in statements(expand_loops(strip_lambdas(body))):
            if re.match(r"^auto\s+append_(retraction|ironing)_option\s*=\s*LAMBDA$", s):
                continue # interpreted by name in statement()
            if s and not self.statement(s) and re.search(
                    r"append_(single|option|line|retraction|ironing|widget)|get_option\s*\(|new_optgroup|add_options_page|create_line", s):
                raise Unsupported(f"{self.kind}: {re.sub(chr(92) + 's+', ' ', s)[:200]}")

    def option(self, expr):
        """An option from `group->get_option("key", i)`, a variable, or `Option{def, "key"}`."""
        expr = expr.strip()
        m = re.match(r'^(?:\w+->)?get_option\(\s*"(\w+)"', expr) or re.match(r'^"(\w+)"$', expr) \
            or re.match(r'^Option\s*\{\s*\w+\s*,\s*"(\w+)"\s*\}$', expr)
        if m:
            return {"key": m.group(1)}
        if expr in self.options:
            return dict(self.options[expr])
        raise Unsupported(f"{self.kind}: option {expr[:100]}")

    def add(self, group, line):
        if group not in self.groups:
            raise Unsupported(f"{self.kind}: unknown group {group}")
        self.groups[group]["lines"].append(line)

    def statement(self, s):
        s = re.sub(r"^(?:else\s+)?(?:if\s*\((?:[^()]|\([^()]*\))*\)\s*)", "", s)
        m = re.match(r'^(?:auto\s+|PageShp\s+)?(\w+)\s*=\s*add_options_page\((.*)\)$', s, re.S)
        if m:
            title = literal(split_args(m.group(2))[0])
            page = {"title": title, "groups": []}
            self.pages.append(page)
            self.page_vars[m.group(1)] = page
            return True
        m = re.match(r'^(?:(?:auto|ConfigOptionsGroupShp)\s*\*?\s*)?(\w+)\s*=\s*(\w+)->new_optgroup\((.*)\)$', s, re.S)
        if m:
            title = literal(split_args(m.group(3))[0])
            group = {"title": title, "lines": []}
            self.page_vars[m.group(2)]["groups"].append(group)
            self.groups[m.group(1)] = group
            return True
        m = re.match(r'^(?:Option\s+|auto\s+)?(\w+)\s*=\s*(\w+->get_option\(.*\))$', s, re.S)
        if m:
            self.options[m.group(1)] = self.option(m.group(2))
            return True
        m = re.match(r'^Option\s+(\w+)\(\s*\w+\s*,\s*"(\w+)"\s*\)$', s)
        if m:
            self.options[m.group(1)] = {"key": m.group(2)}
            return True
        m = re.match(r'^(\w+)\.opt\.(\w+)\s*=\s*(.*)$', s, re.S)
        if m:
            if m.group(2) == "is_code" and m.group(3) == "true":
                self.options[m.group(1)]["code"] = True
            elif m.group(2) == "label":
                self.options[m.group(1)]["label"] = literal(m.group(3))
            return True
        m = re.match(r'^(\w+)->append_single_option_line\((.*)\)$', s, re.S)
        if m:
            self.add(m.group(1), {"options": [self.option(split_args(m.group(2))[0])]})
            return True
        m = re.match(r'^(?:auto\s+|Line\s+)?(\w+)\s*=?\s*(?:Line\s*)?\{(.*)\}$', s, re.S)
        if m:
            args = split_args(m.group(2))
            self.lines[m.group(1)] = {"label": literal(args[0]) or None, "tooltip": literal(args[1]) if len(args) > 1 else None,
                                      "options": []}
            return True
        m = re.match(r'^(\w+)\.append_option\((.*)\)$', s, re.S)
        if m:
            self.lines[m.group(1)]["options"].append(self.option(m.group(2)))
            return True
        m = re.match(r'^(\w+)->append_line\((\w+)\)$', s)
        if m:
            group, line = self.groups[m.group(1)], self.lines[m.group(2)]
            extra = WIDGET_LINES.get((self.kind, group["title"], line["label"]))
            if extra:
                line = {**line, "options": [{"key": k} for k in extra]}
            if line["options"]:
                group["lines"].append(line)
            elif line["label"]:
                raise Unsupported(f"{self.kind}: the widget line {line['label']!r} names no option; add it to WIDGET_LINES")
            return True
        m = re.match(r'^(?:append_option_line|append_retraction_option)\(\s*(\w+)\s*,\s*"(\w+)"', s)
        if m:
            self.add(m.group(1), {"options": [{"key": m.group(2)}]})
            return True
        m = re.match(r'^append_ironing_option\(\s*"(\w+)"', s)
        if m:
            self.add("ironing_optgroup", {"options": [{"key": m.group(1)}]})
            return True
        m = re.match(r'^create_line_with_widget\(\s*(\w+)\.get\(\)\s*,\s*"(\w+)"', s)
        if m:
            self.add(m.group(1), {"options": [{"key": m.group(2)}]})
            return True
        return False


def read_layout():
    text = strip_disabled(strip_comments(TAB.read_text(encoding="utf-8")))
    layout = []
    for kind, functions in BUILDERS.items():
        reader = LayoutReader(kind)
        for f in functions:
            reader.read(function_body(text, f))
        pages = [p for p in reader.pages if p["groups"]]
        order = PAGE_ORDER.get(kind)
        if order:
            unknown = {p["title"] for p in pages} ^ set(order)
            if unknown:
                raise Unsupported(f"{kind}: pages changed: {sorted(unknown)}; update PAGE_ORDER")
            pages.sort(key=lambda p: order.index(p["title"]))
        layout.append({"kind": kind, "pages": pages})
    return layout


# --- PrintConfig.cpp: definitions -------------------------------------------------------------------------------------

TYPES = {"coBool": "bool", "coInt": "int", "coFloat": "float", "coPercent": "percent", "coFloatOrPercent": "floatOrPercent",
         "coString": "string", "coEnum": "enum", "coPoint": "point", "coPoint3": "point3", "coPointsGroups": "points"}
MODES = {"comSimple": "simple", "comAdvanced": "advanced", "comExpert": "expert", "comDevelop": "develop"}


def read_type(name):
    if name in TYPES:
        return TYPES[name], False
    singular = {"coFloatsOrPercents": "coFloatOrPercent"}.get(name, name[:-1])
    return TYPES[singular], True


def read_number(expr):
    expr = expr.strip().rstrip("f")
    return float(expr) if re.match(r"^-?(\d+\.?\d*|\.\d+)(e-?\d+)?$", expr) else None


def read_default(expr, symbols):
    """The default as text, or None when it is not a literal."""
    m = re.match(r"^new\s+ConfigOption(\w+?)(?:<[\w:]+>)?\s*[({](.*)[)}]$", expr.strip(), re.S)
    if not m:
        return None
    args = [a for a in split_args(m.group(2).strip().strip("{}")) if a]
    if m.group(1).startswith("FloatOrPercent") and len(args) == 2:
        return args[0].rstrip(".") + ("%" if args[1] == "true" else "")
    values = []
    for a in args:
        either = re.match(r"^FloatOrPercent\((.*)\)$", a)
        point = re.match(r"^Vec2d\((.*)\)$", a)
        if either:
            number, percent = split_args(either.group(1))
            values.append(f"{read_number(number):g}" + ("%" if percent == "true" else ""))
            continue
        if point:
            values.append("x".join(f"{read_number(n):g}" for n in split_args(point.group(1))))
            continue
        text, number = literal(a), read_number(symbols.get(a, a))
        if text is not None:
            values.append(text)
        elif number is not None:
            values.append(f"{number:g}")
        elif a in ("true", "false"):
            values.append("1" if a == "true" else "0")
        elif a.split("::")[-1].strip("()") in symbols:
            values.append(symbols[a.split("::")[-1].strip("()")])
        else:
            return None
    return ",".join(values)


def read_definitions():
    source = strip_disabled(strip_comments(CONFIG.read_text(encoding="utf-8")))
    symbols = {}
    for text, symbol in re.findall(r'\{\s*"([^"]+)"\s*,\s*(?:int\()?\s*((?:\w+::)*\w+)\)?\s*\}', source):
        symbols.setdefault(symbol.split("::")[-1], text)
    symbols.update(re.findall(r"#define\s+(\w+)\s+([\d.]+)", CONSTANTS.read_text(encoding="utf-8")))
    start = source.index("void PrintConfigDef::init_common_params()")
    end = source.index("void PrintConfigDef::init_sla_params()")
    text = source[start:end]

    # Loops and helpers that define several options with one body.
    def unroll(m):
        body_end = match_close(text, m.end() - 1)
        body = text[m.end():body_end - 1]
        return "".join(re.sub(rf"\badd\({m.group(1)}\b", f'add("{k}"', body) for k in re.findall(r'"(\w+)"', m.group(2)))

    m = re.search(r"for \(const char\* (\w+) : \{([^}]*)\}\) \{", text)
    if m:
        text = text[:m.start()] + unroll(m) + text[match_close(text, m.end() - 1):]
    m = re.search(r"auto add_belt_remap = \[this\]\(.*?\)\s*\{", text, re.S)
    if m:
        helper_end = match_close(text, m.end() - 1)
        helper = text[m.end():helper_end - 1]
        calls = re.compile(r"add_belt_remap\((.*?)\);", re.S)

        def call(c):
            key, label, tip, axis, mode = split_args(c.group(1))
            body = helper.replace("add(key", f"add({key}").replace("= label;", f"= {label};").replace("= tooltip;", f"= {tip};")
            return body.replace("(default_axis)", f"({axis})").replace("= mode;", f"= {mode};")
        text = text[:m.start()] + calls.sub(call, text[helper_end:])

    # Speed, acceleration and jerk limits: one body for each axis, with names and labels made from its letter.
    m = re.search(r"std::vector<AxisDefault> axes \{(.*?)\};\s*for \(const AxisDefault &axis : axes\) \{", text, re.S)
    if m:
        loop_end = match_close(text, m.end() - 1)
        body, rolled = text[m.end():loop_end - 1], []
        for name, speed, acceleration, jerk in re.findall(
                r'\{\s*"(\w)"\s*,\s*\{([^}]*)\}\s*,\s*\{([^}]*)\}\s*,\s*\{([^}]*)\}\s*\}', m.group(1)):
            step = re.sub(r'"(\w+)" \+ axis\.name', rf'"\g<1>{name}"', body)
            step = re.sub(r'\(boost::format\("([^"]*)%1%([^"]*)"\) % axis_upper\)\.str\(\)', rf'"\g<1>{name.upper()}\g<2>"', step)
            for field, values in (("max_feedrate", speed), ("max_acceleration", acceleration), ("max_jerk", jerk)):
                step = step.replace(f"(axis.{field})", "{" + values + "}")
            rolled.append(step)
        text = text[:m.start()] + "".join(rolled) + text[loop_end:]

    definitions, order, aliases = {}, [], {}
    adds = list(re.finditer(r'(?:auto\s+)?(\w+)?\s*(?:=\s*)?(?:def\s*=\s*)?this->add(_nullable)?\(\s*"(\w+)"\s*,\s*(\w+)\s*\)', text))
    for i, m in enumerate(adds):
        key = m.group(3)
        block = text[m.end():adds[i + 1].start() if i + 1 < len(adds) else len(text)]
        block = re.split(r"\n\s*for \(auto& opt_key|\nvoid ", block)[0]
        kind, is_list = read_type(m.group(4))
        d = {"key": key, "type": kind, "list": is_list, "mode": "simple", "values": [], "valueLabels": []}
        alias = re.search(r"auto\*?\s+(\w+)\s*=\s*(?:def\s*=\s*)?$", text[:m.start()][-80:] + "") or \
            re.search(r"(def_\w+)\s*=\s*def\s*;", block)
        full = re.search(r"(def_\w+)\s*=\s*(?:def\s*=\s*)?this->add(?:_nullable)?\(\s*\"" + key + '"', text[max(0, m.start() - 60):m.end()])
        for a in (alias, full):
            if a:
                aliases[a.group(1)] = key
        for s in split_statements(block):
            f = re.match(r"^(?:def|def_\w+)->(\w+)\s*(=|\.(?:push_back|emplace_back)\(|\()\s*(.*)$", s, re.S)
            if not f:
                continue
            name, op, value = f.group(1), f.group(2), f.group(3).strip()
            if name in ("label", "full_label", "tooltip", "sidetext", "category"):
                d[{"full_label": "fullLabel", "sidetext": "unit"}.get(name, name)] = literal(value)
            elif name in ("min", "max"):
                d[name] = read_number(value)
            elif name == "mode":
                d["mode"] = MODES[value]
            elif name in ("multiline", "readonly") and value == "true":
                d[name] = True
            elif name in ("enum_values", "enum_labels"):
                target = "values" if name == "enum_values" else "valueLabels"
                copied = re.match(r"^(def_\w+)->enum_(values|labels)$", value)
                if op == "=" and copied:
                    d[target] = list(definitions[aliases[copied.group(1)]][target])
                elif op == "=":
                    d[target] = [literal(v) for v in split_args(value.strip("{} "))]
                else:
                    d[target].append(literal(value[:-1]))
            elif name == "set_default_value":
                d["default"] = read_default(value[:-1], symbols)
        definitions[key] = d
        order.append(key)

    # filament_* values that override the printer's: copies of the printer's definition.
    overrides = re.search(r"filament_extruder_override_keys\s*(?:=\s*)?\{([^}]*)\}", source)
    simple = {"filament_retraction_length", "filament_z_hop", "filament_long_retractions_when_cut", "filament_retraction_distances_when_cut"}
    for key in re.findall(r'"(\w+)"', overrides.group(1)) if overrides else []:
        base = definitions.get(key.replace("filament_", "", 1))
        if base:
            definitions[key] = {**base, "key": key, "nullable": True, "mode": "simple" if key in simple else "advanced"}
    return definitions


# --- Coverage ---------------------------------------------------------------------------------------------------------

def preset_keys():
    """Every option an FFF preset stores, from the lists in Preset.cpp."""
    text = strip_disabled(strip_comments(PRESET.read_text(encoding="utf-8")))

    def read(name):
        at = re.search(rf"s_Preset_{name}_options\s*\{{", text)
        return re.findall(r'"(\w+)"', text[at.end():match_close(text, at.end() - 1)])

    config = strip_comments(CONFIG.read_text(encoding="utf-8"))
    at = config.index("void PrintConfigDef::init_extruder_option_keys()")
    nozzle = re.search(r"m_extruder_option_keys\s*=\s*\{([^}]*)\}", config[at:])
    if not nozzle:
        raise Unsupported("m_extruder_option_keys not found in PrintConfig.cpp")
    return {"process": read("print"), "filament": read("filament"),
            "printer": read("printer") + read("machine_limits") + re.findall(r'"(\w+)"', nozzle.group(1))}


def page_id(kind, title):
    return f"{kind}.{re.sub(r'[^a-z0-9]+', '-', title.lower()).strip('-')}"


def build():
    layout, definitions, stored = read_layout(), read_definitions(), preset_keys()
    report, problems = [], []
    for section in layout:
        kind, keys = section["kind"], list(dict.fromkeys(stored[section["kind"]]))
        for page in section["pages"]:
            page["id"] = page_id(kind, page["title"])
            for group in page["groups"]:
                for line in group["lines"]:
                    line["options"] = [o for o in line["options"] if o["key"] not in NOT_PRESET_OPTIONS and o["key"] not in EXCLUDED]
                group["lines"] = [l for l in group["lines"] if l["options"]]
            page["groups"] = [g for g in page["groups"] if g["lines"]]
        placed = [o["key"] for p in section["pages"] for g in p["groups"] for l in g["lines"] for o in l["options"]]
        other = [k for k in keys if k not in placed and k not in EXCLUDED]
        if other:
            section["pages"].append({"id": page_id(kind, "Other"), "title": "Other", "groups": [
                {"title": None, "lines": [{"options": [{"key": k}]} for k in other]}]})
        excluded = [k for k in keys if k in EXCLUDED]
        undefined = [k for k in placed + other if k not in definitions]
        foreign = [k for k in placed if k not in keys]
        twice = sorted({k for k in placed if placed.count(k) > 1})
        problems += [f"{kind}: {k} is on a page but has no definition" for k in undefined]
        report.append({"kind": kind, "pages": len(section["pages"]), "groups": sum(len(p["groups"]) for p in section["pages"]),
                       "stored": len(keys), "placed": len(set(placed) & set(keys)), "other": other, "excluded": excluded,
                       "foreign": foreign, "twice": twice})
    shown = {o["key"] for s in layout for p in s["pages"] for g in p["groups"] for l in g["lines"] for o in l["options"]}
    for key in sorted(shown & definitions.keys()):
        d = definitions[key]
        if d["type"] == "enum" and (not d["values"] or None in d["values"] + d["valueLabels"]
                                    or (d["valueLabels"] and len(d["values"]) != len(d["valueLabels"]))):
            problems.append(f"{key}: enum values cannot be read")
        if "label" in d and d["label"] is None:
            problems.append(f"{key}: label cannot be read")
    return layout, {k: definitions[k] for k in definitions if k in shown}, report, problems


def render(report, problems, definitions):
    out = ["# Settings coverage", "", "Generated by ios/scripts/app/extract_settings.py from the upstream sources.", "",
           "| Presets | Pages | Groups | Stored settings | On a page | On \"Other\" | Excluded |", "|---|---|---|---|---|---|---|"]
    for r in report:
        out.append(f"| {r['kind']} | {r['pages']} | {r['groups']} | {r['stored']} | {r['placed']} | {len(r['other'])} | {len(r['excluded'])} |")
    for r in report:
        out += ["", f"## {r['kind']}", ""]
        out.append(f"- On \"Other\", because the desktop app shows no line for them: {', '.join(r['other']) or 'none'}")
        for k in r["excluded"]:
            out.append(f"- Excluded: {k} ({EXCLUDED[k]})")
        if r["foreign"]:
            out.append(f"- On a page but not in this preset's list: {', '.join(r['foreign'])}")
        if r["twice"]:
            out.append(f"- On more than one line: {', '.join(r['twice'])}")
    no_default = [k for k, d in definitions.items() if d.get("default") is None]
    out += ["", "## Definitions", "", f"- {len(definitions)} read from PrintConfig.cpp",
            f"- Default not a literal ({len(no_default)}): {', '.join(no_default) or 'none'}", "", "## Problems", ""]
    out += [f"- {p}" for p in problems] or ["None."]
    return "\n".join(out) + "\n"


def write(path, text):
    """Leaves an unchanged file alone, so that Xcode does not copy it again."""
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists() or path.read_text(encoding="utf-8") != text:
        path.write_text(text, encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    try:
        layout, definitions, report, problems = build()
    except Unsupported as e:
        sys.exit(f"extract_settings.py: cannot read the upstream source: {e}")
    text = render(report, problems, definitions)
    if args.out:
        write(args.out / "Settings/layout.json", json.dumps({"presets": layout}, ensure_ascii=False, indent=1) + "\n")
        write(args.out / "Settings/definitions.json", json.dumps(list(definitions.values()), ensure_ascii=False, indent=1) + "\n")
        write(args.out / "settings-report.md", text)
    if args.check or not args.out:
        print(text)
    if problems:
        sys.exit("extract_settings.py: " + "; ".join(problems))


if __name__ == "__main__":
    main()
