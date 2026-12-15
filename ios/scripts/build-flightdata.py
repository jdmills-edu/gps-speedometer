#!/usr/bin/env python3
"""Builds Speedo/Airlines.json and Speedo/Airports.json for flight identification.

Sources:
  * Airlines: OpenFlights airline database (ODbL), as packaged in the npm module
    `airline-codes` (airlines.json). https://openflights.org/data
  * Airports: the `airportsdata` Python package (MIT), airports with an IATA code.

Usage:
    npm pack airline-codes && tar xzf airline-codes-*.tgz      # gives package/airlines.json
    pip install airportsdata
    python3 scripts/build-flightdata.py package/airlines.json

Airlines.json: {"AAL": ["AA", "American Airlines", "AMERICAN"], ...} (ICAO → IATA, name, radio callsign)
Airports.json: {"KLAX": ["LAX", "Los Angeles International Airport", "Los Angeles", lat, lon, "America/Los_Angeles"], ...}
"""
import json
import os
import re
import sys

import airportsdata

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "Speedo")


def clean(v):
    return "" if v in (None, "\\N", "-", "N/A") else v.strip()


def airlines(path):
    rows = json.load(open(path))
    out = {}
    for r in rows:
        icao, iata, name = clean(r.get("icao")), clean(r.get("iata")), clean(r.get("name"))
        if not re.fullmatch(r"[A-Z]{3}", icao) or not name:
            continue
        entry = [iata if re.fullmatch(r"[A-Z0-9]{2}", iata) else "", name, clean(r.get("callsign"))]
        old = out.get(icao)
        # Several airlines can share a code over the years: prefer active ones with an IATA code.
        rank = (r.get("active") == "Y", bool(entry[0]))
        if old is None or rank > old[1]:
            out[icao] = (entry, rank)
    return {k: v[0] for k, v in sorted(out.items())}


def airports():
    out = {}
    for icao, a in airportsdata.load("ICAO").items():
        if a.get("iata") and re.fullmatch(r"[A-Z]{3}", a["iata"]):
            out[icao] = [a["iata"], a["name"], a.get("city", ""), round(a["lat"], 4), round(a["lon"], 4), a.get("tz", "")]
    return out


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    for name, data in (("Airlines.json", airlines(sys.argv[1])), ("Airports.json", airports())):
        path = os.path.join(OUT, name)
        with open(path, "w") as f:
            json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
        print(f"Wrote {name}: {len(data)} entries, {os.path.getsize(path) // 1024} KB")
