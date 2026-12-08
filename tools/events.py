#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

"""Writes Artemis/models/answers/Events.swift: the day-precise dates Wikidata (CC0) holds for the events below.
Each event: names, item, then where its point, start and end are read (`P793/Q495307/P580` = that qualifier of that event)."""
import json, urllib.request

EVENTS = [
    ("world war ii;world war 2;world war two;ww2;wwii;second world war", "Q362", "-", "P580", "P582", ""),
    ("world war i;world war 1;world war one;ww1;wwi;first world war;great war", "Q361", "-", "P580", "P582", ""),
    ("moon landing;first moon landing;apollo 11;man land on the moon;first man on the moon;we land on the moon", "Q43653", "P793/Q495307/P580", "-", "-", ""),
    ("fall of the berlin wall;berlin wall", "Q69163529", "P585", "-", "-", ""),
    ("sinking of the titanic;titanic sinking;titanic", "Q2577588", "-", "P580", "P582", ""),
    ("9/11;9 11;911;september 11 attacks;9/11 attacks;september 11th attacks", "Q10806", "P585", "-", "-", ""),
    ("jfk assassination;kennedy assassination;assassination of jfk;assassination of kennedy;assassination of john f kennedy;jfk shot;kennedy shot", "Q193484", "P585", "-", "-", ""),
    ("d-day;d day;normandy landings", "Q16470", "P580", "-", "-", ""),
    ("battle of hastings", "Q83224", "P585", "-", "-", ""),
    ("magna carta;magna carta signed", "Q12519", "P571", "-", "-", ""),
    ("declaration of independence;declaration of independence signed;us declaration of independence", "Q127912", "P585", "-", "-", ""),
    ("french revolution", "Q6534", "-", "P580", "P582", ""),
    ("american civil war;us civil war", "Q8676", "-", "P580", "P582", ""),
    ("cold war", "Q8683", "-", "P580", "P582", ""),
    ("vietnam war", "Q8740", "-", "P580", "P582", ""),
    ("korean war", "Q8663", "-", "P580", "P582", ""),
    ("gulf war;first gulf war", "Q37643", "-", "P580", "P582", ""),
    ("iraq war;second gulf war", "Q545449", "-", "P580", "P582", ""),
    ("chernobyl;chernobyl disaster;chernobyl explosion", "Q486", "P585", "-", "-", ""),
    ("fukushima;fukushima disaster;fukushima nuclear disaster", "Q171178", "P585", "-", "-", ""),
    ("great fire of london;fire of london", "Q164679", "-", "P580", "P582", ""),
    ("hurricane katrina", "Q16422", "-", "P580", "P582", ""),
    ("boxing day tsunami;2004 tsunami;indian ocean tsunami;2004 indian ocean earthquake", "Q130754", "P585", "-", "-", ""),
    ("brexit;uk leave the eu;britain leave the eu", "Q7888194", "P585", "-", "-", ""),
    ("coronation of charles iii;king charles coronation;coronation of king charles;king charles's coronation;charles's coronation", "Q113857620", "P585", "-", "-", ""),
    ("coronation of elizabeth ii;queen elizabeth coronation;coronation of queen elizabeth;queen's coronation", "Q3797766", "P585", "-", "-", ""),
    ("battle of waterloo", "Q48314", "P585", "-", "-", ""),
    ("battle of trafalgar", "Q171416", "P585", "-", "-", ""),
    ("wall street crash;wall street crash of 1929;1929 crash;stock market crash of 1929", "Q201684", "-", "P580", "P582", ""),
    ("gunpowder plot", "Q45810", "P585", "-", "-", ""),
    ("partition of india;indian independence;india gain independence;india become independent", "Q129053", "P585", "-", "-", ""),
    ("challenger disaster;space shuttle challenger disaster;challenger explosion", "Q858145", "P585", "-", "-", ""),
    ("first flight;wright brothers first flight;wright brothers' first flight;first powered flight", "Q46047837", "P585", "-", "-", ""),
    ("sputnik;sputnik 1;sputnik launch", "Q80811", "P619", "-", "-", ""),
    ("first man in space;first human in space;vostok 1;gagarin's flight", "Q182524", "P619", "-", "-", ""),
    ("hiroshima;hiroshima bombing;bombing of hiroshima;atomic bombing of hiroshima", "Q703203", "P585", "-", "-", ""),
    ("pearl harbor;pearl harbour;attack on pearl harbor;attack on pearl harbour;pearl harbor attack", "Q52418", "P585", "-", "-", ""),
    ("ve day;v-e day;victory in europe day", "Q700983", "P580", "-", "-", ""),
    ("vj day;v-j day;victory over japan day", "Q618979", "P585", "-", "-", ""),
    ("armistice;armistice of 1918", "Q253224", "P585", "-", "-", ""),
    ("german reunification;reunification of germany;germany reunify;germany reunite", "Q56039", "P582", "-", "-", ""),
    ("dissolution of the soviet union;collapse of the soviet union;fall of the soviet union;soviet union collapse;soviet union fall;ussr collapse;ussr fall", "Q5167679", "P585", "-", "-", ""),
    ("fall of constantinople;constantinople fall", "Q160077", "P582", "-", "-", ""),
    ("battle of the somme", "Q132568", "-", "P580", "P582", ""),
    ("battle of britain", "Q154720", "-", "P580", "P582", ""),
    ("cuban missile crisis", "Q128160", "-", "P580", "P582", ""),
    ("easter rising", "Q193689", "-", "P580", "P582", ""),
    ("boston tea party", "Q19024", "P585", "-", "-", ""),
    ("storming of the bastille", "Q6539", "P585", "-", "-", ""),
    ("cultural revolution", "Q8690", "-", "P580", "P582", ""),
    ("hindenburg disaster", "Q3182723", "P585", "-", "-", ""),
    ("2026 winter olympics;milan olympics", "Q4630399", "-", "P580", "P582", "winter olympics;olympics"),
    ("2028 olympics;2028 summer olympics;la olympics;los angeles olympics", "Q1451505", "-", "P580", "P582", "summer olympics;olympics"),
    ("2030 winter olympics", "Q29389034", "-", "P580", "P582", "winter olympics;olympics"),
    ("2032 olympics;2032 summer olympics;brisbane olympics", "Q31039462", "-", "P580", "P582", "summer olympics;olympics"),
    ("2034 winter olympics", "Q113511381", "-", "P580", "P582", "winter olympics;olympics"),
    ("2026 world cup", "Q5020214", "-", "P580", "P582", "world cup"),
    ("2030 world cup", "Q14935989", "-", "P580", "P582", "world cup"),
    ("euro 2028;euros 2028", "Q37417257", "-", "P580", "P582", "euros;euro"),
]

