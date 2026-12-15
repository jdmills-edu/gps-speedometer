#!/usr/bin/env python3
"""Builds Speedo/Atlas.json: the offline landmarks used in flight mode.

Sources:
  * Natural Earth 1:10m physical layers (public domain): mountain ranges, deserts,
    plateaus, islands, capes, waterfalls, lakes, seas, bays, straits and major rivers.
    https://www.naturalearthdata.com  (also packaged on conda-forge as cartopy_offlinedata)
  * GeoNames cities (CC BY 4.0), via the geonamescache Python package: cities of
    150,000 people or more.

Usage:
    pip install pyshp geonamescache
    python3 scripts/build-atlas.py /path/to/natural_earth_shapefiles_dir

The shapefile directory must hold ne_10m_geography_regions_polys, _regions_points,
_marine_polys, ne_10m_lakes and ne_10m_rivers_lake_centerlines (.shp/.dbf/.shx).

Output, one compact JSON array of features:
    {"n": name, "k": kind, "s": subtitle, "i": importance, "w": wikidata id or "",
     "p": [[lat, lon], ...]}
A point feature has one point; an area or river has up to MAX_SAMPLES points spread
along its outline or course (plus its middle for areas), so the app can measure the
distance to the nearest part of it rather than to a centre hundreds of km away.
"""
import json
import math
import os
import sys

import geonamescache
import shapefile

MAX_SAMPLES = 16
OUT = os.path.join(os.path.dirname(__file__), "..", "Speedo", "Atlas.json")


def km(a, b):
    (la1, lo1), (la2, lo2) = a, b
    p1, p2 = math.radians(la1), math.radians(la2)
    dp, dl = p2 - p1, math.radians(lo2 - lo1)
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * 6371 * math.asin(math.sqrt(min(1, h)))


def sample_line(pts, spacing_km, cap):
    """Points about every spacing_km along a polyline (lat, lon), at most cap of them."""
    if not pts:
        return []
    total = sum(km(pts[i], pts[i + 1]) for i in range(len(pts) - 1))
    step = max(spacing_km, total / max(1, cap - 1)) if total else spacing_km
    out, acc = [pts[0]], 0.0
    for i in range(len(pts) - 1):
        acc += km(pts[i], pts[i + 1])
        if acc >= step:
            out.append(pts[i + 1])
            acc = 0.0
    if out[-1] != pts[-1]:
        out.append(pts[-1])
    return out[:cap]


def ring_centroid(ring):
    a = cx = cy = 0.0
    for (y1, x1), (y2, x2) in zip(ring, ring[1:] + ring[:1]):
        f = x1 * y2 - x2 * y1
        a += f
        cx += (x1 + x2) * f
        cy += (y1 + y2) * f
    if abs(a) < 1e-12:
        ys, xs = zip(*ring)
        return [sum(ys) / len(ys), sum(xs) / len(xs)]
    return [cy / (3 * a), cx / (3 * a)]


def polygon_samples(shape):
    """Largest ring's middle plus points spread around its outline."""
    parts = list(shape.parts) + [len(shape.points)]
    rings = [[(p[1], p[0]) for p in shape.points[parts[i]:parts[i + 1]]] for i in range(len(parts) - 1)]
    ring = max(rings, key=len)
    middle = ring_centroid(ring)
    outline = sample_line(ring, 20, MAX_SAMPLES - 1)
    return [middle] + outline


def rnd(points):
    return [[round(la, 3), round(lo, 3)] for la, lo in points]


def records(path):
    r = shapefile.Reader(path)
    fields = [f[0].lower() for f in r.fields[1:]]
    for sr in r.iterShapeRecords():
        yield dict(zip(fields, sr.record)), sr.shape


def english(rec):
    return (rec.get("name_en") or rec.get("name") or "").strip()


LAKE_WORDS = ("lake", "lago", "lac ", "loch", "reservoir", "res.", "embalse", "vodokhranilishche",
              "sea", "bay", "arm", "lagoon", "pond", "dam", "mere", "see", "järvi", "jezioro", "ozero", "gölü", "hu")
RIVER_WORDS = ("river", "rio ", "río ", "rivière", "fleuve", "creek", "fork", "canal")


def lake_name(name, reservoir):
    """Natural Earth stores "Erie" for Lake Erie; spoken aloud that needs the word."""
    low = name.lower()
    if any(w in low.split() or low.startswith(w) or low.endswith(w) for w in LAKE_WORDS):
        return name
    return f"{name} Reservoir" if reservoir else f"Lake {name}"


RIVER_SPECIAL = {"Grande": "Rio Grande"}


def river_name(name):
    if name in RIVER_SPECIAL:
        return RIVER_SPECIAL[name]
    low = name.lower() + " "
    return name if any(w in low for w in RIVER_WORDS) else f"{name} River"


