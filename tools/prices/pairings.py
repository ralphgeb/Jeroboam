"""Aromas (at least 3) and food pairings for every wine in the price list, by rules. Used by enrich_details.py.

Aromas: a wine whose shop description gives fewer than 3 aromas is topped up to 4 with what is typical for it, in this order:
  1. its appellation / style (AROMA_RULES: Chablis, Champagne, Port, Chianti ...),
  2. its grapes (content/grapes.yaml, the first grape first, blends interleaved),
  3. its colour (generic).
Only words of the app's aroma wheel (content/aromas.yaml) are used. The shop's own aromas always stay first; a wine that already
has 3 or more is never touched. `aromas_source` says what was added ("shop description + typical", "typical for Pinot Noir").

Food: up to 4 dishes, never taken from a shop. Sparkling, sweet, fortified, rosé and orange wines use their style's list (the grape
would mislead: a Pinot Noir fizz is not a roast duck wine); red and white wines take the pairings of their region first (Chianti ->
pizza and bistecca, Rioja -> roast lamb and chorizo ...), then the grape's own (grapes.yaml), then generic ones for the colour.
"""
import re
import unicodedata


def fold(s):
    s = "".join(c for c in unicodedata.normalize("NFD", s or "") if unicodedata.category(c) != "Mn").lower()
    return " ".join("".join(c if c.isalnum() else " " for c in s).split())


def _rules(rows):
    return [(re.compile(rx), cols and set(cols.split(",")), vals) for rx, cols, vals in rows]


