import json, re, sys, datetime, pathlib

out = pathlib.Path(sys.argv[1])
kind = sys.argv[2] if len(sys.argv) > 2 else "motivation"
out.mkdir(parents=True, exist_ok=True)
for f in out.glob("*.json"):
    f.unlink()

def D(n):
    # D(1) = 2026-11-02, ein Montag
    return (datetime.date(2026, 11, 1) + datetime.timedelta(days=n)).isoformat()

def task(rule, start, done=(), proof=(), deleted=None, changes=()):
    rules = [(start, rule), *changes]
    t = {"rules": [{"from_day": D(d), "rule": r} for d, r in rules], "start_day": D(start)}
    if deleted is not None:
        t["deleted_day"] = D(deleted)
    days = sorted(set(done) | set(proof))
    t["done"] = [{"day": D(d), "with_proof": True} if d in proof else {"day": D(d)} for d in days]
    return t

def boost(day, n=4):
    return [task("once", day, proof=[day]) for _ in range(n)]

def ev(kind, for_day, on_day, seq):
    return {"kind": kind, "for_day": D(for_day), "on_day": D(on_day), "seq": seq}

def M(hhmm):
    h, m = hhmm.split(":")
    return int(h) * 60 + int(m)

def L(n, hhmm):
    return f"{D(n)}T{hhmm}"

# genommen zur Einnahmezeit, counts als (Tag, Stück, Uhrzeit)
def med(id, start, slots, taken=(), deleted=None, changes=(), counts=(), per_intake=1, warn_days=7,
        restart_of=None):
    m = {"id": id, "start": D(start)}
    if deleted is not None:
        m["deleted_day"] = D(deleted)
    m["slots"] = [{"from": D(d), "slots_min": [M(s) for s in ss]} for d, ss in [(start, slots), *changes]]
    m["intakes"] = [{"day": D(d), "slot_min": M(to[0] if to else s), "amount": per_intake, "taken_at": L(d, s)}
                    for d, s, *to in taken]
    m["counts"] = [{"amount": n, "counted_at": L(d, at)} for d, n, at in counts]
    m["per_intake"] = per_intake
    m["warn_days"] = warn_days
    if restart_of is not None:
        m["restart_of"] = restart_of
    return m

def meds_on(switches):
    return [{"from": D(d), "on": on} for d, on in switches]

cases = []
def case(name, fall, first, today, tasks, expect, goals=None, goal_days=None, auto=None, events=None, meds=None,
         on=None):
    inp = {"first_day": D(first), "today": D(today), "tasks": tasks}
    if goals:
        inp["goals"] = [{"from_day": D(d), "goal": g} for d, g in goals]
    if goal_days:
        inp["goal_days"] = [{"day": D(d), "goal": g} for d, g in goal_days]
    if auto:
        inp["auto"] = [{"from_day": D(d), "enabled": on} for d, on in auto]
    if events:
        inp["events"] = events
    if meds:
        inp["meds"] = meds
    if on:
        inp["meds_on"] = meds_on(on)
    if "rescuable" in expect:
        expect["rescuable"] = [{"day": D(d), "until": D(d + 2)} for d in expect["rescuable"]]
    cases.append((name, {"fall": fall, "input": inp, "expect": expect}))

MOFR = {"weekdays": 31}

case("bonus_nach_sieben_tagen", "Ziel 1 an 7 Tagen in Folge: Bonus an Tag 7", 1, 7,
     [task("daily", 1, done=range(1, 8))], goals=[(1, 1)],
     expect={"streak": 7, "total": 7, "tokens": 1, "points": 7, "today": "Reached", "next_token": "Points",
             "goal_today": 1, "done_today": 1})

case("zehn_punkte_ein_token_nachweis_doppelt", "Nachweis zählt 2: 3+3+3+1 = 10 Punkte an Tag 4", 1, 4,
     [task("daily", 1, proof=[1, 2, 3]), task("daily", 1, done=[1, 2, 3, 4])],
     expect={"streak": 4, "tokens": 1, "points": 0})

case("hoechstens_ein_token_pro_tag",
     "Tag 7 bringt Punkte-Token und Streak 7: Bonus am Morgen von Tag 8, die 10 Punkte von Tag 8 erst an Tag 9", 1, 9,
     [task("daily", 1, done=range(1, 9), proof=[7, 8]), task("once", 1, proof=[7]), task("once", 1, done=[7])] + boost(8),
     expect={"streak": 8, "total": 8, "tokens": 3, "points": 0, "today": "Open"})

case("kappung_bei_15_nachweisen", "15 Abschlüsse mit Nachweis an einem Tag: 30 Punkte, gekappt auf 10, 1 Token", 1, 2,
     [task("daily", 1, done=[2] if n == 0 else [], proof=[1]) for n in range(15)],
     expect={"streak": 2, "tokens": 1, "points": 1, "today": "Reached"})

case("vorrat_voll_punkte_bleiben_bei_10",
     "5 Tokens nach Tag 5, Tag 6 bleibt bei 10 Punkten, Tag 7 wird gerettet, Tag 8 morgens Übertrag", 1, 8,
     [task("daily", 1, proof=range(1, 7)) for _ in range(5)],
     expect={"tokens": 5, "points": 0, "yesterday": "Rescued", "today": "Open", "streak": 7, "total": 7,
             "next_token": "StockFull"})

case("auto_rettung_am_tagesende", "Tag 3 verpasst, 1 Token: am Ende von Tag 3 gerettet", 1, 4,
     [task("daily", 1, done=[2], proof=[1])] + boost(1),
     expect={"yesterday": "Rescued", "tokens": 0, "points": 1, "streak": 3, "total": 3, "rescuable": [], "today": "Open"})

case("auto_rettung_mit_token_von_m_plus_2", "Tag 2 verpasst, Token erst an Tag 4 verdient: Tag 2 wird am Ende von Tag 4 gerettet", 1, 5,
     [task("daily", 1, done=[1, 3], proof=[4])] + boost(4),
     expect={"tokens": 0, "points": 0, "rescuable": [], "streak": 4, "total": 4, "yesterday": "Reached"})

case("zwei_verpasst_ein_token_keine_ausgabe", "Ziel 6, Tag 2 und 3 verpasst, an Tag 3 nur 1 Token: nichts wird ausgegeben", 1, 4,
     [task("daily", 1, done=[1], proof=[3] if n < 2 else []) for n in range(6)], goals=[(1, 6)],
     expect={"tokens": 1, "points": 0, "rescuable": [2, 3], "streak": 1, "total": 1, "today": "Open"})

case("automatik_aus_am_ausgabetag", "Automatik ab Tag 3 aus: Token von Tag 3 rettet Tag 2 nicht", 1, 4,
     [task("daily", 1, done=[1], proof=[3])] + boost(3), auto=[(3, False)],
     expect={"tokens": 1, "points": 0, "rescuable": [2], "streak": 2, "yesterday": "Reached"})

case("manuelle_rettung_m_plus_2_gilt_m_plus_3_nicht",
     "Tag 3 an Tag 5 gerettet, Tag 4 an Tag 7 zu spät", 1, 7,
     [task("daily", 1, done=[5, 6, 7], proof=[1, 2])] + boost(1) + boost(2), auto=[(1, False)],
     events=[ev("rescue", 3, 5, 1), ev("rescue", 4, 7, 2)],
     expect={"tokens": 1, "points": 3, "streak": 3, "total": 6, "rescuable": [], "today": "Reached"})

case("rettung_morgens_token_nachmittags", "Rettung für Tag 2 vor dem zehnten Punkt an Tag 3 gilt trotzdem", 1, 3,
     [task("daily", 1, done=[1], proof=[3])] + boost(3), events=[ev("rescue", 2, 3, 1)],
     expect={"today": "Reached", "yesterday": "Rescued", "tokens": 0, "points": 0, "streak": 3, "rescuable": []})

case("kein_kreis_bonus_rettung", "Tage 1-5 erreicht, 6 verpasst ohne Token, 7 erreicht: kein Bonus", 1, 7,
     [task("daily", 1, done=[1, 2, 3, 4, 5, 7])],
     expect={"tokens": 0, "points": 6, "streak": 6, "total": 6, "rescuable": [6]})

case("ruhetag_mit_token", "Heute geht nichts, 1 Token im Vorrat", 1, 2,
     [task("daily", 1, proof=[1])] + boost(1), events=[ev("rest", 2, 2, 1)],
     expect={"today": "Rest", "tokens": 0, "rest_today": True, "streak": 2, "total": 1, "pause_free": True})

case("ruhetag_ziel_doch_erreicht", "Ruhetag genommen, Ziel trotzdem erreicht: Token kommt zurück", 1, 2,
     [task("daily", 1, done=[2], proof=[1])] + boost(1), events=[ev("rest", 2, 2, 1)],
     expect={"today": "Reached", "tokens": 1, "points": 1, "rest_today": True, "streak": 2, "total": 2})

case("ruhetag_an_freiem_tag", "Morgen frei für Samstag ohne fällige Aufgabe: Token kommt zurück", 1, 6,
     [task(MOFR, 1, done=[2, 3, 4, 5], proof=[1])] + boost(1), events=[ev("rest", 6, 5, 1)],
     expect={"today": "Free", "tokens": 1, "points": 4, "rest_today": True, "streak": 5})

case("pause_einmal_pro_woche", "Ohne Token: Pause am Dienstag gilt, die zweite am Donnerstag nicht", 1, 5,
     [task("daily", 1, done=[1, 3, 5])], events=[ev("rest", 2, 2, 1), ev("rest", 4, 4, 2)],
     expect={"pause_free": False, "pause_free_tomorrow": False, "rescuable": [4], "yesterday": "Missed", "streak": 3,
             "tokens": 0, "rest_today": False})

case("zwei_ruhetage_selber_tag", "Zwei Rest-Ereignisse für denselben Tag kosten nur 1 Token", 1, 3,
     [task("daily", 1, proof=[1, 2])] + boost(1) + boost(2), events=[ev("rest", 3, 3, 1), ev("rest", 3, 3, 2)],
     expect={"today": "Rest", "tokens": 1, "rest_today": True, "streak": 3})

case("stornierter_ruhetag_ohne_wirkung", "Das stornierte Rest-Ereignis übergibt Dart nicht", 1, 2,
     [task("daily", 1, proof=[1])] + boost(1),
     expect={"today": "Open", "tokens": 1, "rest_today": False, "pause_free": True})

case("morgen_frei_blockiert_auto_rettung_nicht", "Morgen frei an Tag 2, Tag 2 verpasst: Token rettet Tag 2, Tag 3 wird Pause", 1, 3,
     [task("daily", 1, proof=[1])] + boost(1), events=[ev("rest", 3, 2, 1)],
     expect={"today": "Pause", "yesterday": "Rescued", "tokens": 0, "pause_free": False, "rest_today": True, "streak": 2})

case("freies_wochenende_bricht_streak_nicht", "Nur Werktagsaufgabe, Samstag und Sonntag frei", 1, 8,
     [task(MOFR, 1, done=[1, 2, 3, 4, 5, 8])],
     expect={"streak": 6, "total": 6, "today": "Reached", "tokens": 0, "points": 6})

case("zielaenderung_ab_morgen", "Ziel 3 ab morgen, heute gilt noch 1", 1, 3,
     [task("daily", 1, done=[1, 2, 3]), task("daily", 1), task("daily", 1)], goals=[(1, 1), (4, 3)],
     expect={"today": "Reached", "streak": 3, "total": 3, "goal_today": 1, "done_today": 1})

case("ereignis_vor_first_day", "Pause für Tag 2 vor first_day verbraucht nichts, Abschlüsse davor zählen nicht", 3, 4,
     [task("daily", 1, done=[1, 2, 3, 4])], events=[ev("rest", 2, 1, 1)],
     expect={"pause_free": True, "streak": 2, "total": 2, "points": 2, "yesterday": "Reached"})

case("geloeschte_aufgabe_ab_loeschtag_nicht_faellig", "Einzige Aufgabe an Tag 3 gelöscht: Tag 3 und 4 sind frei", 1, 4,
     [task("daily", 1, done=[1, 2], deleted=3)],
     expect={"today": "Free", "yesterday": "Free", "rescuable": [], "streak": 2, "total": 2, "goal_today": 0, "done_today": 0})

case("heute_geht_nichts_mit_token_vom_mittag",
     "Ziel 6, morgens kein Token, der 10. Punkt bringt eins, danach Heute geht nichts: Ruhetag mit Token", 1, 2,
     [task("daily", 1, done=[1], proof=[2] if n < 2 else []) for n in range(6)], goals=[(1, 6)],
     events=[ev("rest", 2, 2, 1)],
     expect={"today": "Rest", "tokens": 0, "points": 0, "pause_free": True, "rest_today": True, "streak": 2,
             "goal_today": 6, "done_today": 2})

case("erledigt_und_geloescht_zaehlt_als_erreicht", "Einzige Aufgabe heute erledigt und heute gelöscht: Reached statt Free", 1, 2,
     [task("daily", 1, done=[1, 2], deleted=2)],
     expect={"today": "Reached", "total": 2, "streak": 2, "points": 2, "goal_today": 1, "done_today": 1})

