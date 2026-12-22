#!/usr/bin/env python3
"""Lists the texts of the app that go through L("...") and checks the translations.

python3 scripts/app/l10n-keys.py          checks ru.lproj, exit 1 when something is missing
python3 scripts/app/l10n-keys.py --list   prints every key as JSON: {key: [files]}
"""
import glob, json, os, re, sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../app")
TABLE = os.path.join(ROOT, "Sources/BubbleZip/Localization/ru.lproj/Localizable.strings")
ESC = {"n": "\n", "t": "\t", '"': '"', "\\": "\\", "'": "'"}


def literal(s, i):
    """Reads the Swift string that starts at s[i] == '"'. Returns (key, end)."""
    out, i = [], i + 1
    while s[i] != '"':
        if s[i] != "\\":
            out.append(s[i]); i += 1
        elif s[i + 1] == "(":
            depth, i = 1, i + 2
            while depth:
                if s[i] == '"':
                    i = literal(s, i)[1]; continue
                depth += {"(": 1, ")": -1}.get(s[i], 0); i += 1
            out.append("%@")
        elif s[i + 1] == "u":
            m = re.match(r"\\u\{([0-9a-fA-F]+)\}", s[i:])
            out.append(chr(int(m[1], 16))); i += m.end()
        else:
            out.append(ESC[s[i + 1]]); i += 2
    return "".join(out), i + 1


def keys():
    found = {}
    for f in sorted(glob.glob(ROOT + "/Sources/**/*.swift", recursive=True)):
        s = open(f, encoding="utf-8").read()
        for m in re.finditer(r'\bL(?:Key)?\(\s*(?=")', s):
            line = s[s.rfind("\n", 0, m.start()) + 1:m.start()]
            if line.lstrip().startswith("//"):
                continue
            found.setdefault(literal(s, m.end())[0], []).append(os.path.basename(f)[:-6])
    # The root helper answers in English; the app translates its errors by the same patterns.
    s = open(ROOT + "/Sources/BubbleZipHelper/main.swift", encoding="utf-8").read()
    for m in re.finditer(r'HelperError\.step\((?=")', s):
        found.setdefault(literal(s, m.end())[0], []).append("Helper")
    return found


def helper_patterns():
    s = open(ROOT + "/Sources/BubbleZipCore/HelperText.swift", encoding="utf-8").read()
    return {literal(s, m.start(1))[0] for m in re.finditer(r'^\s+(")', s, re.M)}


def table(path=TABLE):
    s, out = open(path, encoding="utf-8").read(), {}
    un = lambda t: re.sub(r"\\(.)", lambda m: ESC[m[1]], t)
    for m in re.finditer(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', s, re.M):
        out[un(m[1])] = un(m[2])
    return out


def holes(t):
    return len(re.findall(r"%(?:\d\$)?@", t))


if __name__ == "__main__":
    k = keys()
    if "--list" in sys.argv:
        print(json.dumps(k, ensure_ascii=False, indent=0)); sys.exit()
    t = table()
    bad = [f"no translation: {x!r} ({k[x][0]})" for x in k if not t.get(x)]
    bad += [f"values do not match: {x!r}" for x in t if x in k and holes(x) != holes(t[x])]
    bad += [f"not in HelperText.patterns: {x!r}" for x in k if "Helper" in k[x] and "%@" in x and x not in helper_patterns()]
    print("\n".join(bad)); print(f"{len(k)} texts, {len(t)} translated, {len(bad)} problems")
    sys.exit(bool(bad))