# ---------------------------------------------------------------- aromas (words of the app's wheel only)
AROMA_RULES = _rules([
    (r"\bchampagne\b|\bcremant\b|metodo classico|franciacorta|trento|blanc de blancs|traditional method", "Sparkling", ["Brioche", "Green apple", "Lemon", "Biscuit"]),
    (r"\bprosecco\b|\basti\b|moscato d asti|pet nat", "Sparkling", ["Pear", "Green apple", "Blossom", "Peach"]),
    (r"\bcava\b", "Sparkling", ["Green apple", "Lemon", "Biscuit", "Almond"]),
    (r"english sparkling|\bsekt\b|\bcrémant\b", "Sparkling", ["Green apple", "Lemon", "Brioche", "Pear"]),
    (r".", "Sparkling", ["Green apple", "Lemon", "Brioche", "Pear"]),
    (r"\bport\b|porto|vintage port|ruby|late bottled", "Fortified", ["Black plum", "Chocolate", "Kirsch", "Fig"]),
    (r"tawny|colheita", "Fortified", ["Caramel", "Walnut", "Raisin", "Toffee"]),
    (r"\bfino\b|manzanilla", "Fortified", ["Almond", "Saline", "Bread dough", "Green apple"]),
    (r"oloroso|amontillado|palo cortado|sherry|jerez", "Fortified", ["Walnut", "Toffee", "Raisin", "Caramel"]),
    (r"madeira|malmsey|bual|sercial|verdelho", "Fortified", ["Caramel", "Walnut", "Marmalade", "Toffee"]),
    (r"marsala|banyuls|maury|rivesaltes|muscat de", "Fortified", ["Raisin", "Fig", "Caramel", "Orange peel"]),
    (r".", "Fortified", ["Raisin", "Caramel", "Walnut", "Fig"]),
    (r"sauternes|barsac|tokaj|trockenbeerenauslese|beerenauslese|eiswein|ice ?wine|sauternais|monbazillac|passito|vin santo", "Sweet", ["Honey", "Apricot", "Marmalade", "Dried apricot"]),
    (r".", "Sweet", ["Honey", "Apricot", "Peach", "Marmalade"]),
    (r"\bchablis\b", "White", ["Lemon", "Wet stones", "Green apple", "Chalk"]),
    (r"sancerre|pouilly fume|menetou|quincy|reuilly", "White", ["Grapefruit", "Flint", "Gooseberry", "Grass"]),
    (r"muscadet", "White", ["Lemon", "Saline", "Green apple", "Wet stones"]),
    (r"vouvray|savennieres|montlouis", "White", ["Quince", "Honey", "Green apple", "Wet wool"]),
    (r"meursault|puligny|chassagne|corton charlemagne|montrachet", "White", ["Butter", "Hazelnut", "Pear", "Toast"]),
    (r"macon|pouilly fuisse|saint veran|bourgogne blanc", "White", ["Green apple", "Pear", "Blossom", "Lemon"]),
    (r"marlborough|sauvignon blanc", "White", ["Passion fruit", "Grapefruit", "Gooseberry", "Grass"]),
    (r"mosel|riesling|rheingau|nahe|pfalz|rheinhessen|alsace riesling", "White", ["Lime", "Green apple", "Peach", "Wet stones"]),
    (r"gruner|wachau|kamptal|kremstal", "White", ["Green apple", "White pepper", "Lime", "Grapefruit"]),
    (r"albarino|rias baixas", "White", ["Peach", "Lemon", "Saline", "Blossom"]),
    (r"soave|gavi|verdicchio|vermentino|pinot grigio|friuli|fiano|greco", "White", ["Pear", "Lemon", "Blossom", "Almond"]),
    (r"santorini|assyrtiko", "White", ["Lemon", "Saline", "Wet stones", "Peach"]),
    (r"barolo|barbaresco|nebbiolo|langhe|roero", "Red", ["Red cherry", "Rose", "Leather", "Liquorice"]),
    (r"chianti|brunello|montepulciano|sangiovese|morellino|carmignano", "Red", ["Red cherry", "Dried herbs", "Leather", "Violet"]),
    (r"amarone|valpolicella|ripasso|recioto", "Red", ["Black cherry", "Raisin", "Cloves", "Chocolate"]),
    (r"bordeaux|medoc|pauillac|margaux|julien|estephe|pomerol|saint emilion|st emilion|graves|pessac|listrac|moulis|fronsac|castillon|cotes de", "Red", ["Blackcurrant", "Cedar", "Tobacco", "Black plum"]),
    (r"gevrey|chambolle|vosne|nuits|volnay|pommard|beaune|morey|corton|bourgogne|burgundy|santenay|marsannay|givry|mercurey|pinot noir", "Red", ["Red cherry", "Raspberry", "Forest floor", "Mushroom"]),
    (r"beaujolais|fleurie|morgon|brouilly|moulin a vent|julienas|chiroubles|chenas|regnie|saint amour", "Red", ["Red cherry", "Strawberry", "Blossom", "Liquorice"]),
    (r"cote rotie|hermitage|crozes|cornas|saint joseph", "Red", ["Blackberry", "Black pepper", "Smoke", "Violet"]),
    (r"chateauneuf|gigondas|vacqueyras|cairanne|rasteau|ventoux|luberon|cotes du rhone|rhone", "Red", ["Black cherry", "Garrigue", "Black pepper", "Liquorice"]),
    (r"rioja|ribera del duero|toro|navarra|tempranillo", "Red", ["Red plum", "Vanilla", "Leather", "Cloves"]),
    (r"priorat|montsant|garnacha|garnatxa|grenache", "Red", ["Black cherry", "Liquorice", "Dried herbs", "Raspberry"]),
    (r"douro|dao|alentejo|touriga", "Red", ["Black plum", "Violet", "Dried herbs", "Blackberry"]),
    (r"mendoza|malbec|uco|lujan|cahors", "Red", ["Blackberry", "Violet", "Black plum", "Chocolate"]),
    (r"barossa|mclaren|shiraz|syrah|coonawarra|hunter", "Red", ["Blackberry", "Black pepper", "Chocolate", "Liquorice"]),
    (r"napa|sonoma|paso robles|cabernet sauvignon", "Red", ["Blackcurrant", "Black cherry", "Vanilla", "Cedar"]),
    (r"zinfandel|primitivo|lodi", "Red", ["Jammy fruit", "Black cherry", "Black pepper", "Sweet spice"]),
    (r"etna|nero d avola|sicilia|sicily", "Red", ["Red cherry", "Dried herbs", "Black pepper", "Liquorice"]),
    (r"carmenere|maipo|colchagua|chile", "Red", ["Black cherry", "Green bell pepper", "Chocolate", "Blackcurrant"]),
    (r"pinotage|stellenbosch|swartland|paarl|south africa", "Red", ["Black plum", "Smoke", "Blackberry", "Mint"]),
    (r"\bmerlot\b", "Red", ["Black plum", "Chocolate", "Red cherry", "Cedar"]),
])