REGION_KINDS = {
    "range/mtn": ("range", "Mountain range"), "desert": ("desert", "Desert"),
    "plateau": ("plateau", "Plateau"), "plain": ("plain", "Plain"), "basin": ("basin", "Basin"),
    "delta": ("delta", "River delta"), "valley": ("valley", "Valley"), "gorge": ("gorge", "Gorge"),
    "island": ("island", "Island"), "island group": ("islands", "Island group"),
    "peninsula": ("peninsula", "Peninsula"), "pen/cape": ("peninsula", "Peninsula"),
    "isthmus": ("isthmus", "Isthmus"), "wetlands": ("wetlands", "Wetlands"),
    "lowland": ("plain", "Lowland"), "foothills": ("range", "Foothills"),
    "depression": ("basin", "Depression"), "tundra": ("plain", "Tundra"),
    "coast": ("coast", "Coast"), "geoarea": ("region", "Region"),
}
POINT_KINDS = {"cape": ("cape", "Cape"), "waterfall": ("waterfall", "Waterfall"),
               "island": ("island", "Island"), "island group": ("islands", "Island group")}
MARINE_KINDS = {"sea": "Sea", "gulf": "Gulf", "bay": "Bay", "strait": "Strait", "sound": "Sound",
                "channel": "Channel", "fjord": "Fjord", "lagoon": "Lagoon", "inlet": "Inlet"}


def build(ne_dir):
    out = []

    def add(name, kind, subtitle, importance, wikidata, points):
        if name and points:
            out.append({"n": name, "k": kind, "s": subtitle, "i": round(importance, 2),
                        "w": wikidata or "", "p": rnd(points)})

    for rec, shape in records(os.path.join(ne_dir, "ne_10m_geography_regions_polys")):
        kind = REGION_KINDS.get(rec["featurecla"].lower())
        if kind and rec["scalerank"] <= 6:
            add(english(rec), kind[0], kind[1], 15 - rec["scalerank"], rec.get("wikidataid"),
                polygon_samples(shape))

    for rec, shape in records(os.path.join(ne_dir, "ne_10m_geography_regions_points")):
        kind = POINT_KINDS.get(rec["featurecla"].lower())
        if kind and rec["scalerank"] <= 6:
            add(english(rec), kind[0], kind[1], 15 - rec["scalerank"], rec.get("wikidataid"),
                [(rec["lat_y"], rec["long_x"])])

    for rec, shape in records(os.path.join(ne_dir, "ne_10m_geography_marine_polys")):
        sub = MARINE_KINDS.get(rec["featurecla"].lower())
        if sub and rec["scalerank"] <= 5:
            add(english(rec), "water", sub, 15 - rec["scalerank"], rec.get("wikidataid"),
                polygon_samples(shape))

    for rec, shape in records(os.path.join(ne_dir, "ne_10m_lakes")):
        if rec["scalerank"] <= 6 and rec["featurecla"] in ("Lake", "Reservoir", "Alkaline Lake"):
            reservoir = rec["featurecla"] == "Reservoir"
            sub = "Reservoir" if reservoir else "Lake"
            # `label` has the usual English form ("Great Bear Lake", "Lake Tahoe").
            name = (rec.get("label") or rec.get("name") or "").strip()
            if not name:
                continue
            add(lake_name(name, reservoir), "lake", sub, 15 - rec["scalerank"], rec.get("wikidataid"),
                polygon_samples(shape))

    # Rivers come in many segments; join by name and spread samples along all of them.
    rivers = {}
    for rec, shape in records(os.path.join(ne_dir, "ne_10m_rivers_lake_centerlines")):
        name = english(rec)
        if rec.get("featurecla") != "River" or not name or rec["scalerank"] > 5:
            continue
        r = rivers.setdefault(name, {"rank": rec["scalerank"], "w": rec.get("wikidataid"), "pts": []})
        r["rank"] = min(r["rank"], rec["scalerank"])
        parts = list(shape.parts) + [len(shape.points)]
        for i in range(len(parts) - 1):
            line = [(p[1], p[0]) for p in shape.points[parts[i]:parts[i + 1]]]
            r["pts"] += sample_line(line, 25, 60)
    for name, r in rivers.items():
        pts = r["pts"]
        if len(pts) > 60:  # long rivers: thin evenly, keep the ends
            pts = [pts[round(j * (len(pts) - 1) / 59)] for j in range(60)]
        add(river_name(name), "river", "River", 14 - r["rank"], r["w"], pts)

    gc = geonamescache.GeonamesCache()
    countries = {c["iso"]: c["name"] for c in gc.get_countries().values()}
    for c in gc.get_cities().values():
        pop = c["population"]
        if pop < 150_000:
            continue
        millions = pop / 1e6
        size = f"{millions:.1f} million" if millions >= 1 else f"{round(pop, -3):,}"
        country = countries.get(c["countrycode"], "")
        sub = f"City in {country}, pop. {size}" if country else f"City, pop. {size}"
        add(c["name"], "city", sub, 2 * math.log10(pop), "", [(c["latitude"], c["longitude"])])

    return out


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    features = build(sys.argv[1])
    with open(OUT, "w") as f:
        json.dump(features, f, ensure_ascii=False, separators=(",", ":"))
    kinds = {}
    for x in features:
        kinds[x["k"]] = kinds.get(x["k"], 0) + 1
    print(f"Wrote {len(features)} features, {os.path.getsize(OUT) // 1024} KB: {kinds}")
