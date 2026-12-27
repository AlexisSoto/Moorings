#!/usr/bin/env python3
"""Fails when a text of the app has no English translation, or one with other placeholders.

Usage: check-strings.py <folder of .stringsdata, written by the compiler> <Localizable.strings>
"""
import json, pathlib, plistlib, re, subprocess, sys

folder, strings = pathlib.Path(sys.argv[1]), sys.argv[2]
translations = plistlib.loads(subprocess.run(
    ["plutil", "-convert", "xml1", "-o", "-", strings], check=True, capture_output=True).stdout)

used = set()
for file in folder.glob("*.stringsdata"):
    # One left by a source file that is gone.
    if not any(pathlib.Path("Sources").glob(f"*/{file.stem}.swift")):
        continue
    data = file.read_bytes()
    data = plistlib.loads(data) if data.startswith((b"bplist", b"<?xml")) else json.loads(data)
    used |= {text["key"] for table in data["tables"].values() for text in table}


def placeholders(text):
    """What each argument is, in the order of the code, `%2$@` or not."""
    found = re.findall(r"%(?:(\d+)\$)?(lld|llu|d|@)", text)
    return sorted((int(position or index + 1), kind) for index, (position, kind) in enumerate(found))


problems = [] if used else ["no text extracted by the compiler"]
for key in sorted(used):
    if key in translations:
        if placeholders(key) != placeholders(translations[key]):
            problems.append(f"other placeholders: {key!r}")
    elif re.search(r"[^\W\d_]", re.sub(r"%(lld|llu|d|@)", "", key)):
        problems.append(f"not translated: {key!r}")
problems += [f"no longer used: {key!r}" for key in sorted(translations.keys() - used)] if used else []
sys.exit("\n".join(problems) or None)