case("rueckdatierter_ruhetag_gilt_nicht", "Rest für Tag 2, angelegt an Tag 3: ignoriert, Tag 2 bleibt verpasst", 1, 3,
     [task("daily", 1, proof=[1])] + boost(1), auto=[(1, False)], events=[ev("rest", 2, 3, 1)],
     expect={"yesterday": "Missed", "tokens": 1, "rescuable": [2], "rest_today": False, "today": "Open"})

case("ungueltiges_morgen_frei_dann_heute_geht_nichts",
     "Pause an Tag 1 verbraucht, Morgen frei für Tag 2 ohne Token ungültig, mittags ein Token, dann Heute geht nichts: Ruhetag",
     1, 2, [task("daily", 1, proof=[2] if n < 5 else []) for n in range(6)], goals=[(1, 6)],
     events=[ev("rest", 1, 1, 1), ev("rest", 2, 1, 2), ev("rest", 2, 2, 3)],
     expect={"today": "Rest", "rest_today": True, "yesterday": "Pause", "tokens": 0, "points": 0, "pause_free": False,
             "streak": 1, "goal_today": 6, "done_today": 5})

case("regelwechsel_woechentlich_zu_taeglich",
     "Ziel 2, A täglich, B 1×/Woche, 14 Tage geschafft, B ab heute täglich: Streak und Gesamt bleiben", 1, 15,
     [task("daily", 1, done=range(1, 15)), task({"per_week": 1}, 1, done=[1, 8], changes=[(15, "daily")])], goals=[(1, 2)],
     expect={"streak": 14, "total": 14, "today": "Open", "yesterday": "Reached", "rescuable": [], "goal_today": 2, "done_today": 0})

case("regelwechsel_werktage_zu_taeglich",
     "Mo-Fr zwei Wochen erledigt, ab Samstag täglich: vergangene Wochenenden bleiben frei", 1, 13,
     [task(MOFR, 1, done=[1, 2, 3, 4, 5, 8, 9, 10, 11, 12], changes=[(13, "daily")])], goals=[(1, 3)],
     expect={"streak": 10, "total": 10, "today": "Open", "yesterday": "Reached", "rescuable": [], "goal_today": 1, "done_today": 0})

case("bonus_bei_vollem_vorrat_verfaellt",
     "56 Tage mit Nachweis, Vorrat lange voll, dann 5 Ruhetage: kein versteckter Bonus füllt nach", 1, 61,
     [task("daily", 1, proof=range(1, 57))], events=[ev("rest", d, d, d) for d in range(57, 62)],
     expect={"today": "Rest", "tokens": 1, "points": 0, "streak": 61, "total": 56, "next_token": "Points"})

case("rueckgabe_bei_vollem_vorrat_als_punkte",
     "Morgen frei bei vollem Vorrat, Tag doch erreicht und Vorrat wieder voll: das Token kommt als 10 Punkte zurück", 1, 6,
     [task("daily", 1, proof=range(1, 7)) for _ in range(5)], events=[ev("rest", 6, 5, 1)],
     expect={"today": "Reached", "rest_today": True, "tokens": 5, "points": 10, "next_token": "StockFull", "streak": 6})

case("gewaehlte_pause_bleibt_pause",
     "9 Punkte, kein Token, Pause gewählt, danach der 10. Punkt ohne Ziel: Pause verbraucht, das Token bleibt", 1, 4,
     [task("daily", 1, done=[1, 2, 3, 4]), task("daily", 1, proof=[1, 2, 3])], goals=[(1, 2)],
     events=[ev("pause", 4, 4, 1)],
     expect={"today": "Pause", "rest_today": True, "tokens": 1, "points": 0, "pause_free": False, "streak": 3,
             "goal_today": 2, "done_today": 1})

case("rueckgaengig_nach_rettung",
     "Rettung mit dem Token vom 10. Punkt, Abschluss danach rückgängig: Tag 2 ist wieder rettbar", 1, 3,
     [task("daily", 1, done=[3], proof=[1])] + boost(1, 3), events=[ev("rescue", 2, 3, 1)],
     expect={"yesterday": "Missed", "rescuable": [2], "tokens": 0, "points": 9, "today": "Reached", "next_token": "Points"})

case("pause_sonntag_und_montag", "Pause am Sonntag und am Montag: neue ISO-Woche, beide gelten", 1, 8,
     [task("daily", 1, done=range(1, 7))], events=[ev("rest", 7, 7, 1), ev("rest", 8, 8, 2)],
     expect={"today": "Pause", "yesterday": "Pause", "pause_free": False, "pause_free_tomorrow": False, "streak": 6,
             "tokens": 0, "rescuable": []})

case("pause_jahreswechsel_w53",
     "Pause Do 31.12., Fr 1.1. noch W53 und ungültig, Mo 4.1. ist W01 und gilt", 59, 64,
     [task("daily", 59, done=[59, 62, 63])], events=[ev("rest", 60, 60, 1), ev("rest", 61, 61, 2), ev("rest", 64, 64, 3)],
     expect={"today": "Pause", "rest_today": True, "pause_free": False, "streak": 2, "total": 3, "rescuable": [],
             "yesterday": "Reached"})

case("ein_token_zwei_rettbare_tage_nach_seq", "Tag 2 und 3 verpasst, 1 Token, zwei Rettungen: die frühere nach seq gilt", 1, 4,
     [task("daily", 1, done=[4], proof=[1])] + boost(1), auto=[(1, False)],
     events=[ev("rescue", 2, 4, 2), ev("rescue", 3, 4, 1)],
     expect={"yesterday": "Rescued", "rescuable": [2], "tokens": 0, "streak": 3, "today": "Reached"})

case("pause_am_sonntag_morgen_wieder_frei", "Pause am Sonntag: diese Woche weg, ab Montag wieder da", 1, 7,
     [task("daily", 1, done=range(1, 7))], events=[ev("rest", 7, 7, 1)],
     expect={"today": "Pause", "pause_free": False, "pause_free_tomorrow": True})

case("volle_punkte_token_kommt_morgen", "Bonus am Morgen von Tag 8, danach 10 Punkte: das Punkte-Token kommt morgen", 1, 8,
     [task("daily", 1, done=range(1, 9), proof=[7, 8]), task("once", 1, proof=[7]), task("once", 1, done=[7])] + boost(8),
     expect={"tokens": 2, "points": 10, "next_token": "Tomorrow", "today": "Reached"})

case("alle_n_tage_ab_letztem_erledigen",
     "Alle 3 Tage, Tag 4 verpasst und an Tag 5 nachgeholt: Tag 6 und 7 frei, Tag 8 wieder fällig", 1, 8,
     [task({"every_n_days": 3}, 1, done=[1, 5])],
     expect={"today": "Open", "yesterday": "Free", "streak": 1, "total": 2, "points": 2, "rescuable": [],
             "goal_today": 1, "done_today": 0})

case("alle_n_tage_spaetes_abhaken_aendert_vergangenheit_nicht",
     "Alle 3 Tage, an Tag 4 und 5 offen geblieben, an Tag 6 erledigt: Tag 4 und 5 bleiben verpasst und rettbar", 1, 6,
     [task({"every_n_days": 3}, 1, done=[1, 6])],
     expect={"today": "Reached", "yesterday": "Missed", "rescuable": [4, 5], "streak": 2, "total": 2, "tokens": 0})

case("regelwechsel_taeglich_zu_alle_n_tage",
     "Täglich an Tag 1-5 erledigt, ab Tag 6 alle 3 Tage: Tag 6 und 7 frei, Tag 8 fällig, Streak bleibt", 1, 8,
     [task("daily", 1, done=range(1, 6), changes=[(6, {"every_n_days": 3})])],
     expect={"today": "Open", "yesterday": "Free", "streak": 5, "total": 5, "rescuable": [], "goal_today": 1,
             "done_today": 0})

case("alle_n_tage_vor_dem_ersten_erledigen_offen",
     "Alle 7 Tage ab Tag 2, nie erledigt: Tag 1 frei, ab Tag 2 jeden Tag fällig", 1, 3,
     [task({"every_n_days": 7}, 2)],
     expect={"today": "Open", "yesterday": "Missed", "rescuable": [2], "streak": 0, "total": 0, "goal_today": 1,
             "done_today": 0})

case("quiet_aendert_nichts_an_der_motivation",
     "Pause am Montag verbraucht, Dienstag Heute geht nichts ohne Token: quiet macht den Tag nur stumm", 1, 2,
     [task("daily", 1)], events=[ev("rest", 1, 1, 1), ev("quiet", 2, 2, 2)],
     expect={"today": "Open", "yesterday": "Pause", "rest_today": False, "quiet_today": True, "tokens": 0,
             "pause_free": False, "streak": 0, "rescuable": []})

case("ungueltiges_morgen_frei_ist_nicht_stumm",
     "Pause am Montag verbraucht, Morgen frei für Dienstag ohne Token: Dienstag zählt normal und ist nicht stumm", 1, 2,
     [task("daily", 1)], events=[ev("rest", 1, 1, 1), ev("rest", 2, 1, 2)],
     expect={"today": "Open", "yesterday": "Pause", "rest_today": False, "quiet_today": False, "tokens": 0,
             "pause_free": False})

TWICE = ["08:00", "20:00"]

case("medikament_zaehlt_wenn_alle_einnahmen",
     "Ziel 2, Aufgabe und Medikament mit beiden Einnahmen an Tag 1-3: jeder Tag erreicht, das Medikament bringt 1 Punkt", 1, 3,
     [task("daily", 1, done=[1, 2, 3])], goals=[(1, 2)],
     meds=[med("m", 1, TWICE, taken=[(d, s) for d in (1, 2, 3) for s in TWICE])], on=[(1, True)],
     expect={"today": "Reached", "streak": 3, "total": 3, "points": 6, "goal_today": 2, "done_today": 2})

case("medikament_eine_von_zwei_offen",
     "Ziel 2, Aufgabe erledigt, vom Medikament nur die Einnahme um 08:00: gestern verpasst, heute offen", 1, 2,
     [task("daily", 1, done=[1, 2])], goals=[(1, 2)],
     meds=[med("m", 1, TWICE, taken=[(1, "08:00"), (2, "08:00")])], on=[(1, True)],
     expect={"today": "Open", "yesterday": "Missed", "rescuable": [1], "streak": 0, "total": 0, "points": 2,
             "goal_today": 2, "done_today": 1})

case("bereich_aus_aendert_vergangenheit_nicht",
     "zwei Wochen täglich genommen, Bereich heute aus: die zwei Wochen bleiben, heute ist nichts fällig", 1, 15,
     [], meds=[med("m", 1, ["08:30"], taken=[(d, "08:30") for d in range(1, 15)])], on=[(1, True), (15, False)],
     expect={"today": "Free", "yesterday": "Reached", "streak": 14, "total": 14, "tokens": 3, "points": 4,
             "goal_today": 0, "done_today": 0})

case("einnahmezeit_geaendert_aendert_vergangenheit_nicht",
     "Ab heute zweimal täglich statt einmal: Tag 1 und 2 mit einer Einnahme bleiben erreicht, heute fehlt die zweite", 1, 3,
     [], meds=[med("m", 1, ["08:00"], changes=[(3, TWICE)], taken=[(1, "08:00"), (2, "08:00"), (3, "08:00")])],
     on=[(1, True)],
     expect={"today": "Open", "yesterday": "Reached", "streak": 2, "total": 2, "points": 2, "rescuable": [],
             "goal_today": 1, "done_today": 0})

case("medikament_heute_abgesetzt_nach_einnahme",
     "Ziel 2, Aufgabe und Medikament erledigt, danach heute abgesetzt: die Einnahme zählt weiter, der Tag bleibt erreicht",
     1, 2, [task("daily", 1, done=[1, 2])], goals=[(1, 2)],
     meds=[med("m", 1, ["08:00"], deleted=2, taken=[(1, "08:00"), (2, "08:00")])], on=[(1, True)],
     expect={"today": "Reached", "streak": 2, "total": 2, "points": 4, "goal_today": 2, "done_today": 2})

case("bereich_heute_aus_nach_einnahme",
     "Medikament heute genommen, danach Bereich aus: die Einnahme zählt weiter, der Tag bleibt erreicht", 1, 2,
     [], meds=[med("m", 1, ["08:00"], taken=[(1, "08:00"), (2, "08:00")])], on=[(1, True), (2, False)],
     expect={"today": "Reached", "streak": 2, "total": 2, "points": 2, "goal_today": 1, "done_today": 1})

case("ziel_nur_fuer_heute",
     "Ziel 3, heute voller Tag und Ziel nur für heute 1: eine erledigte Sache reicht", 1, 2,
     [task("daily", 1, done=[1, 2]), task("daily", 1, done=[1]), task("daily", 1, done=[1])], goals=[(1, 3)],
     goal_days=[(2, 1)],
     expect={"today": "Reached", "yesterday": "Reached", "streak": 2, "total": 2, "goal_today": 1, "done_today": 1})

case("ziel_nur_fuer_heute_laesst_geplante_aenderung_morgen",
     "Ziel 3, für Tag 3 schon Ziel 2 geplant, Tag 2 nur für sich auf 1: Tag 2 erreicht, an Tag 3 gilt wieder die Historie mit 2",
     1, 3, [task("daily", 1, done=[1, 2, 3]), task("daily", 1, done=[1]), task("daily", 1, done=[1])],
     goals=[(1, 3), (3, 2)], goal_days=[(2, 1)],
     expect={"today": "Open", "yesterday": "Reached", "streak": 2, "total": 2, "goal_today": 2, "done_today": 1})

