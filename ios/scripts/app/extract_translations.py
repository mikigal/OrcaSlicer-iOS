#!/usr/bin/env python3
"""Takes the translations of what the engine says in English from upstream's catalogs. Run extract_settings.py first.

    extract_translations.py --out DIR     write Translations/<language>.json and translations-report.md
    extract_translations.py --check DIR   only print the report

<language>.json         English text -> translation, only for texts the app can show
translations-report.md  coverage: which texts have no translation

The languages are those of ios/App/Resources/Localizable.xcstrings. Their catalogs are in localization/i18n. A file
ios/scripts/app/supplement/<language>.json, written by hand, adds what a catalog lacks and corrects mistakes.

What the clients for printers say is in supplement/printers.<language>.json, where "%@" is any text. The error codes of Bambu
Lab's printers have translations in resources/hms.
"""
import argparse
import collections
import json
import re
import sys
from pathlib import Path

from extract_settings import CONFIG, ROOT, STRING, literal, split_args, write

CATALOGS = ROOT / "localization/i18n"
APP_TEXTS = ROOT / "ios/App/Resources/Localizable.xcstrings"
DEFINITIONS = ROOT / "ios/Engine/Fixtures/mock-settings.json"
SUPPLEMENT = Path(__file__).resolve().parent / "supplement"
# Where Apple's name of a language is not upstream's with a hyphen.
UPSTREAM_NAMES = {"zh-Hans": "zh_CN", "zh-Hant": "zh_TW"}
# What the engine reports while it reads files and slices. The desktop app's own sources are not searched.
ENGINE_SOURCES = ["Flow.cpp", "Format/*.cpp", "GCode.cpp", "GCode/*.cpp", "Model.cpp", "Print.cpp", "PrintBase.cpp", "PrintObject.cpp",
                  "PrintObjectSlice.cpp", "Support/*.cpp"]
# The choices of these settings are names: materials, programs, file formats.
NAMES = {"filament_type", "gcode_flavor", "thumbnails_format"}


class Damaged(Exception):
    pass


# --- Catalogs ---------------------------------------------------------------------------------------------------------

def unescape(text):
    return re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t", "r": "\r"}.get(m.group(1), m.group(1)), text)


def read_catalog(path):
    """English text -> {context or None: translation}. Without fuzzy and empty entries, and without plurals, which the app
    never looks up."""
    found, entry, field = {}, {}, None

    def finish():
        nonlocal entry, field
        if entry.get("msgid") and entry.get("msgstr") and "msgid_plural" not in entry and not entry.get("fuzzy"):
            context = unescape(entry["msgctxt"]) if "msgctxt" in entry else None
            found.setdefault(unescape(entry["msgid"]), {})[context] = unescape(entry["msgstr"])
        entry, field = {}, None

    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = line.strip()
        keyword = re.match(r'(msgctxt|msgid_plural|msgid|msgstr(?:\[\d+\])?)\s*"(.*)"$', line)
        if line.startswith("#") or not line or keyword and keyword.group(1) in ("msgctxt", "msgid"):
            # A comment, an empty line or the first keyword begins the next entry, if this one is complete.
            if any(k.startswith("msgstr") for k in entry):
                finish()
            if line.startswith("#,") and "fuzzy" in line:
                entry["fuzzy"] = True
        if keyword:
            field = keyword.group(1)
            entry[field] = keyword.group(2)
        elif re.match(r'".*"$', line) and field:
            entry[field] += line[1:-1]
        elif line and not line.startswith("#"):
            raise Damaged(f"{path}, line {number}: {line[:80]}")
    finish()
    return found


def settings_contexts():
    """The contexts PrintConfig.cpp gives to short texts, for example "gram" for "g"."""
    contexts = {}
    for m in re.finditer(rf"L_CONTEXT\(\s*({STRING}\s*,\s*{STRING})\s*\)", CONFIG.read_text(encoding="utf-8")):
        text, context = (literal(a) for a in split_args(m.group(1)))
        contexts.setdefault(text, set()).add(context)
    return contexts


def translation(entries, contexts):
    """The entry without a context wins, then one that belongs to settings. Others mean something else."""
    if None in entries:
        return entries[None]
    return next((t for c, t in entries.items() if c in contexts), None)


# --- What the app needs -----------------------------------------------------------------------------------------------

def settings_texts(layout, recording):
    """Every text of the settings and plates, in the order of the app, each once."""
    texts = []
    for section in layout:
        for page in section["pages"]:
            texts.append(page["title"])
            for group in page["groups"]:
                texts.append(group["title"])
                for line in group["lines"]:
                    texts += [line.get("label")] + [o.get("label") for o in line["options"]]
    for d in recording["definitions"]:
        texts += [d.get("label"), d.get("fullLabel"), d.get("tooltip"), d.get("unit")]
        if d["key"] not in NAMES:
            texts += d.get("valueLabels", [])
    texts += [t["label"] for p in recording["plates"] for t in p["plate"]["types"]]
    texts += [v["name"] for kind in ("printer", "filament", "process") for p in recording[kind] for v in p.get("variants", [])]
    # Numbers and lengths are the same everywhere.
    return [t for t in dict.fromkeys(texts) if t and not re.fullmatch(r"[\d.]+\s*(%|mm)?", t)]