GENERIC_AROMAS = {
    "Red": ["Red cherry", "Black plum", "Vanilla", "Black pepper"],
    "White": ["Green apple", "Lemon", "Peach", "Blossom"],
    "Rosé": ["Strawberry", "Red cherry", "Raspberry", "Melon"],
    "Sparkling": ["Green apple", "Lemon", "Brioche", "Biscuit"],
    "Sweet": ["Honey", "Apricot", "Marmalade", "Peach"],
    "Fortified": ["Raisin", "Caramel", "Walnut", "Fig"],
    "Orange": ["Dried apricot", "Orange peel", "Honey", "Almond"],
}


# ---------------------------------------------------------------- food
STYLE_FOOD = {
    "Sparkling": _rules([
        (r"\bchampagne\b|blanc de blancs", None, ["Oysters", "Smoked salmon", "Brie", "Sushi"]),
        (r"\bprosecco\b", None, ["Prosciutto and melon", "Aperitivo snacks", "Fried seafood", "Risotto"]),
        (r"\bcava\b", None, ["Tapas", "Jamón", "Paella", "Fried calamari"]),
        (r"\basti\b|moscato|demi sec|doux|sweet", None, ["Fruit tarts", "Panettone", "Almond cake", "Fresh strawberries"]),
        (r"rose|rosado|rosato", None, ["Sushi", "Prawn cocktail", "Fresh strawberries", "Charcuterie"]),
        (r"lambrusco", None, ["Lasagne", "Prosciutto", "Tortellini", "Aged Parmigiano"]),
        (r".", None, ["Oysters", "Fried chicken", "Sushi", "Canapés"]),
    ]),
    "Sweet": _rules([
        (r"sauternes|barsac|monbazillac", None, ["Roquefort", "Foie gras", "Apricot tart", "Crème brûlée"]),
        (r"tokaj", None, ["Foie gras", "Blue cheese", "Apple tart", "Duck liver pâté"]),
        (r"eiswein|ice ?wine|auslese|riesling", None, ["Fruit tarts", "Blue cheese", "Peach cobbler", "Foie gras"]),
        (r"moscato|muscat|asti", None, ["Fruit tarts", "Almond biscotti", "Fresh fruit salad", "Panettone"]),
        (r"vin santo|passito", None, ["Cantucci biscuits", "Almond cake", "Aged cheese", "Fruit cake"]),
        (r".", None, ["Blue cheese", "Foie gras", "Fruit tarts", "Crème brûlée"]),
    ]),
    "Fortified": _rules([
        (r"tawny|colheita", None, ["Crème brûlée", "Almonds", "Aged cheese", "Walnut cake"]),
        (r"\bport\b|porto|ruby|vintage", None, ["Stilton", "Dark chocolate", "Walnuts", "Chocolate desserts"]),
        (r"\bfino\b|manzanilla", None, ["Almonds", "Jamón", "Fried seafood", "Olives"]),
        (r"oloroso|amontillado|palo cortado|sherry|jerez", None, ["Aged cheese", "Mushrooms", "Roast meats", "Jamón"]),
        (r"madeira|malmsey|bual|sercial|verdelho", None, ["Aged cheese", "Fruit cake", "Walnuts", "Consommé"]),
        (r"marsala", None, ["Tiramisu", "Parmigiano", "Almond biscotti", "Zabaglione"]),
        (r".", None, ["Blue cheese", "Nuts", "Dark chocolate", "Fruit cake"]),
    ]),
    "Rosé": _rules([
        (r"provence|bandol|cotes de provence", None, ["Bouillabaisse", "Salade niçoise", "Grilled prawns", "Tapenade"]),
        (r"tavel|lirac", None, ["Grilled lamb", "Charcuterie", "Ratatouille", "Paella"]),
        (r"rosado|navarra|rioja|spain", None, ["Tapas", "Paella", "Grilled prawns", "Jamón"]),
        (r"white zinfandel|blush", None, ["Barbecue", "Spicy snacks", "Fried chicken", "Salads"]),
        (r".", None, ["Grilled prawns", "Salade niçoise", "Charcuterie", "Mediterranean vegetables"]),
    ]),
    "Orange": _rules([
        (r".", None, ["Moroccan tagine", "Charcuterie", "Roast vegetables", "Aged cheese"]),
    ]),
}

