#!/usr/bin/env python3
"""Turn the scenario's log of relayed letters (.scenario/letters.jsonl) into the input of
rebuild-letters.ts, naming each letter NN-author-word. Authors are named from the *_ADDR lines
of .scenario/keys.env (addresses only; keys are not read).

    python3 souspli/letters-input.py .scenario/letters.jsonl .scenario/keys.env > input.json
"""
import json
import sys

names = {}
for line in open(sys.argv[2]):
    k, _, v = line.strip().partition("=")
    if k.endswith("_ADDR"):
        names[v.lower()] = k[:-5].lower()

out = []
for i, line in enumerate(l for l in open(sys.argv[1]) if l.strip()):
    letter = json.loads(line)
    who = names.get(letter.pop("author").lower(), "unknown")
    word = letter.get("stance") or letter.get("state")
    letter["name"] = f"{i + 1:02d}-{who}-{word}"
    out.append(letter)
json.dump(out, sys.stdout, indent=1)