def engine_messages():
    """What upstream marks as translatable in the engine. Messages with placeholders are left out: the engine fills them
    before the app sees them."""
    texts = {}
    for pattern in ENGINE_SOURCES:
        for path in sorted((ROOT / "src/libslic3r").glob(pattern)):
            for m in re.finditer(rf"\b_?(?:u8)?L\(\s*({STRING}(?:\s*{STRING})*)\s*\)", path.read_text(encoding="utf-8")):
                texts[literal(m.group(1))] = None
    return [t for t in texts if t and not re.search(r"%(\d+%|[-+.\d]*l*[a-z])", t)]


def rule_texts():
    """Why a setting is greyed out or hidden, and other names for settings. ios/Core/upstream_rules.cmake takes the rules from the
    same functions."""
    gui = ROOT / "src/slic3r/GUI"
    sources = [(gui / "ConfigManipulation.cpp").read_text(encoding="utf-8")]
    tab = (gui / "Tab.cpp").read_text(encoding="utf-8")
    heads = re.findall(r'^ {8}"([^"$]+)"\)?$', (ROOT / "ios/Core/upstream_rules.cmake").read_text(encoding="utf-8"), re.M)
    for head in heads:
        start = tab.find(f"\n{head}\n{{\n")
        if start < 0:
            raise Damaged(f"Tab.cpp has no function {head}")
        sources.append(tab[start:tab.index("\n}\n", start)])
    sources.append((gui / "ParamsPanel.cpp").read_text(encoding="utf-8"))
    texts = {}
    for source in sources:
        for m in re.finditer(rf"\b_(?:u8)?L\(\s*({STRING}(?:\s*{STRING})*)\s*\)", source):
            texts[literal(m.group(1))] = None
    return [t for t in texts if t and not re.search(r"%(\d+%|[-+.\d]*l*[a-z])", t)]


def calibration_texts():
    """Names, fields and explanations of the test prints. The core fills some sentences with values; those stay in English."""
    texts = {}
    for name in ("calibration.cpp", "calibration_prints.cpp"):
        source = (ROOT / "ios/Core/src" / name).read_text(encoding="utf-8")
        for m in re.finditer(rf"{STRING}(?:\s*{STRING})*", source):
            before, after = source[:m.start()].rstrip(), source[m.end():].lstrip()
            text = literal(m.group(0))
            # Pieces of a sentence have a plus beside them, and mistakes of the app are for its developers.
            line = source[source.rfind("\n", 0, m.start()):m.start()]
            if before.endswith("+") or after.startswith("+") or "SC_INVALID_ARGUMENT" in line or "SC_INTERNAL_ERROR" in line:
                continue
            if text.endswith(" ") or re.search(r"%[-+.\d]*l*[a-z]", text):
                continue
            if re.match(r"[A-Z]", text) and (" " in text or '"label", ' in line or "number(" in line):
                texts[text] = None
    return list(texts)


# --- What printers say ------------------------------------------------------------------------------------------------

PRINTERS = ROOT / "ios/Printers"
# Not for people: names, and errors that the clients recognise or only pass on.
NOT_SHOWN = re.compile(r"Any-Latin|Bambu Lab (A1|X1)|Metadata/|PASS |Connection was reset|Could(n't| not) |Error reading file|HTTP (1:|body)|"
                       r"Http(:| ?::)|Digest |Basic |Timeout was|Wrong password|Unknown error$|SN is different|Elegoo Centauri|Print host$|RepRapFirmware on")


def printer_errors(language):
    """English -> translation of upstream's texts for error codes, like ios/scripts/core/printer_errors.py reads them."""
    found = collections.defaultdict(collections.Counter)
    for path in sorted((ROOT / "resources/hms").glob("hms_en_*.json")):
        other = path.with_name(path.name.replace("_en_", f"_{language}_"))
        if other.exists():
            english, translated = ({e["ecode"].upper(): " ".join(e["intro"].split()) for e in json.loads(p.read_text(encoding="utf-8"))["data"]["device_error"][l]}
                                   for p, l in ((path, "en"), (other, language)))
            for code, text in english.items():
                if text and translated.get(code):
                    found[text][translated[code]] += 1
    return {text: min(all, key=lambda t: (-all[t], t)) for text, all in found.items()}