case("bereich_am_selben_tag_an_und_aus_nach_einnahme",
     "Bereich heute eingeschaltet, Medikament genommen, danach aus: das Aus überschreibt das An von heute, "
     "die Einnahme zählt trotzdem", 1, 1,
     [], meds=[med("m", 1, ["08:00"], taken=[(1, "08:00")])], on=[(1, False)],
     expect={"today": "Reached", "streak": 1, "total": 1, "points": 1, "goal_today": 1, "done_today": 1})

# bei Gelegenheit: zählt als erledigt, aber nie als fällig
case("bei_gelegenheit_macht_freien_tag_geschafft", "Nichts fällig, Haushaltssache an Tag 1 und 3 abgehakt, Tag 2 bleibt frei",
     1, 3, [task({"loose": 7}, 1, done=[1, 3])],
     expect={"today": "Reached", "yesterday": "Free", "streak": 2, "total": 2, "points": 2, "goal_today": 1,
             "done_today": 1})

case("bei_gelegenheit_reicht_bei_ziel_zwei", "Ziel 2, eine Aufgabe offen, eine Haushaltssache abgehakt: 1/1", 1, 1,
     [task("daily", 1), task({"loose": 7}, 1, done=[1])], goals=[(1, 2)],
     expect={"today": "Reached", "goal_today": 1, "done_today": 1})

case("bei_gelegenheit_zweimal_bei_ziel_drei", "Ziel 3, nichts fällig, zwei Haushaltssachen abgehakt: 2/2", 1, 1,
     [task({"loose": 7}, 1, done=[1]), task({"loose": 3}, 1, done=[1])], goals=[(1, 3)],
     expect={"today": "Reached", "goal_today": 2, "done_today": 2})

case("bei_gelegenheit_nicht_abgehakt_aendert_nichts",
     "Aufgabe an Tag 1 erledigt, an Tag 2 verpasst, heute offen; die Haushaltssache hat nie einen Haken", 1, 3,
     [task("daily", 1, done=[1]), task({"loose": 2}, 1)],
     expect={"today": "Open", "yesterday": "Missed", "rescuable": [2], "streak": 1, "total": 1, "points": 1,
             "goal_today": 1, "done_today": 0})

case("regelwechsel_alle_n_tage_zu_bei_gelegenheit",
     "Alle 3 Tage, an Tag 4 verpasst, ab Tag 5 bei Gelegenheit: Tag 4 bleibt verpasst, danach ist frei", 1, 6,
     [task({"every_n_days": 3}, 1, done=[1], changes=[(5, {"loose": 3})])], auto=[(1, False)],
     expect={"today": "Free", "yesterday": "Free", "rescuable": [4], "streak": 1, "total": 1, "goal_today": 0,
             "done_today": 0})

# Planer: Montag 2026-12-07 ist D(36), Ruhezeit 22:00-08:00, Tagesgrenze 04:00
TODAY = 36
EPOCH = datetime.date(2026, 1, 1)

def rtask(id, rule, start, level, time=None, deleted=None, done=(), proof=()):
    t = {"id": id, "level": level}
    if time is not None:
        t["time_min"] = M(time)
    t["facts"] = task(rule, start, done=done, proof=proof, deleted=deleted)
    return t

def ping(app_day, n, at, kind, ids=(), evening=False, count=1):
    day = datetime.date.fromisoformat(D(app_day))
    return {"at": at, "id": (day - EPOCH).days * 1000 + n, "kind": kind, "evening": evening, "count": count,
            "task_ids": list(ids)}

# Einnahmen: n = 900 + 6 × Index der Einnahmezeit des Tages + Nachfassen
def med_n(i, k=0):
    return 900 + i * 6 + k

remind = []
def plan_case(name, fall, now, tasks, expect, first=TODAY, tz="Europe/Berlin", day_start="04:00", quiet=("22:00", "08:00"),
              on=True, goals=None, events=None, busy=None, meds=None, switches=None, preps=None):
    inp = {"now": now, "tz": tz, "day_start_min": M(day_start), "quiet_from_min": M(quiet[0]),
           "quiet_to_min": M(quiet[1]), "first_day": D(first), "reminders_on": on, "tasks": tasks}
    if goals:
        inp["goals"] = [{"from_day": D(d), "goal": g} for d, g in goals]
    if events:
        inp["events"] = events
    if busy:
        inp["busy"] = [list(b) for b in busy]
    if meds:
        inp["meds"] = meds
    if switches:
        inp["meds_on"] = meds_on(switches)
    if preps:
        inp["preps"] = [list(p) for p in preps]
    remind.append((name, {"name": fall, "input": inp, "expect": expect}))

plan_case("ruhezeit_ueber_mitternacht",
          "Ruhezeit 22-08: 07:00 rückt auf 08:00, 23:30 fiele in den nächsten App-Tag und entfällt, hartnäckig ab 20:00 endet um 21:30",
          L(TODAY, "06:00"),
          [rtask("a", "daily", TODAY, "gentle", "07:00", deleted=TODAY + 1),
           rtask("b", "daily", TODAY, "gentle", "23:30", deleted=TODAY + 1),
           rtask("c", "daily", TODAY, "persistent", "20:00", deleted=TODAY + 1)],
          [ping(TODAY, 0, L(TODAY, "08:00"), "Task", ["a"]),
           ping(TODAY, 1, L(TODAY, "20:00"), "Evening", ["c"], evening=True, count=2),
           ping(TODAY, 2, L(TODAY, "20:30"), "Task", ["c"]),
           ping(TODAY, 3, L(TODAY, "21:00"), "Task", ["c"]),
           ping(TODAY, 4, L(TODAY, "21:30"), "Task", ["c"])])

plan_case("termin_verschiebt_kandidaten",
          "hartnäckig 10:00, Termin 11-12: 11:00 und 11:30 rücken auf 12:00, dann 12:30 bis 13:30",
          L(TODAY, "09:00"),
          [rtask("w", "daily", TODAY, "persistent", "10:00", deleted=TODAY + 1)],
          [ping(TODAY, n, L(TODAY, at), "Task", ["w"]) for n, at in
           enumerate(["10:00", "10:30", "12:00", "12:30", "13:00", "13:30"])]
          + [ping(TODAY, 6, L(TODAY, "20:00"), "Evening", evening=True)],
          busy=[(L(TODAY, "11:00"), L(TODAY, "12:00"))])

plan_case("buendeln_im_fenster",
          "Was in 30 Minuten nach dem frühesten Kandidaten liegt, kommt gebündelt, der Abendhinweis gibt die Art vor",
          L(TODAY, "08:00"),
          [rtask("a", "daily", TODAY, "gentle", "09:00", deleted=TODAY + 1),
           rtask("b", "daily", TODAY, "normal", "09:20", deleted=TODAY + 1),
           rtask("c", "daily", TODAY, "gentle", "09:30", deleted=TODAY + 1),
           rtask("d", "daily", TODAY, "gentle", "19:50", deleted=TODAY + 1)],
          [ping(TODAY, 0, L(TODAY, "09:00"), "Task", ["a", "b"], count=2),
           ping(TODAY, 1, L(TODAY, "09:30"), "Task", ["c"]),
           ping(TODAY, 2, L(TODAY, "19:00"), "Followup", ["b"]),
           ping(TODAY, 3, L(TODAY, "19:50"), "Evening", ["d"], evening=True, count=2)])

plan_case("limit_sechs_nach_dem_verschieben",
          "Hartnäckig 08:00, Termin 08-10: alles davor fällt auf 10:00, danach bis 12:30, zusammen 6",
          L(TODAY, "07:00"),
          [rtask("p", "daily", TODAY, "persistent", "08:00", deleted=TODAY + 1)],
          [ping(TODAY, n, L(TODAY, at), "Task", ["p"]) for n, at in
           enumerate(["10:00", "10:30", "11:00", "11:30", "12:00", "12:30"])]
          + [ping(TODAY, 6, L(TODAY, "20:00"), "Evening", evening=True)],
          busy=[(L(TODAY, "08:00"), L(TODAY, "10:00"))])

def next_day_pings(day):
    return [ping(day, 0, L(day, "10:00"), "Task", ["a"]), ping(day, 1, L(day, "20:00"), "Evening", evening=True)]

plan_case("stumm_durch_ruhetag",
          "Token vom Sonntag, heute Ruhetag: heute nichts, morgen wieder",
          L(TODAY, "08:00"),
          [rtask("a", "daily", TODAY, "gentle", "10:00", deleted=TODAY + 2),
           rtask("x", "daily", TODAY - 1, "off", deleted=TODAY, proof=[TODAY - 1])]
          + [{"id": f"b{i}", "level": "off", "facts": t} for i, t in enumerate(boost(TODAY - 1))],
          next_day_pings(TODAY + 1), first=TODAY - 1, events=[ev("rest", TODAY, TODAY, 1)])

plan_case("stumm_durch_pause",
          "Gewählte Pause heute: heute nichts, morgen wieder",
          L(TODAY, "08:00"),
          [rtask("a", "daily", TODAY, "gentle", "10:00", deleted=TODAY + 2)],
          next_day_pings(TODAY + 1), events=[ev("pause", TODAY, TODAY, 1)])

plan_case("stumm_durch_quiet",
          "Heute geht nichts ohne Token schreibt quiet, dazu ein gültiges Morgen frei: erst übermorgen wieder Pings",
          L(TODAY, "08:00"),
          [rtask("a", "daily", TODAY, "gentle", "10:00", deleted=TODAY + 3)],
          next_day_pings(TODAY + 2), events=[ev("quiet", TODAY, TODAY, 1), ev("rest", TODAY + 1, TODAY, 2)])

plan_case("ungueltiges_morgen_frei_ist_nicht_stumm",
          "Heute die Pause ohne Token genommen, Morgen frei findet morgen weder Token noch Pause: morgen kommen Pings",
          L(TODAY, "08:00"),
          [rtask("a", "daily", TODAY, "gentle", "10:00", deleted=TODAY + 2)],
          next_day_pings(TODAY + 1), events=[ev("rest", TODAY, TODAY, 1), ev("rest", TODAY + 1, TODAY, 2)])

plan_case("abendhinweis_nur_bei_offenem_ziel",
          "Ziel 1 heute erreicht, b ohne Stufe noch offen: heute kein Abendhinweis, morgen schon",
          L(TODAY, "08:00"),
          [rtask("a", "daily", TODAY, "gentle", "09:00", deleted=TODAY + 2, done=[TODAY]),
           rtask("b", "daily", TODAY, "off", deleted=TODAY + 2)],
          [ping(TODAY + 1, 0, L(TODAY + 1, "09:00"), "Task", ["a"]),
           ping(TODAY + 1, 1, L(TODAY + 1, "20:00"), "Evening", evening=True)],
          goals=[(TODAY, 1)])

plan_case("stufen_ohne_uhrzeit",
          "Ohne Uhrzeit beginnen alle Stufen um 09:00, eine Stunde nach der Ruhezeit",
          L(TODAY, "08:00"),
          [rtask("g", "daily", TODAY, "gentle", deleted=TODAY + 1),
           rtask("n", "daily", TODAY, "normal", deleted=TODAY + 1),
           rtask("p", "daily", TODAY, "persistent", deleted=TODAY + 1)],
          [ping(TODAY, 0, L(TODAY, "09:00"), "Task", ["g", "n", "p"], count=3)]
          + [ping(TODAY, n, L(TODAY, at), "Task", ["p"]) for n, at in
             enumerate(["09:30", "10:00", "10:30", "11:00", "11:30"], 1)]
          + [ping(TODAY, 6, L(TODAY, "19:00"), "Followup", ["n"]),
             ping(TODAY, 7, L(TODAY, "20:00"), "Evening", evening=True)])

plan_case("normal_ohne_nachfassen_wenn_erledigt",
          "Normal 10:00 um 12:40 abgehakt: heute nichts mehr, morgen 10:00 und 19:00",
          L(TODAY, "12:40"),
          [rtask("a", "daily", TODAY, "normal", "10:00", deleted=TODAY + 2, done=[TODAY])],
          [ping(TODAY + 1, 0, L(TODAY + 1, "10:00"), "Task", ["a"]),
           ping(TODAY + 1, 1, L(TODAY + 1, "19:00"), "Followup", ["a"]),
           ping(TODAY + 1, 2, L(TODAY + 1, "20:00"), "Evening", evening=True)])

plan_case("tagesgrenze_vier_uhr",
          "00:30 gehört noch zum Montag, 01:00 ist der letzte Ping des Montags, die ID kommt aus dem App-Tag",
          L(TODAY + 1, "00:30"),
          [rtask("a", "daily", TODAY, "gentle", "01:00", deleted=TODAY + 2)],
          [ping(TODAY, 1, L(TODAY + 1, "01:00"), "Task", ["a"]),
           ping(TODAY + 1, 0, L(TODAY + 1, "20:00"), "Evening", evening=True),
           ping(TODAY + 1, 1, L(TODAY + 2, "01:00"), "Task", ["a"])],
          quiet=("02:00", "10:00"))

