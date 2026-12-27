#!/usr/bin/env python3
"""Zählt je Modell und Lauf falsche, fehlende und unsichere Angebote: auswerten.py <ordner> <domain-beispiel>"""
import collections, difflib, json, pathlib, subprocess, sys

ordner, beispiel = pathlib.Path(sys.argv[1]), sys.argv[2]
seiten = {s["image"]: s for s in json.loads((ordner / "erwartet.json").read_text())}
klein = lambda t: "".join(c for c in (t or "").lower() if c.isalnum())


def geprueft(angebote):
    roh = [{k: v for k, v in o.items() if k != "names"} for o in angebote]
    kept = json.loads(subprocess.run([beispiel], input=json.dumps(roh), text=True, capture_output=True, check=True).stdout)
    return [angebote[k["at"]] | {"trust": k["trust"]} for k in kept]


def passt(paare):
    """Same, Ask oder No, wie die App den gelesenen Namen einer Sache auf der Liste zuordnet"""
    roh = [[sache, {k: v for k, v in o.items() if k not in ("names", "trust")}] for sache, o in paare]
    return json.loads(subprocess.run([beispiel, "passt"], input=json.dumps(roh), text=True, capture_output=True, check=True).stdout)


def menge(o):
    if not o.get("size"):
        return None
    mal = {"kg": 1000, "l": 1000}.get(o["unit"], 1)
    return round((o.get("count") or 1) * o["size"] * mal, 1), {"kg": "g", "l": "ml"}.get(o["unit"], o["unit"])


def fehler(soll, ist):
    was = [f"{f} {ist.get(f)} statt {soll.get(f)}" for f in ("cents", "card_cents", "per", "for_packs", "min_packs", "until", "from_weekday")
           if ist.get(f) != soll.get(f)]
    if menge(soll) != menge(ist):
        was.append(f"Größe {menge(ist)} statt {menge(soll)}")
    if klein(ist.get("brand")) != klein(soll.get("brand")):
        was.append(f"Marke {ist.get('brand')} statt {soll.get('brand')}")
    return was


laeufe = collections.defaultdict(list)
for datei in sorted((ordner / "probe/antworten").glob("*.json")):
    antwort = json.loads(datei.read_text())
    laeufe[antwort["model"], antwort["run"]].append(antwort)

for (modell, lauf), antworten in laeufe.items():
    zahl, zeilen = collections.Counter(), []
    pages = [p for a in antworten for p in (a["answer"] or {}).get("pages", [])]
    for nr, s in seiten.items():
        soll = geprueft(s["offers"])
        ist = geprueft([o for a in antworten for o in (a["answer"] or {}).get("offers", []) if o["image"] == nr])
        for p in (p for p in pages if p["image"] == nr):
            tage = [p.get(k) and (p[k]["day"], p[k]["month"]) for k in ("from", "until")]
            if p.get("shop") not in (None, s["shop"]) or any(t and t != tuple(z) for t, z in zip(tage, (s["von"], s["bis"]))):
                zahl["falsch"] += 1
                zeilen.append(f"FALSCH Seite {nr}: {p}")
        if not any(p["image"] == nr and p.get("shop") for p in pages):
            zeilen.append(f"Laden nicht gelesen, Seite {nr}")
        paare = sorted(((difflib.SequenceMatcher(None, klein(a["raw"]), klein(b["raw"])).ratio(), i, j)
                        for i, a in enumerate(soll) for j, b in enumerate(ist)), reverse=True)
        zu, weg = {}, set()
        for r, i, j in paare:
            if r > 0.55 and i not in zu and j not in weg:
                zu[i] = j
                weg.add(j)
        for i, a in enumerate(soll):
            if i not in zu:
                zahl["fehlt"] += 1
                zeilen.append(f"fehlt: {a['raw']}")
                continue
            b = ist[zu[i]]
            sicher = b["trust"] in ("Sure", "NoVerdict")
            if sicher and (was := fehler(a, b)) or sicher and a["trust"] == "Unsure":
                zahl["falsch"] += 1
                zeilen.append(f"FALSCH {a['raw']}: {fehler(a, b) or 'müsste unsicher sein'}")
            elif not sicher and a["trust"] != "Unsure":
                zahl["unsicher"] += 1
                zeilen.append(f"unsicher: {a['raw']} {fehler(a, b)}")
            else:
                zahl["richtig"] += 1
            stufen = passt([(n, b) for n in a["names"]])
            stufe = next(s for s in ("Same", "Ask", "No") if s in stufen)
            zahl["Liste " + stufe] += 1
            # streng gezählt ist auch ein Name falsch, der erst nachfragt
            if stufe != "Same" or (sicher and fehler(a, b)):
                zahl["falsch, streng"] += 1
            if stufe == "No":
                zeilen.append(f"passt zu nichts: {a['raw']} als {b['name']}")
        for j, b in enumerate(ist):
            if j not in weg and b["trust"] in ("Sure", "NoVerdict"):
                zahl["falsch"] += 1
                zeilen.append(f"FALSCH, gibt es nicht: {b['raw']} {b.get('cents')}")
    print(f"\n== {modell} Lauf {lauf}: {dict(zahl)}, Sekunden {[round(a['secs'], 1) for a in antworten]}, Token {[a['tokens'] for a in antworten]}")
    print("\n".join(zeilen))