FOOD_RULES = _rules([                         # red and white wines: the region first
    (r"chianti|brunello|montepulciano|morellino|toscana|tuscany", "Red", ["Pizza", "Bistecca alla fiorentina", "Pasta with ragù"]),
    (r"barolo|barbaresco|langhe|nebbiolo|roero|piemonte|piedmont", "Red", ["Truffle risotto", "Braised beef", "Aged cheese"]),
    (r"barbera|dolcetto|asti", "Red", ["Tomato pasta", "Salumi", "Agnolotti"]),
    (r"amarone|valpolicella|ripasso|recioto", "Red", ["Braised beef", "Aged cheese", "Risotto all'Amarone"]),
    (r"etna|nero d avola|sicilia|sicily|puglia|primitivo|salento|negroamaro", "Red", ["Pasta alla Norma", "Grilled lamb", "Aged pecorino"]),
    (r"bordeaux|medoc|pauillac|margaux|julien|estephe|pomerol|saint emilion|st emilion|graves|pessac|listrac|moulis|fronsac|castillon", "Red", ["Roast lamb", "Grilled steak", "Duck breast"]),
    (r"gevrey|chambolle|vosne|nuits|volnay|pommard|beaune|morey|corton|santenay|marsannay|bourgogne|burgundy|givry|mercurey", "Red", ["Coq au vin", "Roast duck", "Mushroom dishes"]),
    (r"beaujolais|fleurie|morgon|brouilly|moulin a vent|julienas|chiroubles|chenas|regnie|saint amour", "Red", ["Charcuterie", "Roast chicken", "Soft cheese"]),
    (r"cote rotie|hermitage|crozes|cornas|saint joseph|chateauneuf|gigondas|vacqueyras|cairanne|rasteau|ventoux|luberon|cotes du rhone|rhone", "Red", ["Roast lamb", "Beef stew", "Cassoulet"]),
    (r"languedoc|roussillon|pays d oc|minervois|corbieres|fitou|saint chinian|faugeres|provence|bandol", "Red", ["Cassoulet", "Ratatouille", "Grilled lamb"]),
    (r"cahors|madiran|bergerac|southwest", "Red", ["Duck confit", "Cassoulet", "Grilled steak"]),
    (r"loire|chinon|bourgueil|saumur|anjou|touraine", "Red", ["Pork rillettes", "Grilled sausages", "Roast chicken"]),
    (r"rioja|ribera del duero|toro|navarra|tempranillo|castilla|la mancha|rueda", "Red", ["Roast lamb", "Chorizo", "Grilled steak"]),
    (r"priorat|montsant|penedes|catalunya|garnacha|bierzo|mencia|jumilla|yecla|monastrell", "Red", ["Grilled lamb", "Calçots", "Iberian ham"]),
    (r"douro|dao|alentejo|bairrada|lisboa|portugal|vinho", "Red", ["Roast pork", "Grilled lamb", "Salt cod"]),
    (r"mendoza|argentina|malbec|uco|lujan|salta|patagonia", "Red", ["Asado", "Empanadas", "Grilled steak"]),
    (r"chile|maipo|colchagua|aconcagua|casablanca|carmenere|cachapoal|rapel", "Red", ["Empanadas", "Grilled beef", "Pork ribs"]),
    (r"barossa|mclaren|australia|coonawarra|hunter|yarra|margaret river|shiraz", "Red", ["Barbecue", "Lamb chops", "Burgers"]),
    (r"napa|sonoma|california|paso robles|lodi|central coast|oregon|washington|zinfandel", "Red", ["Burgers", "Barbecue ribs", "Grilled steak"]),
    (r"new zealand|central otago|hawke|martinborough|wairarapa|gimblett", "Red", ["Roast lamb", "Duck", "Mushroom dishes"]),
    (r"south africa|stellenbosch|swartland|paarl|franschhoek|walker bay|pinotage", "Red", ["Braai", "Lamb chops", "Biltong"]),
    (r"lebanon|bekaa|musar", "Red", ["Lamb kofta", "Hummus", "Grilled lamb"]),
    (r"georgia|kakheti|saperavi", "Red", ["Khachapuri", "Shashlik", "Walnut-stuffed aubergine"]),
    (r"austria|blaufrankisch|zweigelt|burgenland|germany|spatburgunder", "Red", ["Roast duck", "Goulash", "Game sausages"]),
    (r"hungary|egri|bull s blood", "Red", ["Goulash", "Paprika stew", "Grilled sausages"]),
    (r"italy|italia|veneto|abruzzo|umbria|marche|lazio|campania|sardinia|sardegna", "Red", ["Pasta with ragù", "Pizza", "Aged Parmigiano"]),
    (r"france|francia", "Red", ["Roast chicken", "Beef stew", "Soft cheese"]),
    (r"spain|espana", "Red", ["Chorizo", "Roast lamb", "Manchego"]),
    (r"chablis|macon|saint veran|pouilly fuisse|chardonnay.*burgundy|bourgogne blanc|meursault|puligny|chassagne|montrachet", "White", ["Oysters", "Roast chicken", "Creamy sauces"]),
    (r"sancerre|pouilly fume|menetou|quincy|reuilly|touraine|loire|vouvray|muscadet|savennieres", "White", ["Goat cheese", "Oysters", "Grilled river fish"]),
    (r"alsace|gewurztraminer", "White", ["Choucroute", "Flammekueche", "Munster cheese"]),
    (r"bordeaux|graves|pessac|entre deux mers", "White", ["Grilled sea bass", "Oysters", "Goat cheese"]),
    (r"provence|languedoc|roussillon|pays d oc|rhone|cotes du rhone|condrieu|viognier", "White", ["Bouillabaisse", "Grilled prawns", "Roast chicken with herbs"]),
    (r"marlborough|new zealand|sauvignon blanc", "White", ["Goat cheese salad", "Green asparagus", "Grilled prawns"]),
    (r"mosel|rheingau|nahe|pfalz|rheinhessen|germany|riesling|kabinett|spatlese", "White", ["Pork schnitzel", "Spicy Thai curry", "Smoked fish"]),
    (r"austria|gruner|wachau|kamptal|kremstal|burgenland", "White", ["Wiener schnitzel", "Asparagus", "Sushi"]),
    (r"albarino|rias baixas|galicia|rueda|verdejo|spain|espana", "White", ["Grilled octopus", "Seafood paella", "Ceviche"]),
    (r"portugal|vinho verde|douro|alvarinho|loureiro|alentejo", "White", ["Grilled sardines", "Salt cod", "Clams"]),
    (r"soave|gavi|verdicchio|vermentino|pinot grigio|friuli|fiano|greco|sicilia|sardegna|italy|italia|veneto|lugana|orvieto", "White", ["Seafood pasta", "Risotto", "Grilled fish"]),
    (r"santorini|assyrtiko|greece|greek", "White", ["Grilled octopus", "Feta", "Grilled fish"]),
    (r"lebanon|bekaa|israel|turkey", "White", ["Mezze", "Grilled fish", "Fattoush"]),
    (r"georgia|kakheti|rkatsiteli", "White", ["Khachapuri", "Grilled trout", "Fresh herbs and cheese"]),
    (r"hungary|furmint|tokaj", "White", ["Roast pork", "Pan-fried fish", "Chicken paprikash"]),
    (r"australia|barossa|clare|eden valley|hunter|margaret river|tasmania", "White", ["Grilled prawns", "Thai salad", "Fish tacos"]),
    (r"california|napa|sonoma|oregon|washington|new york|finger lakes", "White", ["Roast chicken", "Crab cakes", "Grilled salmon"]),
    (r"chile|argentina|casablanca|mendoza|torrontes|uruguay|albarino", "White", ["Ceviche", "Grilled fish", "Empanadas"]),
    (r"south africa|stellenbosch|swartland|chenin|paarl|franschhoek", "White", ["Cape Malay curry", "Grilled fish", "Roast chicken"]),
    (r"england|english|kent|sussex|hampshire", "White", ["Fish and chips", "Oysters", "Roast chicken"]),
    (r"japan|koshu|yamanashi", "White", ["Sushi", "Tempura", "Grilled fish"]),
    (r"france|francia", "White", ["Roast chicken", "Seafood", "Creamy pasta"]),
])

