"""Keys for the fun-fact tables (content/prices/facts/*.tsv), shared by wine_facts.py (writes them) and build_app_wines.py (reads them)."""
import re
import unicodedata


def fold(s):
    s = "".join(c for c in unicodedata.normalize("NFD", s or "") if unicodedata.category(c) != "Mn").lower()
    return " ".join("".join(c if c.isalnum() else " " for c in s).split())


def producer_key(producer):
    return fold(producer)


def place_key(country, region="", appellation=""):
    return "|".join(fold(x) for x in (country, region, appellation))


_NOISE = re.compile(r"\((?:[^)]*)\)|\b(?:19|20)\d\d\b|\bnv\b|\d+(?:\.\d+)?\s*(?:ml|cl|l|ltr)\b|\b(?:magnum|jeroboam|half bottle|case|gift box)\b", re.I)


def label_key(producer, wine):
    """one wine without its vintage and bottle size: 'Domaine Ponsot Clos Saint Denis 2019 (1.5L)' -> 'domaine ponsot|domaine ponsot clos saint denis'"""
    return fold(producer) + "|" + fold(_NOISE.sub(" ", wine or ""))