LABELS = {"Q43653": "Apollo 11 Moon landing", "Q16470": "D-Day", "Q700983": "VE Day"}

def get(url):
    request = urllib.request.Request(url, headers={"User-Agent": "Artemis (https://artemisbrowser.app)"})
    return json.load(urllib.request.urlopen(request, timeout=120))

def day(value):
    model = value.get("calendarmodel", "")
    return value["time"][1:11] if value.get("precision", 0) >= 11 and model.endswith(("Q1985727", "Q1985786")) else ""

def read(claims, path):
    """the best-ranked day-precise date at `path`, or "" """
    if path == "-":
        return ""
    prop, *rest = path.split("/")
    found = [c for c in claims.get(prop, []) if c["rank"] != "deprecated"]
    found = sorted(found, key=lambda c: c["rank"] != "preferred")
    for c in found:
        if rest:
            if c["mainsnak"].get("datavalue", {}).get("value", {}).get("id") != rest[0]:
                continue
            for q in c.get("qualifiers", {}).get(rest[1], []):
                if "datavalue" in q and day(q["datavalue"]["value"]):
                    return day(q["datavalue"]["value"])
        elif "datavalue" in c["mainsnak"] and day(c["mainsnak"]["datavalue"]["value"]):
            return day(c["mainsnak"]["datavalue"]["value"])
    return ""

rows = []
for names, qid, point, start, end, series in EVENTS:
    entity = get(f"https://www.wikidata.org/wiki/Special:EntityData/{qid}.json")["entities"][qid]
    dates = [read(entity["claims"], p) for p in (point, start, end)]
    assert any(dates), f"{qid} has no day-precise date"
    label = LABELS.get(qid, entity["labels"]["en"]["value"])
    rows.append("|".join([names, label[0].upper() + label[1:], *dates, series]))

body = "\n".join("        " + r for r in rows)
open("Artemis/models/answers/Events.swift", "w").write(f'''// generated by tools/events.py from Wikidata (CC0); do not edit
nonisolated extension EventAnswer {{
    /// a line each, `|` between: names `;`, label, day, start, end (yyyy-MM-dd as Wikidata gives it, or empty),
    /// series it is the next of `;`
    static let table = """
{body}
        """
}}
''')
print(len(rows), "events")