GENERIC_FOOD = {
    "Red": ["Grilled red meat", "Roast chicken", "Aged cheese", "Mushroom dishes"],
    "White": ["Grilled fish", "Roast chicken", "Creamy pasta", "Soft cheese"],
}


RED_ONLY = re.compile(r"\b(chambertin|clos (?:de )?vougeot|clos de la roche|clos saint denis|clos de tart|bonnes mares|musigny|romanee|richebourg|la tache|echezeaux|"
                      r"gevrey|chambolle|vosne|nuits saint georges|volnay|pommard|pauillac|margaux|saint julien|saint estephe|pomerol|saint emilion|"
                      r"haut brion|latour|lafite|mouton rothschild|beaujolais|fleurie|morgon|brouilly|moulin a vent|rasteau|chateauneuf du pape|gigondas|"
                      r"cote rotie|cornas|barolo|barbaresco|chianti|brunello|amarone|valpolicella|rioja|ribera del duero|priorat|tintilla|malbec|"
                      r"cabernet|merlot|pinot noir|shiraz|syrah|zinfandel|tempranillo|nebbiolo|sangiovese|tinto|rouge|rosso|nero d avola|primitivo|"
                      r"cotes? de beaune villages|hautes cotes de nuits)\b")
WHITE_ONLY = re.compile(r"\b(chablis|sancerre|pouilly fume|pouilly fuisse|meursault|puligny|chassagne montrachet|montrachet|savennieres|vouvray|muscadet|"
                        r"sauvignon blanc|chardonnay|riesling|pinot grigio|pinot gris|gruner veltliner|albarino|aligote|ribolla gialla|gewurztraminer|viognier|"
                        r"chenin blanc|verdejo|vermentino|soave|gavi|pacherenc|condrieu|torrontes|semillon|blanc|bianco|blanco|branco|weiss|white)\b")