def printer_sentences():
    """What the clients can say: whole sentences from Swift, and pieces of them from C++."""
    whole, pieces = {}, {}
    for path in sorted(PRINTERS.glob("Bambu/*.swift")) + sorted(PRINTERS.glob("Search/*.swift")) + sorted(PRINTERS.glob("Hosts/Swift/*.swift")):
        for text in re.findall(r'"((?:[^"\\\n]|\\[^(]|\\\((?:[^()]|\([^()]*\))*\))*)"', path.read_text(encoding="utf-8")):
            whole[re.sub(r"\\\((?:[^()]|\([^()]*\))*\)", "%@", text).replace('\\"', '"')] = None
    for path in sorted(PRINTERS.glob("Hosts/src/*.cpp")) + sorted(PRINTERS.glob("Hosts/src/*.mm")):
        for m in re.finditer(STRING, path.read_text(encoding="utf-8")):
            pieces[literal(m.group(0))] = None
    # Only compared with what a printer says.
    compared = {"no free space", "not enough space", "not enough free space", "storage is full", "disk is full", "card is full", "currently in use",
                "currently being printed", "the next letter is a small one", "waiting for approval", "ocal network prohibited"}
    shown = lambda texts, pattern: [t for t in texts if re.match(pattern, t) and not NOT_SHOWN.match(t) and t not in compared]
    return shown(whole, r"[A-Z][A-Za-z]+ [a-z].*"), shown(pieces, r" ?[A-Za-z][A-Za-z]* [a-z]+ [A-Za-z]")


def printer_texts(language):
    path = SUPPLEMENT / f"printers.{language}.json"
    table = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    whole, pieces = printer_sentences()
    missing = [t for t in whole if re.sub(r"%@( %@)+", "%@", t) not in table] + [t for t in pieces if not any(t.strip() in known for known in table)]
    return {**printer_errors(language), **table}, {"name": "Printers", "needed": len(whole) + len(pieces), "missing": missing, "same": []}


def languages():
    catalog = json.loads(APP_TEXTS.read_text(encoding="utf-8"))
    used = {code for entry in catalog["strings"].values() for code in entry.get("localizations", {})}
    return sorted(used - {catalog["sourceLanguage"]})


def translate(language, groups, contexts):
    """Translations for one language, and for each group of texts what is missing and what is the same as in English."""
    path = CATALOGS / UPSTREAM_NAMES.get(language, language.replace("-", "_"))
    path = path / f"OrcaSlicer_{path.name}.po"
    catalog = read_catalog(path) if path.exists() else {}
    path = SUPPLEMENT / f"{language}.json"
    supplement = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {"missing": {}, "corrections": {}}
    extra = {**supplement["missing"], **supplement["corrections"]}
    table, report = {}, []
    for name, texts in groups.items():
        missing, same = [], []
        for text in texts:
            found = extra.get(text) or translation(catalog.get(text, {}), contexts.get(text, ()))
            if found is None:
                missing.append(text)
            elif found == text:
                same.append(text)
            else:
                table[text] = found
        report.append({"name": name, "needed": len(texts), "missing": missing, "same": same})
    needed = {t for texts in groups.values() for t in texts}
    unused = sorted(set(extra) - needed | {t for t in supplement["missing"] if translation(catalog.get(t, {}), contexts.get(t, ()))})
    return table, {"language": language, "groups": report, "unused": unused}


def build(layout):
    groups = {"Settings": settings_texts(layout, json.loads(DEFINITIONS.read_text(encoding="utf-8"))), "Messages": engine_messages(), "Rules": rule_texts(), "Calibrations": calibration_texts()}
    contexts = settings_contexts()
    result = {}
    for language in languages():
        table, report = translate(language, groups, contexts)
        texts, group = printer_texts(language)
        report["groups"].append(group)
        result[language] = {**texts, **table}, report
    return result


def render(reports):
    def listed(texts):
        return [f"- {json.dumps(t, ensure_ascii=False)}" for t in texts] or ["none"]

    out = ["# Translations of the engine's texts", "", "Generated by ios/scripts/app/extract_translations.py from localization/i18n.", "",
           "| Language | Texts | Needed | Translated | Same as in English | Missing |", "|---|---|---|---|---|---|"]
    for r in reports:
        for g in r["groups"]:
            missing, same = len(g["missing"]), len(g["same"])
            out.append(f"| {r['language']} | {g['name']} | {g['needed']} | {g['needed'] - missing - same} | {same} | {missing} |")
    for r in reports:
        for g in r["groups"]:
            out += ["", f"## {r['language']}, {g['name'].lower()}: missing", ""] + listed(g["missing"])
            out += ["", f"## {r['language']}, {g['name'].lower()}: same as in English", ""] + listed(g["same"])
        if r["unused"]:
            out += ["", f"## {r['language']}: in the supplement, but not needed any more", ""] + listed(r["unused"])
    return "\n".join(out) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--out", type=Path)
    action.add_argument("--check", type=Path)
    args = parser.parse_args()
    folder = args.out or args.check
    try:
        result = build(json.loads((folder / "Settings/layout.json").read_text(encoding="utf-8"))["presets"])
    except (Damaged, FileNotFoundError) as e:
        sys.exit(f"extract_translations.py: {e}")
    report = render([r for _, r in result.values()])
    if args.check:
        print(report)
        return
    for language, (table, _) in result.items():
        write(folder / f"Translations/{language}.json", json.dumps(table, ensure_ascii=False, indent=1, sort_keys=True) + "\n")
    write(folder / "translations-report.md", report)
    for language, (_, r) in result.items():
        counts = ", ".join(f"{len(g['missing'])} of {g['needed']} {g['name'].lower()}" for g in r["groups"])
        print(f"==> No {language} translation for {counts}, see {folder / 'translations-report.md'}", file=sys.stderr)


if __name__ == "__main__":
    main()