MAR28 = (datetime.date(2026, 3, 28) - datetime.date(2026, 11, 1)).days
plan_case("umstellung_auf_sommerzeit",
          "29.03.2026: 02:00 gibt es nicht, hartnäckig ab 01:00 springt auf 03:00, 10:00 bleibt lokal 10:00",
          L(MAR28, "12:00"),
          [rtask("g", "daily", MAR28, "gentle", "10:00", deleted=MAR28 + 3),
           rtask("p", "daily", MAR28, "persistent", "01:00", deleted=MAR28 + 1)],
          [ping(MAR28, 1, L(MAR28, "20:00"), "Evening", evening=True),
           ping(MAR28, 2, L(MAR28 + 1, "01:00"), "Task", ["p"]),
           ping(MAR28, 3, L(MAR28 + 1, "01:30"), "Task", ["p"]),
           ping(MAR28, 4, L(MAR28 + 1, "03:00"), "Task", ["p"])]
          + [p for d in (MAR28 + 1, MAR28 + 2) for p in
             (ping(d, 0, L(d, "10:00"), "Task", ["g"]), ping(d, 1, L(d, "20:00"), "Evening", evening=True))],
          first=MAR28, quiet=("03:30", "09:00"))

plan_case("sparse_ab_tag_sieben",
          "Nur montags fällig: heute voll, ab Tag 7 ein Sparse-Ping um 09:00, bis Tag 30",
          L(TODAY, "08:00"),
          [rtask("a", {"weekdays": 1}, TODAY, "gentle", "10:00")],
          [ping(TODAY, 0, L(TODAY, "10:00"), "Task", ["a"]), ping(TODAY, 1, L(TODAY, "20:00"), "Evening", evening=True)]
          + [ping(TODAY + d, 0, L(TODAY + d, "09:00"), "Sparse") for d in (7, 14, 21, 28)])

YEAR_END = (datetime.date(2026, 12, 31) - datetime.date(2026, 11, 1)).days
plan_case("ids_aus_dem_app_tag",
          "IDs sind Tage seit 2026-01-01 mal 1000 plus laufende Nummer, auch über den Jahreswechsel",
          L(YEAR_END, "08:00"),
          [rtask("a", "daily", YEAR_END, "gentle", "10:00", deleted=YEAR_END + 2)],
          next_day_pings(YEAR_END) + next_day_pings(YEAR_END + 1), first=YEAR_END)

plan_case("erinnerungen_aus",
          "Bereich Erinnerungen aus: keine Pings",
          L(TODAY, "08:00"),
          [rtask("a", "daily", TODAY, "persistent", "10:00")],
          [], on=False)

plan_case("einnahme_genommen_kein_nachfassen",
          "08:30 genommen: dafür kein Nachfassen mehr, 13:00 hartnäckig bis 15:30, der Abendhinweis kommt wegen des Medikaments, "
          "ab morgen ist der Bereich aus",
          L(TODAY, "09:10"), [],
          [ping(TODAY, med_n(1, k), L(TODAY, at), "Med") for k, at in
           enumerate(["13:00", "13:30", "14:00", "14:30", "15:00", "15:30"])]
          + [ping(TODAY, 0, L(TODAY, "20:00"), "Evening", evening=True)],
          meds=[med("m", TODAY, ["08:30", "13:00"], taken=[(TODAY, "08:30")])], switches=[(TODAY, True), (TODAY + 1, False)])

plan_case("einnahme_in_der_ruhezeit_leise",
          "Erinnerungen aus: 07:00 und 23:00 in der Ruhezeit und 10:00 im Termin kommen leise und einmal, "
          "bei 13:00 fällt das Nachfassen im Termin 13:45-14:45 weg",
          L(TODAY, "04:30"), [],
          [ping(TODAY, med_n(0), L(TODAY, "07:00"), "MedQuiet"), ping(TODAY, med_n(1), L(TODAY, "10:00"), "MedQuiet")]
          + [ping(TODAY, med_n(2, k), L(TODAY, at), "Med") for k, at in [(0, "13:00"), (1, "13:30"), (4, "15:00"), (5, "15:30")]]
          + [ping(TODAY, med_n(3), L(TODAY, "23:00"), "MedQuiet")],
          on=False, meds=[med("m", TODAY, ["07:00", "10:00", "13:00", "23:00"], deleted=TODAY + 1)], switches=[(TODAY, True)],
          busy=[(L(TODAY, "09:30"), L(TODAY, "11:00")), (L(TODAY, "13:45"), L(TODAY, "14:45"))])

plan_case("einnahme_an_einem_stummen_tag",
          "Heute geht nichts: keine Aufgabe und kein Abendhinweis, Bestandshinweis um 09:00 und Einnahme ab 12:00 kommen trotzdem",
          L(TODAY, "08:00"),
          [rtask("a", "daily", TODAY, "gentle", "10:00", deleted=TODAY + 1)],
          [ping(TODAY, 999, L(TODAY, "09:00"), "Stock")]
          + [ping(TODAY, med_n(0, k), L(TODAY, at), "Med") for k, at in
             enumerate(["12:00", "12:30", "13:00", "13:30", "14:00", "14:30"])],
          meds=[med("m", TODAY, ["12:00"], deleted=TODAY + 1, counts=[(TODAY - 1, 3, "20:00")])], switches=[(TODAY, True)],
          events=[ev("quiet", TODAY, TODAY, 1)])

plan_case("aufgaben_fenster_rueckt_auf_die_einnahme",
          "Fenster 08:40 mit a und b rückt auf die Einnahme 09:00, Fenster 10:50 mit c auf ihr Nachfassen um 11:00",
          L(TODAY, "08:00"),
          [rtask("a", "daily", TODAY, "gentle", "08:40", deleted=TODAY + 1),
           rtask("b", "daily", TODAY, "gentle", "08:50", deleted=TODAY + 1),
           rtask("c", "daily", TODAY, "gentle", "10:50", deleted=TODAY + 1)],
          [ping(TODAY, med_n(0, 0), L(TODAY, "09:00"), "Med", ["a", "b"], count=3),
           ping(TODAY, med_n(0, 1), L(TODAY, "09:30"), "Med"),
           ping(TODAY, med_n(0, 2), L(TODAY, "10:00"), "Med"),
           ping(TODAY, med_n(0, 3), L(TODAY, "10:30"), "Med"),
           ping(TODAY, med_n(0, 4), L(TODAY, "11:00"), "Med", ["c"], count=2),
           ping(TODAY, med_n(0, 5), L(TODAY, "11:30"), "Med"),
           ping(TODAY, 2, L(TODAY, "20:00"), "Evening", evening=True)],
          meds=[med("m", TODAY, ["09:00"], deleted=TODAY + 1)], switches=[(TODAY, True)])