def guess_colour(row):
    """a colour for a wine that has none, only when its name is plainly red-only or white-only; '' otherwise"""
    t = _location(row)
    red, white = bool(RED_ONLY.search(t)), bool(WHITE_ONLY.search(t))
    if re.search(r"\bblanc de noirs?\b|\brose\b|\bros[eé]\b|\bsparkling\b|\bbrut\b|\bport\b|\bsherry\b|\bsweet\b", t):
        return ""                               # a different style: leave it
    if red and not white: return "Red"
    if white and not red: return "White"
    return ""


def _clean(x):
    return re.sub(r"\s*\(.*?\)", "", x).strip()


def _location(row):
    return fold(" ".join([row.get("appellation", ""), row.get("region", ""), row.get("country", ""), row.get("wine", "")]))


def top_up(row, grapes, grape_info, vocab):
    """aromas: at least 3 (4 when topped up) for a wine with a colour or a grape; fills row['aromas'] and row['aromas_source']"""
    have = [a.strip() for a in row["aromas"].split(",") if a.strip()]
    if len(have) >= 3:
        return
    colour = row["color"]
    loc = _location(row)
    pool = []
    for rx, cols, vals in AROMA_RULES:
        if (cols is None or colour in cols) and rx.search(loc):
            pool += vals
            break
    lists = [grape_info[g]["aromas"] for g in grapes[:3] if g in grape_info]
    for i in range(8):
        for lst in lists:
            if i < len(lst):
                pool.append(lst[i])
    pool += GENERIC_AROMAS.get(colour, [])
    if "oaked" in " ".join(row.get("_style") or []):
        pool += ["Vanilla", "Toast"]
    added = []
    for a in pool:
        if len(have) + len(added) >= 4:
            break
        if a in vocab and a not in have and a not in added:
            added.append(a)
    if not added:
        return
    row["aromas"] = ", ".join(have + added)
    tag = f"typical for {grapes[0]}" if grapes and grapes[0] in grape_info else "typical for the style"
    row["aromas_source"] = (row["aromas_source"] + " + typical") if row["aromas_source"] else tag


def food(row, grapes, grape_info):
    """up to 4 dishes -> '; ' separated text (empty when there is no colour and no grape to go on)"""
    colour = row["color"]
    loc = _location(row)
    out = []

    def add(xs, limit=4):
        for x in xs:
            x = _clean(x)
            if x and x not in out and len(out) < limit:
                out.append(x)

    if colour in STYLE_FOOD:
        for rx, _, vals in STYLE_FOOD[colour]:
            if rx.search(loc):
                add(vals)
                break
        return "; ".join(out)
    if colour not in ("Red", "White"):
        if not grapes:
            return ""
        colour = "Red" if any("black" in (grape_info.get(g, {}).get("berry") or "").lower() for g in grapes[:1]) else "White"
    for rx, cols, vals in FOOD_RULES:
        if (cols is None or colour in cols) and rx.search(loc):
            add(vals, 2)
            break
    for g in grapes[:2]:
        if g in grape_info:
            add(grape_info[g].get("food") or [], 3 if g == grapes[0] else 4)
    add(GENERIC_FOOD.get(colour, []), 4)
    return "; ".join(out[:4])