def worst_day(d):
    pings = []
    for n, t in enumerate(range(M("08:00"), M("22:00"), 30)):
        hhmm = f"{t // 60:02d}:{t % 60:02d}"
        owner = next(h for h in (8, 11, 14, 17, 20) if h * 60 <= t < h * 60 + 180)
        intake = [(i, (t - M(s)) // 30) for i, s in enumerate(("08:00", "14:00", "20:00")) if M(s) <= t < M(s) + 180]
        count = 1 + len(intake) + (hhmm == "09:00") + (hhmm == "20:00")
        pings.append(ping(d, med_n(*intake[0]) if intake else n, L(d, hhmm), "Med" if intake else "Task", [f"p{owner}"],
                          evening=hhmm == "20:00", count=count))
    return pings

plan_case("kappung_mit_drei_einnahmezeiten",
          "Fünf hartnäckige Aufgaben, drei Einnahmezeiten, knapper Bestand: Einnahmen und Hinweise gehen in den Fenstern auf, "
          "ab Tag 7 Sparse und je Einnahmezeit ein Ping, zusammen 292, Tag 30 hat noch Pings",
          L(TODAY, "04:30"),
          [rtask(f"p{h}", "daily", TODAY, "persistent", f"{h:02d}:00") for h in (8, 11, 14, 17, 20)],
          [p for d in range(TODAY, TODAY + 7) for p in worst_day(d)]
          + [p for d in range(TODAY + 7, TODAY + 31) for p in
             (ping(d, med_n(0), L(d, "08:00"), "Med"), ping(d, 0, L(d, "09:00"), "Sparse"),
              ping(d, med_n(1), L(d, "14:00"), "Med"), ping(d, med_n(2), L(d, "20:00"), "Med"))],
          meds=[med("m", TODAY, ["08:00", "14:00", "20:00"], counts=[(TODAY - 1, 10, "20:00")])], switches=[(TODAY, True)])

EVERY3 = ["05:00", "08:00", "11:00", "14:00", "17:00", "20:00", "23:00", "02:00"]

def every3_day(d, full):
    pings = []
    for i, s in enumerate(EVERY3):
        start = M(s) + (24 * 60 if M(s) < M("04:00") else 0)
        for k, t in enumerate(range(start, start + (180 if full else 30), 30)):
            if t < 28 * 60:
                pings.append(ping(d, med_n(i, k), L(d + t // (24 * 60), f"{t // 60 % 24:02d}:{t % 60:02d}"), "Med"))
    return pings

plan_case("kappung_450_ferne_tage_zuerst",
          "Ohne Ruhezeit, acht Einnahmezeiten: Tag 0-6 je 46, ab Tag 7 je 8 Pings, bei 450 ist nach Tag 22 Schluss",
          L(TODAY, "04:00"), [],
          [p for d in range(TODAY, TODAY + 7) for p in every3_day(d, True)]
          + [p for d in range(TODAY + 7, TODAY + 23) for p in every3_day(d, False)],
          on=False, quiet=("00:00", "00:00"), meds=[med("m", TODAY, EVERY3)], switches=[(TODAY, True)])

plan_case("morgen_frei_auto_rettung_verbraucht_token",
          "Montag Pause, Dienstag 10 Punkte und ein Token bei offenem Ziel, Morgen frei für Mittwoch: "
          "die Auto-Rettung nimmt das Token über Nacht, Mittwoch ist nicht stumm",
          L(TODAY + 1, "08:00"),
          [rtask("a", "daily", TODAY, "gentle", "10:00", deleted=TODAY + 3)]
          + [{"id": f"b{i}", "level": "off", "facts": t} for i, t in enumerate(boost(TODAY + 1, 5))],
          next_day_pings(TODAY + 1) + next_day_pings(TODAY + 2), goals=[(TODAY, 6)],
          events=[ev("pause", TODAY, TODAY, 1), ev("rest", TODAY + 2, TODAY + 1, 2)])

plan_case("einnahmezeit_heute_verschoben_nach_der_einnahme",
          "Um 08:00 genommen, danach die Einnahmezeit ab heute auf 09:00 gelegt: heute kein Ping und der Tag ist erledigt, "
          "morgen gilt 09:00",
          L(TODAY, "08:30"), [],
          [ping(TODAY + 1, med_n(0, k), L(TODAY + 1, at), "Med") for k, at in
           enumerate(["09:00", "09:30", "10:00", "10:30", "11:00", "11:30"])]
          + [ping(TODAY + 1, 0, L(TODAY + 1, "20:00"), "Evening", evening=True)],
          meds=[med("m", TODAY - 1, ["08:00"], changes=[(TODAY, ["09:00"])], taken=[(TODAY, "08:00", "09:00")], deleted=TODAY + 2)],
          switches=[(TODAY - 1, True)])

plan_case("einnahme_id_bleibt_nach_erledigen_einer_aufgabe",
          "a ist schon erledigt und das Ziel erreicht, b rückt auf Nummer 0, die Einnahme behält 900-905 wie vor dem Erledigen",
          L(TODAY, "07:00"),
          [rtask("a", "daily", TODAY, "gentle", "08:00", deleted=TODAY + 1, done=[TODAY]),
           rtask("b", "daily", TODAY, "gentle", "10:00", deleted=TODAY + 1)],
          [ping(TODAY, 0, L(TODAY, "10:00"), "Task", ["b"])]
          + [ping(TODAY, med_n(0, k), L(TODAY, at), "Med") for k, at in
             enumerate(["12:00", "12:30", "13:00", "13:30", "14:00", "14:30"])],
          meds=[med("m", TODAY, ["12:00"], deleted=TODAY + 1)], switches=[(TODAY, True)])

plan_case("nachtdosis_gehoert_ans_ende_des_app_tags",
          "Um 08:00 genommen, danach ab heute 00:30 und 09:00: die Einnahme deckt 09:00, "
          "die Nachtdosis um 00:30 gehört noch zu heute und kommt leise",
          L(TODAY, "08:30"), [],
          [ping(TODAY, 0, L(TODAY, "20:00"), "Evening", evening=True),
           ping(TODAY, med_n(1), L(TODAY + 1, "00:30"), "MedQuiet")],
          meds=[med("m", TODAY - 1, ["08:00"], changes=[(TODAY, ["00:30", "09:00"])], taken=[(TODAY, "08:00", "09:00")],
                    deleted=TODAY + 1)],
          switches=[(TODAY - 1, True)])

# Termine: Prep n = 880 + k je App-Tag des Pings
def prep(app_day, k, at, id):
    return ping(app_day, 880 + k, at, "Prep", [id])

plan_case("prep_zwei_stunden_vorher", "Termin 14:00: Prep um 12:00", L(TODAY, "08:00"), [],
          [prep(TODAY, 0, L(TODAY, "12:00"), "t")], preps=[("t", L(TODAY, "14:00"))])

plan_case("prep_nachtruhe_vorabend", "Termin 09:00, 07:00 liegt in der Nachtruhe: Prep am Vorabend um 21:59",
          L(TODAY, "08:00"), [], [prep(TODAY, 0, L(TODAY, "21:59"), "t")], preps=[("t", L(TODAY + 1, "09:00"))])

plan_case("prep_ruhezeit_am_tag", "Ruhezeit 12:00-15:00, Termin 15:30: Prep um 11:59", L(TODAY, "08:00"), [],
          [prep(TODAY, 0, L(TODAY, "11:59"), "t")], quiet=("12:00", "15:00"), preps=[("t", L(TODAY, "15:30"))])

plan_case("prep_vorabend_vorbei_ende_ruhezeit", "Jetzt 23:00, Termin morgen 09:30: 21:59 ist vorbei, Prep um 08:00",
          L(TODAY, "23:00"), [], [prep(TODAY + 1, 0, L(TODAY + 1, "08:00"), "t")],
          preps=[("t", L(TODAY + 1, "09:30"))])

plan_case("prep_vorbei_entfaellt", "Jetzt 13:00, Termin 14:00: 12:00 ist vorbei, kein Prep", L(TODAY, "13:00"), [], [],
          preps=[("t", L(TODAY, "14:00"))])

plan_case("prep_stummer_tag", "Pause heute mit Termin 14:00: Prep um 12:00, keine Aufgaben-Pings", L(TODAY, "08:00"),
          [rtask("a", "daily", TODAY, "gentle", "10:00", deleted=TODAY + 1)],
          [prep(TODAY, 0, L(TODAY, "12:00"), "t")], events=[ev("rest", TODAY, TODAY, 1)],
          preps=[("t", L(TODAY, "14:00"))])

plan_case("prep_neun_termine", "9 Termine ab 10:00 stündlich: 8 Prep-Pings 880-887, der späteste fehlt",
          L(TODAY, "07:00"), [],
          [prep(TODAY, k, L(TODAY, f"{8 + k:02d}:00"), f"t{10 + k}") for k in range(8)],
          preps=[(f"t{h}", L(TODAY, f"{h:02d}:00")) for h in range(10, 19)])

# Statistik: Zeitraum from_ bis gestern, done_at zur Uhrzeit `at` an jedem erledigten Tag
stats = []
def stask(id, rule, start, done=(), at="10:00", deleted=None, changes=(), homework=False):
    row = {"id": id, "facts": task(rule, start, done=done, deleted=deleted, changes=changes),
           "done_at": [L(d, at) for d in sorted(set(done))]}
    return row | {"homework": True} if homework else row

def mood(d, m=None, drive=None, word=None):
    row = {"day": D(d)}
    for key, v in (("mood", m), ("drive", drive), ("word", word)):
        if v is not None:
            row[key] = v
    return row

def bucket(d, n):
    return {"start": D(d), "done": n}

def mood_week(d, m, drive, days):
    return {"start": D(d), "mood": m, "drive": drive, "days": days}

def wait(id, due, left):
    return {"task_id": id, "due": due, "left": left}

def stats_input(today, from_, tasks=(), first=1, tz="Europe/Berlin", goals=None, auto=None, events=None, meds=None,
                on=None, moods=(), sleep=(), anxiety=(), activities=(), side_effects=(), dose_changes=(),
                consumption=(), symptoms=(), body=(), elevated=(), tension=(), diary=(), ratings=(), task_notes=()):
    inp = {"first_day": D(first), "today": D(today), "from": D(from_), "tz": tz, "tasks": list(tasks)}
    if goals:
        inp["goals"] = [{"from_day": D(d), "goal": g} for d, g in goals]
    if auto:
        inp["auto"] = [{"from_day": D(d), "enabled": on_} for d, on_ in auto]
    if events:
        inp["events"] = events
    if meds:
        inp["meds"] = meds
    if on:
        inp["meds_on"] = meds_on(on)
    if moods:
        inp["moods"] = list(moods)
    if sleep:
        inp["sleep"] = [{"day": D(d), "minutes": m} | dict(zip(("latency_min", "rested"), diary))
                        for d, m, *diary in sleep]
    if anxiety:
        inp["anxiety"] = list(anxiety)
    if activities:
        inp["activities"] = [{"activity_id": id, "day": D(d), "before": b, "after": a} for id, d, b, a in activities]
    for key, rows in (("side_effects", side_effects), ("dose_changes", dose_changes)):
        if rows:
            inp[key] = [{"id": id, "med_id": m, "day": D(d)} for id, m, d in rows]
    if consumption:
        inp["consumption"] = [{"day": D(d), "kind": kind, "amount": n} for d, kind, n in consumption]
    if symptoms:
        inp["symptoms"] = [{"day": D(d), "kind": kind, "strength": s} for d, kind, s in symptoms]
    if body:
        inp["body"] = [{"day": D(d), "appetite": a, "weight_g": g} for d, a, g in body]
    if elevated:
        inp["elevated"] = [{"day": D(d), "yes": yes} for d, yes in elevated]
    if tension:
        inp["tension"] = [{"day": D(d), "value": v} for d, v in tension]
    if diary:
        inp["diary"] = [{"day": D(d), "values": vals, "acted": list(acted)} for d, vals, *acted in diary]
    if ratings:
        inp["ratings"] = [{"day": D(d), f"{kind}_id": id, "mastery": m, "pleasure": p} for d, kind, id, m, p in ratings]
    if task_notes:
        inp["task_notes"] = [{"task_id": id, "day": D(d)} for id, d in task_notes]
    return inp

def stats_case(name, fall, today, from_, tasks, expect, to=None, monday=None, row_at=None, **input):
    body = {"fall": fall, "input": stats_input(today, from_, tasks, **input)}
    if to is not None:
        body["to"] = D(to)
    if monday is not None:
        body["monday"] = D(monday)
    if row_at is not None:
        body["row_at"] = row_at
    body["expect"] = expect
    stats.append((name, body))

stats_case("erledigt_je_tag_und_woche",
           "Drei Aufgaben, 10 Tage mit 0 bis 3 Erledigungen, heute zählt nicht, Einnahmen zählen nicht", 11, 1,
           [stask("a", "daily", 1, done=[1, 2, 3, 4, 5, 8, 9, 11]), stask("b", "daily", 1, done=[1, 3, 5, 8, 10]),
            stask("c", {"per_week": 3}, 1, done=[1, 4, 8])],
           meds=[med("m", 1, ["08:00"], taken=[(d, "08:00") for d in range(1, 12)])], on=[(1, True)],
           expect={"done_days": [bucket(d, n) for d, n in zip(range(1, 11), [3, 1, 2, 2, 2, 0, 0, 3, 1, 1])],
                   "done_weeks": [bucket(1, 10), bucket(8, 5)]})

stats_case("stimmung_je_woche_ohne_leere_tage",
           "Woche A mit Stimmung 2 und 4, ein Tag nur mit Wort, vier Tage leer, Woche B ohne Eintrag", 14, 1,
           [], moods=[mood(2, 2, drive=3), mood(5, 4, word="Sonne"), mood(6, word="müde")],
           expect={"mood_weeks": [mood_week(1, 3.0, 3.0, 2), mood_week(8, None, None, 0)]})

stats_case("zusammenhang_13_punkte_kein_hinweis", "13 Datenpunkte, 7 mit Erledigen (Summe 28), 6 ohne (Summe 17)", 14, 1,
           [stask("a", "daily", 1, done=range(1, 8))],
           moods=[mood(d, m) for d, m in zip(range(1, 14), [4] * 7 + [3] * 5 + [2])],
           expect={"links": []})

stats_case("zusammenhang_14_punkte_hinweis", "14 Datenpunkte, 8 mit (Schnitt 4,0), 6 ohne (Schnitt 2,83): 1,17 wird 1,2",
           15, 1, [stask("a", "daily", 1, done=range(1, 9))],
           moods=[mood(d, m) for d, m in zip(range(1, 15), [4] * 8 + [3] * 5 + [2])],
           expect={"links": [{"task_id": "a", "diff": 1.2, "points": 14}]})

stats_case("zusammenhang_nur_positiv", "14 Datenpunkte, 4 mit (Schnitt 2,0), 10 ohne (Schnitt 2,8): −0,8 erscheint nicht",
           15, 1, [stask("a", "daily", 1, done=range(1, 5))],
           moods=[mood(d, m) for d, m in zip(range(1, 15), [2] * 4 + [3] * 8 + [2] * 2)],
           expect={"links": []})

stats_case("zusammenhang_zu_wenig_ohne_erledigen", "14 Datenpunkte, nur 3 ohne Erledigen", 15, 1,
           [stask("a", "daily", 1, done=range(1, 12))],
           moods=[mood(d, m) for d, m in zip(range(1, 15), [4] * 11 + [2] * 3)],
           expect={"links": []})

stats_case("wartet_taeglich", "Täglich, 10 fällige Tage, 6 nicht erledigt", 11, 1,
           [stask("a", "daily", 1, done=[1, 3, 5, 7])],
           expect={"waits": [wait("a", 10, 6)]})

stats_case("wartet_pro_woche_zaehlt_wochen",
           "2× pro Woche, 4 ganze Wochen, in 2 davon nur eine Erledigung; die laufende 5. Woche zählt noch nicht", 31, 1,
           [stask("a", {"per_week": 2}, 1, done=[1, 3, 9, 15, 17, 24])],
           expect={"waits": [wait("a", 4, 2)]})

stats_case("wartet_alle_n_tage_mit_zwei_tagen_luft",
           "Alle 3 Tage: am Fälligkeitstag, 2 Tage danach, zweimal 3 Tage danach erledigt; "
           "die fünfte Fälligkeit (gestern) zählt noch nicht", 22, 1,
           [stask("a", {"every_n_days": 3}, 1, done=[1, 6, 12, 18])],
           expect={"waits": [wait("a", 4, 2)]})

stats_case("wartet_ruhetag_pause_quiet_zaehlen_nicht",
           "Täglich, 8 fällige Tage, 4 nicht erledigt, davon je einer Ruhetag, Pause und Quiet: gezählt 5, liegen geblieben 1",
           9, 1,
           [stask("a", "daily", 1, done=[1, 2, 4, 7])] + [{"id": f"b{i}", "facts": t} for i, t in enumerate(boost(1, 5))],
           auto=[(1, False)], events=[ev("rest", 5, 4, 1), ev("quiet", 6, 6, 2), ev("pause", 8, 8, 3)],
           expect={"statuses": ["Reached", "Reached", "Missed", "Reached", "Rest", "Missed", "Reached", "Pause", "Open"],
                   "waits": []})

stats_case("tageszeit_unter_20_keine_aussage", "19 Erledigungen, 15 nachmittags", 16, 1,
           [stask("a", "daily", 1, done=range(1, 16), at="15:00"), stask("b", "daily", 1, done=range(1, 5), at="09:00")],
           expect={"time_of_day": None})

stats_case("tageszeit_ortszeit_der_erledigung", "20 Erledigungen um 15:00 in Tokio (06:00 UTC)", 21, 1,
           [stask("a", "daily", 1, done=range(1, 21), at="15:00")], tz="Asia/Tokyo",
           expect={"time_of_day": "Afternoon"})

stats_case("treue_mit_geaenderten_zeiten_und_bereich_aus",
           "Tag 1-4 um 08:00 und 20:00, ab Tag 5 nur 08:00; Tag 3 um 09:00 abgehakt; Tag 7 und 8 Bereich aus; "
           "Tag 6 nicht abgehakt", 11, 1, [],
           meds=[med("m", 1, ["08:00", "20:00"], changes=[(5, ["08:00"])],
                     taken=[(1, "08:00"), (1, "20:00"), (2, "08:00"), (2, "20:00"), (3, "09:00"), (3, "20:00"),
                            (4, "08:00"), (4, "20:00"), (5, "08:00"), (9, "08:00"), (10, "08:00")])],
           on=[(1, True), (7, False), (9, True)],
           expect={"adherence": [{"med_id": "m", "due": 12, "taken": 11}]})

stats_case("heute_nur_im_wochenmittel",
           "Stimmung gestern 1, heute 5 (erledigt), 13 Datenpunkte bis gestern; mit heute wären es 14 und ein Hinweis",
           16, 3, [stask("a", "daily", 3, done=[*range(3, 10), 16])], first=3,
           moods=[mood(d, m) for d, m in zip(range(3, 17), [4] * 7 + [3, 3, 3, 3, 2] + [1, 5])],
           expect={"mood_weeks": [mood_week(1, 4.0, None, 5), mood_week(8, round(22 / 7, 2), None, 7),
                                  mood_week(15, 3.0, None, 2)],
                   "links": []})

stats_case("geloeschte_aufgabe_nach_loeschtag",
           "Täglich, Tage 1-5 nicht erledigt, an Tag 6 erledigt und gelöscht: die Erledigung zählt noch, "
           "gelöschte Aufgaben warten nicht", 11, 1,
           [stask("a", "daily", 1, done=[6], deleted=6), stask("b", "daily", 1, done=range(1, 11))],
           expect={"waits": [], "done_days": [bucket(d, 2 if d == 6 else 1) for d in range(1, 11)]})

stats_case("wartet_regelwechsel_im_zeitraum",
           "Täglich in Woche 1 (4 Tage offen), ab Montag Woche 2 2× pro Woche, Wochen 2 und 3 je eine Erledigung", 22, 1,
           [stask("a", "daily", 1, done=[1, 3, 5, 9, 16], changes=[(8, {"per_week": 2})])],
           expect={"waits": [wait("a", 9, 6)]})

stats_case("schlaf_je_woche", "3 Nächte mit 6 h, 7 h, 7 h 20: 406,7 wird 410", 8, 1, [],
           sleep=[(2, 360), (3, 420), (4, 440)],
           expect={"sleep_weeks": [{"start": D(1), "minutes": 410, "days": 3}]})

stats_case("wartet_nur_ganze_wochen",
           "Zeitraum ab Mittwoch, 2× pro Woche, angeschnittene erste Woche ohne Erledigung, danach 4 ganze Wochen mit je 2",
           36, 3, [stask("a", {"per_week": 2}, 1, done=[8, 10, 15, 17, 22, 24, 29, 31])],
           expect={"waits": []})

stats_case("bericht_zaehlt_tage",
           "28 Tage: 18 erreicht, 2 gerettet, 2 Ruhetage, 1 Pause, 1 frei (Tag 1 vor dem Start), 4 nicht erreicht; "
           "die Stimmung von heute fehlt im Bericht", 29, 1,
           [stask("a", "daily", 2, done=[*range(2, 9), 10, 12, 13, 14, 16, 19, 21, 23, 26, 27, 28])]
           + [{"id": f"b{d}-{i}", "facts": t} for d in (2, 8, 16, 19) for i, t in enumerate(boost(d, 5))],
           auto=[(1, False)],
           events=[ev("rest", 9, 8, 1), ev("rescue", 11, 12, 2), ev("pause", 15, 15, 3), ev("rest", 20, 19, 4),
                   ev("rescue", 22, 23, 5)],
           moods=[mood(28, 4), mood(29, 2)], to=28,
           expect={"report": {"days": {"reached": 18, "rescued": 2, "rest": 2, "pause": 1, "free": 1, "missed": 4},
                              "mood_weeks": [mood_week(1, None, None, 0), mood_week(8, None, None, 0),
                                             mood_week(15, None, None, 0), mood_week(22, 4.0, None, 1)],
                              "adherence": []}})

def review(statuses, done, moods, good=None):
    return {"statuses": statuses, "done": done, "moods": moods, "good": good}

def word(d, w):
    return {"word": {"day": D(d), "word": w}}

def fear(d, hhmm, strength, trigger=None, helped=None, after=None):
    row = {"at": L(d, hhmm), "strength": strength}
    if trigger is not None:
        row["trigger"] = trigger
    if helped is not None:
        row["helped"] = helped
    if after is not None:
        row["after"] = after
    return row

def anxiety(count, mean_strength, triggers=(), helped=()):
    return {"anxiety": {"count": count, "mean_strength": mean_strength,
                        "triggers": [{"word": w, "count": n, "mean_strength": m} for w, n, m in triggers],
                        "helped": [{"word": w, "count": n, "mean_drop": m} for w, n, m in helped]}}

FREE7 = ["Free"] * 7
NONE7 = [None] * 7

stats_case("meilenstein_mit_rettung",
           "Tage 1-28 erreicht, 29 verpasst, 30 und 31 erreicht, an Tag 31 Rettung für 29: der 30. Tag ist Tag 30", 31, 1,
           [stask("a", "daily", 1, done=[*range(1, 29), 30, 31])], auto=[(1, False)], events=[ev("rescue", 29, 31, 1)],
           expect={"milestones": [{"total": 30, "day": D(30)}]})

stats_case("meilensteine_mehrere", "100 Tage erreicht", 100, 1, [stask("a", "daily", 1, done=range(1, 101))],
           expect={"milestones": [{"total": 30, "day": D(30)}, {"total": 100, "day": D(100)}]})

stats_case("woche_guter_moment_wort", "Mi Stimmung 4 „Sonne“, Fr Stimmung 3 „müde“", 8, 1,
           [stask("a", "daily", 1, done=[1, 2, 3])], monday=1,
           moods=[mood(3, 4, word="Sonne"), mood(5, 3, word="müde")],
           expect={"week_review": review(["Reached"] * 3 + ["Missed"] * 4, 3, [None, None, 4, None, 3, None, None],
                                         word(3, "Sonne"))})

stats_case("woche_wort_nicht_am_besten_tag", "Di Stimmung 5 ohne Wort, Do Stimmung 4 „Kino“", 8, 1, [], monday=1,
           moods=[mood(2, 5), mood(4, 4, word="Kino")],
           expect={"week_review": review(FREE7, 0, [None, 5, None, 4, None, None, None], word(4, "Kino"))})

stats_case("woche_ohne_moment", "Keine Wörter; erster Tag Dienstag, heute Donnerstag", 4, 2, [], first=2, monday=1,
           moods=[mood(2, 3), mood(3, 4)],
           expect={"week_review": review([None, "Free", "Free", "Free", None, None, None], 0,
                                         [None, 3, 4, None, None, None, None])})

stats_case("woche_wort_nur_an_schweren_tagen", "Wörter nur bei Stimmung 1 und 2, Do Stimmung 4 ohne Wort", 8, 1, [],
           monday=1, moods=[mood(2, 1, word="leer"), mood(4, 4), mood(6, 2, word="grau")],
           expect={"week_review": review(FREE7, 0, [None, 1, None, 4, None, 2, None])})

stats_case("angst_ausloeser_gross_klein", "Auslöser „Arbeit“, „arbeit “, „Bahn“, „ARBEIT“", 5, 1, [],
           anxiety=[fear(2, "09:00", 6, "Arbeit"), fear(3, "10:00", 4, "arbeit "), fear(4, "11:00", 5, "Bahn"),
                    fear(5, "12:00", 5, "ARBEIT")],
           expect=anxiety(4, 5.0, [("Arbeit", 3, 5.0)]))

stats_case("angst_unter_drei_keine_liste", "2 Einträge mit Stichwort", 5, 1, [],
           anxiety=[fear(2, "09:00", 6, "Arbeit", helped="Atmen"), fear(3, "10:00", 2, "Bahn")],
           expect=anxiety(2, 4.0))

stats_case("aktivitaet_drei_vollstaendige", "Spazieren 2→4, 3→4, 2→3", 5, 1, [],
           activities=[("s", 2, 2, 4), ("s", 3, 3, 4), ("s", 4, 2, 3)],
           expect={"activities": [{"activity_id": "s", "complete": 3, "diff": 1.3}]})

stats_case("aktivitaet_ohne_nachher_zaehlt_nicht", "3 Einträge, einer ohne nachher", 5, 1, [],
           activities=[("s", 2, 2, 4), ("s", 3, 3, None), ("s", 4, 2, 3)],
           expect={"activities": [{"activity_id": "s", "complete": 2, "diff": None}]})

stats_case("woche_guter_moment_aktivitaet", "Woche ohne Wort; Spazieren Di 3→4, Do 2→4; Lesen Fr 3→3", 8, 1, [],
           monday=1, activities=[("s", 2, 3, 4), ("s", 4, 2, 4), ("l", 5, 3, 3)],
           expect={"week_review": review(FREE7, 0, NONE7,
                                         {"activity": {"activity_id": "s", "day": D(4), "before": 2, "after": 4}})})

stats_case("wochenzeile_leere_woche",
           "Sonntag 19:00, in der Woche nur ein Angst-Eintrag, erledigt nur in der Vorwoche", 7, -6,
           [stask("a", "daily", -6, done=[-2])], first=-6, row_at=L(7, "19:00"), anxiety=[fear(3, "09:00", 6, "Bahn")],
           expect={"week_row_due": False})

stats_case("wochenzeile_nur_stimmung", "Sonntag 19:00, in der Woche nur eine Stimmung am Dienstag", 7, -6, [],
           first=-6, row_at=L(7, "19:00"), moods=[mood(2, 2)], expect={"week_row_due": True})

stats_case("angst_was_hilft", "Sechsmal „Bahn“, davon dreimal „Atmen“ mit 8 auf 5, 7 auf 4 und 6 auf 3", 8, 1, [],
           anxiety=[fear(1, "09:00", 8, "Bahn", "Atmen", 5), fear(2, "09:00", 7, "Bahn", "Atmen", 4),
                    fear(3, "09:00", 7, "Bahn"), fear(4, "09:00", 6, "Bahn", "Atmen", 3), fear(5, "09:00", 7, "Bahn"),
                    fear(6, "09:00", 7, "Bahn")],
           expect=anxiety(6, 7.0, [("Bahn", 6, 7.0)], [("Atmen", 3, 3.0)]))

stats_case("angst_ausloeser_unter_drei_fehlt", "Dreimal „Bahn“ mit 4, 5 und 7, zweimal „Arbeit“", 8, 1, [],
           anxiety=[fear(1, "09:00", 9, "Arbeit"), fear(2, "09:00", 4, "Bahn"), fear(3, "09:00", 5, "Bahn"),
                    fear(4, "09:00", 9, "Arbeit"), fear(5, "09:00", 7, "Bahn")],
           expect=anxiety(5, 6.8, [("Bahn", 3, 5.33)]))

stats_case("angst_ohne_abnahme_fehlt",
           "„Tee“ gleicht sich aus, nach „Handy“ ist es stärker, „Musik“ hat nur zwei Einträge mit Stärke danach", 8, 1, [],
           anxiety=[fear(1, "09:00", 5, helped="Tee", after=4), fear(1, "10:00", 5, helped="Tee", after=5),
                    fear(1, "11:00", 5, helped="Tee", after=6), fear(2, "09:00", 5, helped="Handy", after=6),
                    fear(2, "10:00", 5, helped="Handy", after=7), fear(2, "11:00", 5, helped="Handy", after=5),
                    fear(3, "09:00", 5, helped="Musik", after=1), fear(3, "10:00", 5, helped="Musik", after=1),
                    fear(3, "11:00", 5, helped="Musik")],
           expect=anxiety(9, 5.0))

# Therapie: Zeitraum from_ bis einschließlich to, side_effects und dose_changes als (ID, Medikament, Tag)
therapy = []
def window(mood, mood_days, sleep_min, sleep_days, side_effects):
    return {"mood": mood, "mood_days": mood_days, "sleep_min": sleep_min, "sleep_days": sleep_days,
            "side_effects": side_effects}

def dose(id, med_id, d, before, after, overlaps=()):
    return {"change_id": id, "med_id": med_id, "day": D(d), "before": before, "after": after, "overlaps": list(overlaps)}

def therapy_case(name, fall, today, from_, to, expect, **input):
    therapy.append((name, {"fall": fall, "input": stats_input(today, from_, **input), "to": D(to), "expect": expect}))

therapy_case("dosis_vollstaendige_fenster",
             "Änderung an Tag 20: vorher Tag 6-19, nachher Tag 20-33, Werte an Tag 5 und 34 liegen außerhalb; "
             "Tag 8 hat nur Antrieb, die Nebenwirkung von n zählt nicht", 40, 10, 40,
             meds=[med("m", 1, ["08:00"]), med("n", 1, ["08:00"])],
             moods=[mood(d, m) for d, m in [(5, 5), (6, 2), (9, 3), (12, 3), (19, 4), (20, 4), (25, 3), (30, 4), (33, 4),
                                           (34, 1)]] + [mood(8, drive=2)],
             sleep=[(5, 600), (6, 390), (10, 400), (15, 410), (19, 415), (20, 420), (25, 430), (30, 440), (33, 455),
                    (34, 100)],
             side_effects=[("e1", "m", 5), ("e2", "m", 6), ("e3", "m", 12), ("e4", "n", 12), ("e5", "m", 19),
                           ("e6", "m", 20), ("e7", "m", 33), ("e8", "m", 34)],
             dose_changes=[("c", "m", 20)],
             expect={"dose": [dose("c", "m", 20, window(3.0, 4, 400, 4, 3), window(3.75, 4, 440, 4, 2))], "pauses": []})

therapy_case("dosis_zu_wenige_tage_nachher",
             "Änderung an Tag 20, heute Tag 23: nachher nur Tag 20-22 mit 3 Werten, heute zählt nicht", 23, 1, 23,
             meds=[med("m", 1, ["08:00"])], moods=[mood(d, 3) for d in range(16, 24)],
             sleep=[(d, 420) for d in range(16, 24)], side_effects=[("e1", "m", 22), ("e2", "m", 23)],
             dose_changes=[("c", "m", 20)],
             expect={"dose": [dose("c", "m", 20, window(3.0, 4, 420, 4, 0), window(None, 3, None, 3, 1))]})

therapy_case("dosis_am_ersten_tag_des_zeitraums",
             "Zeitraum Tag 15-20, Änderung an Tag 15: das Vorher-Fenster liegt davor, nachher endet mit dem Zeitraum; "
             "die Änderung an Tag 10 hat kein eigenes Fenster, steht aber dabei", 40, 15, 20,
             meds=[med("m", 1, ["08:00"]), med("n", 1, ["08:00"])], moods=[mood(d, 2 if d < 15 else 4) for d in range(1, 31)],
             side_effects=[("e1", "m", 20), ("e2", "m", 21)], dose_changes=[("c1", "n", 10), ("c2", "m", 15)],
             expect={"dose": [dose("c2", "m", 15, window(2.0, 14, None, 0, 0), window(4.0, 6, None, 0, 1), ["c1"])]})

therapy_case("dosis_zwei_aenderungen_ueberlappen",
             "m an Tag 15 und n an Tag 25: jede liegt in einem Fenster der anderen", 45, 1, 45,
             meds=[med("m", 1, ["08:00"]), med("n", 1, ["08:00"])], side_effects=[("e1", "m", 20), ("e2", "n", 20)],
             dose_changes=[("c1", "m", 15), ("c2", "n", 25)],
             expect={"dose": [dose("c1", "m", 15, window(None, 0, None, 0, 0), window(None, 0, None, 0, 1), ["c2"]),
                              dose("c2", "n", 25, window(None, 0, None, 0, 1), window(None, 0, None, 0, 0), ["c1"])]})

therapy_case("kette_mit_pause",
             "q1 Tag 1-9 (Tag 5 fehlt), abgesetzt an Tag 10, ab Tag 20 als q2 wieder aufgenommen: Pause Tag 10-19, "
             "Treue 13 von 14; die Nebenwirkung von q1 an Tag 9 zählt im Fenster von q2 mit", 25, 1, 25,
             meds=[med("q1", 1, ["21:00"], taken=[(d, "21:00") for d in range(1, 10) if d != 5], deleted=10),
                   med("q2", 20, ["21:00"], taken=[(d, "21:00") for d in range(20, 25)], restart_of="q1")],
             on=[(1, True)], side_effects=[("e1", "q1", 9), ("e2", "q2", 23)], dose_changes=[("c", "q2", 22)],
             expect={"dose": [dose("c", "q2", 22, window(None, 0, None, 0, 1), window(None, 0, None, 0, 1))],
                     "pauses": [{"root_id": "q1", "from": D(10), "to": D(19)}],
                     "adherence": [{"med_id": "q1", "latest_id": "q2", "due": 14, "taken": 13}]})

def sleep_week(d, minutes, days):
    return {"start": D(d), "minutes": minutes, "days": days}

def psych_med(root, latest=None):
    return {"root_id": root, "latest_id": latest or root}

therapy_case("psychiater_seite_alle_grenzen_voll",
             "365 Tage bis gestern: 20 Nebenwirkungen, 8 Medikamente, 6 Dosis-Änderungen; m2 ohne Einnahme rutscht "
             "nach hinten, bei m5 zählt die einzige von heute; von den letzten vier Wochen ist die zweite leer "
             "und die vierte nur Tag 365",
             366, 1, 365,
             meds=[med(f"m{i}", 1, ["08:00"], taken=[(d, "08:00") for d in {2: [], 5: [366]}.get(i, [100 + i])])
                   for i in range(8, 0, -1)],
             on=[(1, True)], sleep=[(343, 600), (344, 400), (350, 420), (358, 430), (364, 445), (365, 420), (366, 100)],
             side_effects=[(f"e{i:02d}", "m1", min(15 * i, 285)) for i in range(20, 0, -1)],
             dose_changes=[(f"c{i}", f"m{i}", 60 * i) for i in range(6, 0, -1)],
             expect={"psych": {"meds": [psych_med(f"m{i}") for i in (1, 3, 4, 5, 6, 7)], "meds_more": 2,
                               "dose": ["c3", "c4", "c5", "c6"], "dose_more": 2,
                               "sleep_weeks": [sleep_week(344, 410, 2), sleep_week(351, None, 0),
                                               sleep_week(358, 440, 2), sleep_week(365, 420, 1)],
                               "effects": [f"e{i}" for i in range(13, 21)], "effects_more": 12}})

therapy_case("psychiater_seite_unter_vier_wochen",
             "Zeitraum Mittwoch Tag 10 bis Montag Tag 22: drei angeschnittene Wochen, nichts von Tag 9 und 23; "
             "n ist an Tag 5 abgesetzt und fehlt", 30, 10, 22,
             meds=[med("m", 1, ["08:00"], taken=[(12, "08:00")]), med("n", 1, ["08:00"], taken=[(3, "08:00")], deleted=5)],
             on=[(1, True)], sleep=[(9, 600), (10, 400), (21, 420), (22, 430), (23, 100)],
             side_effects=[("e1", "m", 9), ("e2", "m", 10), ("e3", "m", 22), ("e4", "m", 23)],
             dose_changes=[("c1", "m", 9), ("c2", "m", 10), ("c3", "m", 23)],
             expect={"psych": {"meds": [psych_med("m")], "meds_more": 0, "dose": ["c2"], "dose_more": 0,
                               "sleep_weeks": [sleep_week(8, 400, 1), sleep_week(15, 420, 1), sleep_week(22, 430, 1)],
                               "effects": ["e2", "e3"], "effects_more": 0}})

def consumption_week(d, caffeine, alcohol, nicotine, days):
    return {"start": D(d), "caffeine": caffeine, "alcohol": alcohol, "nicotine": nicotine, "days": days}

def symptom_week(d, kind, none, light, middle, strong):
    return {"start": D(d), "kind": kind, "none": none, "light": light, "middle": middle, "strong": strong}

def body_week(d, appetite, weight_g):
    return {"start": D(d), "appetite": appetite, "weight_g": weight_g}

def diary_week(d, latency_min, rested):
    return {"start": D(d), "latency_min": latency_min, "rested": rested}

therapy_case("konsum_je_woche",
             "Woche 1 an drei Tagen, davon einer mit 0 Tassen; Woche 2 ohne Eintrag; "
             "Woche 3 bis Tag 17, Tag 18 zählt nicht",
             20, 1, 17,
             consumption=[(2, "caffeine", 3), (2, "alcohol", 1), (4, "caffeine", 0), (7, "nicotine", 10),
                          (15, "caffeine", 2), (17, "caffeine", 4), (18, "caffeine", 9)],
             expect={"consumption": [consumption_week(1, 3, 1, 10, 3), consumption_week(8, None, None, None, 0),
                                     consumption_week(15, 6, None, None, 2)]})

therapy_case("beschwerden_je_art",
             "Woche 1 Kopf zweimal leicht, je einmal mittel und stark, Magen nur „keine“, Herzrasen stark; "
             "Woche 2 Zittern mittel; Tag 15 liegt danach", 20, 1, 14,
             symptoms=[(1, "head", 1), (2, "head", 1), (3, "head", 2), (4, "head", 3), (2, "stomach", 0),
                       (5, "heart", 3), (8, "tremor", 2), (15, "head", 3)],
             expect={"symptoms": [symptom_week(1, "Head", 0, 2, 1, 1), symptom_week(1, "Stomach", 1, 0, 0, 0),
                                  symptom_week(1, "Heart", 0, 0, 0, 1), symptom_week(8, "Tremor", 0, 0, 1, 0)]})

therapy_case("appetit_und_gewicht",
             "Woche 1 Appetit 2 und 3, Gewicht an Tag 2 und 6; Woche 2 nur Appetit; Woche 3 leer; Tag 22 liegt danach",
             30, 1, 21, body=[(6, 3, 81500), (2, 2, 82000), (7, None, None), (9, 4, None), (22, 1, 80000)],
             expect={"body": [body_week(1, 2.5, 81500), body_week(8, 4.0, None), body_week(15, None, None)]})

therapy_case("schlaftagebuch_je_woche",
             "Woche 1 zwei Nächte mit Tagebuch (20 und 35 min, Erholung 3 und 4) und eine ohne; Woche 2 ohne Tagebuch; "
             "Woche 3 ohne Erholung", 30, 1, 21,
             sleep=[(1, 420, 20, 3), (2, 400, 35, 4), (3, 480), (8, 400), (15, 410, 10, None)],
             expect={"sleep_diary": [diary_week(1, 28, 3.5), diary_week(8, None, None), diary_week(15, 10, None)]})

therapy_case("aufgedreht_nur_im_zeitraum", "Zeitraum Tag 5-20, „ja“ an Tag 4, 5, 9, 20 und 21, „nein“ an Tag 10",
             30, 5, 20, elevated=[(4, True), (5, True), (9, True), (10, False), (20, True), (21, True)], expect={"elevated_days": 3})

therapy_case("zeitraum_bis_heute",
             "Heute ist Montag Tag 22: die Wochenwerte haben heute schon, das Nachher-Fenster endet gestern",
             22, 15, 22,
             meds=[med("m", 1, ["08:00"])], moods=[mood(d, 3) for d in range(18, 23)], sleep=[(22, 420, 15, 2)],
             side_effects=[("e1", "m", 21), ("e2", "m", 22)], dose_changes=[("c", "m", 18)],
             consumption=[(22, "alcohol", 2)], symptoms=[(22, "stomach", 1)], body=[(22, 3, 80000)],
             elevated=[(22, True)],
             expect={"dose": [dose("c", "m", 18, window(None, 0, None, 0, 0), window(3.0, 4, None, 0, 1))],
                     "consumption": [consumption_week(15, None, None, None, 0), consumption_week(22, None, 2, None, 1)],
                     "symptoms": [symptom_week(22, "Stomach", 0, 1, 0, 0)],
                     "body": [body_week(15, None, None), body_week(22, 3.0, 80000)],
                     "sleep_diary": [diary_week(15, None, None), diary_week(22, 15, 2.0)], "elevated_days": 1})

# Bewertungen als (Tag, task oder activity, ID, Bewältigung, Freude), Notizen als (Aufgabe, Tag)
def rating(kind, id, count, mastery, pleasure):
    return {f"{kind}_id": id, "count": count, "mastery": mastery, "pleasure": pleasure}

def homework(id, done, last_day=None, note_days=()):
    return {"task_id": id, "done": done, "last_day": last_day and D(last_day), "note_days": [D(d) for d in note_days]}

therapy_case("bewertungen_mit_mittel",
             "Zeitraum Tag 2-10: Aufgabe a an Tag 2, 4 und 10, Aktivität s dreimal; Tag 1 und 11 liegen außerhalb", 11, 2, 10,
             tasks=[stask("a", "daily", 1, done=range(1, 12), homework=True)],
             ratings=[(10, "task", "a", 7, 3), (1, "task", "a", 10, 10), (2, "task", "a", 4, 2), (4, "task", "a", 5, 2),
                      (11, "task", "a", 10, 10), (3, "activity", "s", 0, 9), (5, "activity", "s", 1, 8),
                      (6, "activity", "s", 3, 10)],
             expect={"ratings": [rating("task", "a", 3, 5.33, 2.33), rating("activity", "s", 3, 1.33, 9.0)]})

therapy_case("bewertungen_unter_drei_ohne_mittel", "Aufgabe a zweimal, Aktivität s einmal bewertet", 11, 1, 10,
             tasks=[stask("a", "daily", 1, done=[2, 3], homework=True)],
             ratings=[(2, "task", "a", 4, 2), (3, "task", "a", 5, 2), (4, "activity", "s", 6, None)],
             expect={"ratings": [rating("task", "a", 2, None, None), rating("activity", "s", 1, None, None)]})

therapy_case("bewertung_ohne_lebende_erledigung",
             "a ist an Tag 2, 3 und 4 erledigt, die Erledigung von Tag 5 zurückgenommen; b ist nie erledigt", 11, 1, 10,
             tasks=[stask("a", "daily", 1, done=[2, 3, 4], homework=True), stask("b", "daily", 1, homework=True)],
             ratings=[(2, "task", "a", 4, 4), (3, "task", "a", 4, 4), (4, "task", "a", 4, 4), (5, "task", "a", 10, 10),
                      (3, "task", "b", 5, 5)],
             task_notes=[("a", 5), ("a", 3)],
             expect={"ratings": [rating("task", "a", 3, 4.0, 4.0)], "homework": [homework("a", 3, 4, [3]), homework("b", 0)]})

therapy_case("hausaufgabe_viermal_erledigt",
             "Zeitraum Tag 4-10: erledigt an Tag 4, 6, 7 und 10, Tag 3 und 11 zählen nicht; b ist keine Hausaufgabe",
             12, 4, 10,
             tasks=[stask("a", "daily", 1, done=[2, 3, 4, 6, 7, 10, 11], homework=True),
                    stask("b", "daily", 1, done=range(1, 11))],
             task_notes=[("a", 10), ("a", 3), ("a", 6), ("a", 11), ("b", 6)],
             expect={"homework": [homework("a", 4, 10, [6, 10])]})

therapy_case("hausaufgabe_ohne_erledigung", "Nur vor dem Zeitraum erledigt", 10, 4, 10,
             tasks=[stask("a", "daily", 1, done=[2, 3], homework=True)], task_notes=[("a", 3)],
             expect={"homework": [homework("a", 0)]})

therapy_case("aufgabe_und_aktivitaet_mit_gleicher_id", "Aufgabe x und Aktivität x, je dreimal bewertet", 11, 1, 10,
             tasks=[stask("x", "daily", 1, done=[1, 2, 3], homework=True)],
             ratings=[(d, kind, "x", m, m) for d in (1, 2, 3) for kind, m in (("task", 2), ("activity", 8))],
             expect={"ratings": [rating("task", "x", 3, 2.0, 2.0), rating("activity", "x", 3, 8.0, 8.0)]})

def tension_day(d, max, count):
    return {"day": D(d), "max": max, "count": count}

def field_week(d, field_id, mean, acted_days=0):
    return {"start": D(d), "field_id": field_id, "mean": mean, "acted_days": acted_days}

therapy_case("spannung_je_tag",
             "Zeitraum Tag 3-10: Tag 3 dreimal, der höchste Wert in der Mitte, Tag 5 einmal 0, Tag 10 zweimal gleich; "
             "Tag 2 und 11 liegen außerhalb", 11, 3, 10,
             tension=[(10, 70), (3, 40), (3, 90), (3, 60), (2, 100), (5, 0), (10, 70), (11, 100)],
             expect={"tension": [tension_day(3, 90, 3), tension_day(5, 0, 1), tension_day(10, 70, 2)]})

# Tagebuchkarten als (Tag, {Feld: Wert}, Drang-Felder mit „gehandelt“ …)
therapy_case("tagebuchkarte_je_feld_und_woche",
             "Woche 1 drei Karten, an Tag 4 ohne Freude; Woche 2 ohne Karte; Woche 3 Drang nur „gehandelt“ ohne Wert; "
             "Tag 18 liegt danach", 20, 1, 17,
             diary=[(4, {"sadness": 2, "harm": 4}, "harm"), (1, {"sadness": 5, "joy": 0, "harm": 0}),
                    (7, {"sadness": 3, "joy": 1, "harm": 1}, "harm"), (15, {"joy": 4}, "harm"), (17, {"joy": 5}),
                    (18, {"joy": 0, "harm": 5}, "harm")],
             expect={"diary": [field_week(1, "harm", 1.67, 2), field_week(1, "joy", 0.5), field_week(1, "sadness", 3.33),
                               field_week(15, "harm", None, 1), field_week(15, "joy", 4.5)]})

therapy_case("bewertungen_nur_hausaufgaben_und_aktivitaeten",
             "Hausaufgabe a, gewöhnliche Aufgabe b und Aktivität s, je dreimal bewertet: b fehlt", 11, 1, 10,
             tasks=[stask("a", "daily", 1, done=[1, 2, 3], homework=True), stask("b", "daily", 1, done=[1, 2, 3])],
             ratings=[(d, kind, id, 6, 4) for d in (1, 2, 3)
                      for kind, id in (("task", "a"), ("task", "b"), ("activity", "s"))],
             expect={"ratings": [rating("task", "a", 3, 6.0, 4.0), rating("activity", "s", 3, 6.0, 4.0)]})

# Haushalt: heute ist D(51), 2026-12-22, 355 Tage nach dem 2026-01-01
household = []
def chore(id, every, minutes, start, done=()):
    return {"id": id, "every": every, "minutes": minutes, "start": D(start), "done": [D(d) for d in done]}

def pick_case(name, fall, expect, chores=None, drive=None, off=False, skipped=()):
    inp = {"today": D(51), "drive": drive}
    if off:
        inp["off"] = True
    if skipped:
        inp["skipped"] = list(skipped)
    inp["chores"] = chores or [SINK, TOILET, FLOOR, FRIDGE]
    household.append((name, {"fall": fall, "input": inp, "expect": expect and {"id": expect[0], "more": expect[1]}}))

SINK = chore("A", 7, 5, 30, done=[36, 43])
TOILET = chore("B", 7, 5, 30, done=[49])
FLOOR = chore("C", 14, 20, 30, done=[30])
FRIDGE = chore("D", 30, 10, 39)

pick_case("nach_datum_an_der_reihe", "A, C und D passen, 355 mod 3 = 1: C", ("C", True))
pick_case("uebersprungen_kommt_die_naechste", "C übersprungen: D, danach noch A", ("D", True), skipped=["C"])
pick_case("wenig_antrieb_nur_kurze", "Antrieb 2: A und D passen, 355 mod 2 = 1: D", ("D", True), drive=2)
pick_case("wenig_antrieb_letzte_kurze", "Antrieb 2, D übersprungen: A ist die letzte", ("A", False), drive=2, skipped=["D"])
pick_case("alle_uebersprungen", "A, C und D übersprungen", None, skipped=["A", "C", "D"])
pick_case("heute_schon_eine_abgehakt", "B heute abgehakt, keine neue", None,
          chores=[SINK, chore("B", 7, 5, 30, done=[51]), FLOOR, FRIDGE])
pick_case("tag_mit_ruhe", "Ruhetag, Pause oder „Heute geht nichts“", None, off=True)
pick_case("einzige_sache", "Nur A angelegt", ("A", False), chores=[SINK])
pick_case("rhythmus_noch_nicht_um", "Vor 7 Tagen passt, vor 6 noch nicht", ("A", False),
          chores=[chore("A", 7, 5, 30, done=[44]), chore("B", 7, 5, 30, done=[45])])
pick_case("nie_abgehakt_ab_starttag", "B beginnt erst morgen", ("A", False),
          chores=[chore("A", 7, 5, 51), chore("B", 7, 5, 52)])
pick_case("wenig_antrieb_ohne_minuten", "Antrieb 1: ohne Dauer und mit 11 Minuten fällt weg", None, drive=1,
          chores=[chore("A", 7, None, 30), chore("B", 7, 11, 30)])
pick_case("mittlerer_antrieb_nimmt_alles", "Antrieb 3: auch 20 Minuten und ohne Dauer", ("B", True), drive=3,
          chores=[chore("A", 7, None, 30), chore("B", 7, 20, 30)])
pick_case("reihenfolge_nach_id", "Übergeben als D, A, C: derselbe Vorschlag", ("C", True), chores=[FRIDGE, SINK, FLOOR])
pick_case("fremde_id_uebersprungen", "Übersprungen war eine inzwischen gelöschte Sache", ("C", True), skipped=["X"])

# Fragebögen: call ist score, series oder pdf_rows
questionnaire = []
def q_case(name, fall, definition, call, args, expect):
    questionnaire.append((name, {"fall": fall, "definition": definition, "call": call, "args": args, "expect": expect}))

# Form eines Bogens mit n gewerteten Fragen, extra hängt eine ohne Punktwert an
def form(id, n, options, scoring, span, reverse=(), extra=False, bands=(), source=None, safety=(), version=1,
         rhythm=14):
    items = [{"id": str(i), "text": f"Frage {i}"} | ({"reverse": True} if i in reverse else {}) for i in range(1, n + 1)]
    if extra:
        items.append({"id": str(n + 1), "text": f"Frage {n + 1}", "scored": False})
    return {"id": id, "version": version, "rhythm_days": rhythm,
            "options": [{"value": v, "label": f"Stufe {v}"} for v in options], "items": items, "scoring": scoring,
            "range": list(span), "bands": [{"min": lo, "max": hi, "label": label} for lo, hi, label in bands],
            "bands_source": source, "safety": [{"item": i, "min": m} for i, m in safety]}

def by_id(vals):
    return {str(i): v for i, v in enumerate(vals, 1)}

def filled(d, vals, complete=True, safety_max=None, version=1):
    return {"day": D(d), "version": version, "answers": by_id(vals), "complete": complete, "safety_max": safety_max}

def q_score(complete, total, band=None):
    return {"complete": complete, "total": total, "band": band}

def q_point(d, total, band=None):
    return {"day": D(d), "total": total, "band": band}

def q_row(d, complete, total, safety):
    return {"day": D(d), "complete": complete, "total": total, "band": None, "safety": [list(s) for s in safety]}

SUM = {"kind": "sum"}
GAD7 = form("gad7", 7, range(4), SUM, (0, 21))
PHQ9 = form("phq9", 9, range(4), SUM, (0, 27), extra=True, safety=[("9", 1)], version=2)

q_case("summe", "Sieben Fragen 0-3", GAD7, "score", {"values": by_id([0, 1, 2, 3, 1, 1, 3])}, q_score(True, 11))

q_case("mittel", "Vier Fragen 0-4, Summe 7", form("mittel", 4, range(5), {"kind": "mean"}, (0, 4)), "score",
       {"values": by_id([1, 2, 0, 4])}, q_score(True, 1.75))

q_case("summe_mal_4", "Fünf Fragen 0-5, Summe 12 mal 4",
       form("who5", 5, range(6), {"kind": "sum_times", "factor": 4}, (0, 100)), "score",
       {"values": by_id([3, 2, 3, 2, 2])}, q_score(True, 48))

q_case("umgepolt", "Stufen 1-5, Frage 2 und 3 umgepolt: 1 + (6 - 5) + (6 - 2) + 3",
       form("umgepolt", 4, range(1, 6), SUM, (4, 20), reverse=(2, 3)), "score", {"values": by_id([1, 5, 2, 3])},
       q_score(True, 9))

q_case("unvollstaendig_ohne_punkte", "Frage 4 übersprungen, Frage 7 fehlt", GAD7, "score",
       {"values": by_id([3, 3, 3, None, 3, 3])}, q_score(False, None))

q_case("zusatzfrage_zaehlt_nicht", "Fragen 1-9 zusammen 9, Zusatzfrage mit 3", PHQ9, "score",
       {"values": by_id([1] * 9 + [3])}, q_score(True, 9))

q_case("band_mit_beleg", "Bänder 0-4 und 5-9 mit Beleg: 4, 5 und 10, das in keinem Band liegt",
       form("gad7", 7, range(4), SUM, (0, 21), bands=[(0, 4, "Band A"), (5, 9, "Band B")], source="Beleg"), "series",
       {"answers": [filled(1, [1, 1, 1, 1, 0, 0, 0]), filled(15, [1, 1, 1, 1, 1, 0, 0]), filled(29, [2, 2, 2, 1, 1, 1, 1])]},
       [q_point(1, 4, "Band A"), q_point(15, 5, "Band B"), q_point(29, 10)])

q_case("serie_nur_beendete_dieser_version", "Tag 1 mit Version 1, Tag 43 nicht beendet, Tag 29 vor Tag 15 übergeben",
       PHQ9, "series",
       {"answers": [filled(1, [1] * 10), filled(29, [2] * 10, version=2), filled(15, [1] * 10, version=2),
                    filled(43, [3] * 10, complete=False, safety_max=3, version=2)]},
       [q_point(15, 9), q_point(29, 18)])

q_case("altes_ausfuellen_ohne_zusatzfrage", "Tag 1 vor der Zusatzfrage ausgefüllt, gleiche Version", PHQ9, "series",
       {"answers": [filled(1, [1] * 9, version=2), filled(15, [1] * 9 + [2], version=2)]}, [q_point(1, 9), q_point(15, 9)])

q_case("pdf_nicht_beendet_und_alte_version",
       "Die letzten 3 von 4: Tag 15 mit Version 1 ohne Punkte, Tag 29 beendet, Tag 43 abgebrochen mit Frage 9 erst 2, dann 0",
       PHQ9, "pdf_rows",
       {"answers": [filled(43, [1] * 8 + [0], complete=False, safety_max=2, version=2), filled(1, [0] * 10, version=2),
                    filled(15, [1] * 9, safety_max=1), filled(29, [1] * 8 + [0, 1], version=2)], "last": 3},
       [q_row(15, True, None, [("9", 1, 1)]), q_row(29, True, 8, [("9", 0, 0)]), q_row(43, False, None, [("9", 0, 2)])])

WSAS = form("wsas", 5, range(9), SUM, (0, 40))
PSS10 = form("pss10", 10, range(5), SUM, (0, 40), reverse=(4, 5, 7, 8), rhythm=30)

q_case("wsas_beendet", "Fünf Fragen 0-8", WSAS, "score", {"values": by_id([8, 0, 5, 3, 6])}, q_score(True, 22))

q_case("wsas_nicht_beendet", "Nach Frage 3 abgebrochen", WSAS, "pdf_rows",
       {"answers": [filled(1, [8, 0, 5], complete=False)], "last": 4}, [q_row(1, False, None, [])])

q_case("pss10_beendet", "Alles 1: sechs Fragen mit 1, vier umgepolte mit 3", PSS10, "score", {"values": by_id([1] * 10)},
       q_score(True, 18))

q_case("pss10_nicht_beendet", "Alle Fragen beantwortet, aber nicht auf Fertig getippt", PSS10, "pdf_rows",
       {"answers": [filled(1, [1] * 10, complete=False)], "last": 4}, [q_row(1, False, None, [])])

def write(todo, flat_pings=False):
    for n, (name, body) in enumerate(todo, 1):
        text = json.dumps(body, ensure_ascii=False, indent=2)
        # flache Objekte und Listen ohne Verschachtelung auf eine Zeile
        text = re.sub(r"\{\n\s*([^{}\[\]]*?)\n\s*\}", lambda m: "{ " + re.sub(r"\n\s*", " ", m.group(1)) + " }", text)
        text = re.sub(r"\[\n\s*([^{}\[\]]*?)\n\s*\]", lambda m: "[" + re.sub(r"\n\s*", " ", m.group(1)) + "]", text)
        if flat_pings:
            text = re.sub(r"\{\n\s*(\"at\"[^{}]*?)\n\s*\}", lambda m: "{ " + re.sub(r"\n\s*", " ", m.group(1)) + " }", text)
        (out / f"{n:02d}_{name}.json").write_text(text + "\n")

if kind == "remind":
    assert len(remind) == 33
    write(remind, flat_pings=True)
elif kind == "stats":
    assert len(stats) == 35
    write(stats)
elif kind == "therapy":
    assert len(therapy) == 22
    write(therapy)
elif kind == "questionnaire":
    assert len(questionnaire) == 14
    write(questionnaire)
elif kind == "household":
    assert len(household) == 14
    write(household)
else:
    assert len(cases) == 58
    write(cases)
