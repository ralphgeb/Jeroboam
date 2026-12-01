#!/usr/bin/env python3
"""Adds country, region, appellation, colour, grapes, aromas, short notes and critics' scores to every wine in
content/prices/wine_prices.csv and writes content/prices/wine_details.csv (same wine/vintage/size keys).

Input: the shop-data folder (raw Shopify catalogues, *.jsonl.gz from harvest_shopify.py; plain *.jsonl {url,title,type,vendor,tags,text} also works)
       + sources/legacy_details.csv (facts kept from the previous build for shops that are not re-harvested).
Run:   python3 tools/prices/enrich_details.py <shop-data dir> [<score-pages dir>]
Place names come from shop tags first, then content/regions.yaml (+ the list below) matched in the name, then in the
description. Notes are generated from the facts found (not copied); `details_link` opens the shop page with the full text.
Scores are read from shop pages that quote them; `score_links` lists those pages."""
import pairings
import csv, json, os, re, sys, glob, unicodedata, statistics as S, collections as C
import yaml
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
P = os.path.join(ROOT, 'content/prices/')
def fold(s): return re.sub(r'[-\u2010-\u2015]', ' ', unicodedata.normalize('NFKD', s or '').encode('ascii', 'ignore').decode().lower())

# ---------- places ----------
regs = yaml.safe_load(open(os.path.join(ROOT, 'content/regions.yaml')))
byid = {r['id']: r for r in regs}
parent = {}
for r in regs:
    for s in r.get('sub') or []: parent.setdefault(s, r['id'])
def chain(rid):
    out = [rid]
    while out[-1] in parent and parent[out[-1]] not in out: out.append(parent[out[-1]])
    return out
PLACES = {}   # folded name -> (appellation, region, country)
for r in regs:
    if r['kind'] == 'country': continue
    ch = [byid[x] for x in chain(r['id']) if byid[x]['kind'] != 'country']
    top = ch[-1]['name']
    for nm in re.split(r'\s*(?:&|\(|\)|/)\s*', r['name']) + [r['name']]:
        nm = nm.strip()
        if len(nm) >= 4: PLACES.setdefault(fold(nm), (r['name'], top, r['country']))
EXTRA = {  # appellation: (region, country)
 'France': {'Burgundy': "Corton,Corton-Charlemagne,Montrachet,Batard-Montrachet,Chevalier-Montrachet,Clos de Vougeot,Echezeaux,Grands-Echezeaux,Richebourg,La Tache,Romanee-Conti,Romanee-Saint-Vivant,La Romanee,Musigny,Bonnes-Mares,Clos de la Roche,Clos Saint-Denis,Clos de Tart,Chambertin,Clos de Beze,Charmes-Chambertin,Mazis-Chambertin,Latricieres-Chambertin,Griotte-Chambertin,Chapelle-Chambertin,Ruchottes-Chambertin,Pouilly-Fuisse,Saint-Veran,Macon,Vire-Clesse,Bourgogne,Hautes-Cotes de Nuits,Hautes-Cotes de Beaune,Cote de Nuits-Villages,Irancy,Petit Chablis,Aligote",
            'Beaujolais': "Morgon,Fleurie,Moulin-a-Vent,Brouilly,Cote de Brouilly,Chiroubles,Julienas,Chenas,Regnie,Saint-Amour",
            'Rhone Valley': "Lirac,Tavel,Rasteau,Cairanne,Vinsobres,Ventoux,Luberon,Costieres de Nimes,Saint-Peray,Beaumes-de-Venise,Chateau-Grillet,Cotes du Rhone Villages",
            'Loire Valley': "Quincy,Reuilly,Menetou-Salon,Saumur-Champigny,Coteaux du Layon,Quarts de Chaume,Bonnezeaux,Jasnieres,Cheverny,Anjou,Pouilly-Fume,Sancerre",
            'Languedoc-Roussillon': "Pic Saint-Loup,Faugeres,Saint-Chinian,Minervois,Corbieres,Fitou,La Clape,Terrasses du Larzac,Limoux,Collioure,Banyuls,Maury,Cotes du Roussillon,Cotes Catalanes,Pays d'Oc",
            'Provence': "Bandol,Cassis,Bellet,Palette,Cotes de Provence,Coteaux d'Aix",
            'South West France': "Cahors,Madiran,Jurancon,Bergerac,Monbazillac,Gaillac,Irouleguy,Marcillac,Fronton",
            'Jura': "Arbois,Chateau-Chalon,Cotes du Jura,L'Etoile,Vin Jaune",
            'Bordeaux': "Listrac,Moulis,Lalande-de-Pomerol,Barsac,Sauternes,Cotes de Bordeaux,Bordeaux Superieur,Saint-Georges-Saint-Emilion,Montagne-Saint-Emilion,Lussac-Saint-Emilion,Cadillac",
            'Champagne': "Champagne,Coteaux Champenois", 'Alsace': "Alsace", 'Savoie': "Savoie,Bugey"},
 'Italy': {'Piedmont': "Langhe,Nebbiolo d'Alba,Barbera d'Alba,Dolcetto d'Alba,Gattinara,Ghemme,Boca,Lessona,Bramaterra,Carema,Roero,Moscato d'Asti,Ruche,Timorasso,Colli Tortonesi",
           'Lombardy': "Valtellina,Sforzato,Franciacorta,Lugana,Oltrepo Pavese", 'Veneto': "Soave,Valpolicella,Amarone,Ripasso,Recioto,Prosecco,Bardolino,Conegliano,Valdobbiadene",
           'Friuli': "Collio,Friuli Colli Orientali,Carso,Isonzo", 'Trentino-Alto Adige': "Alto Adige,Sudtirol,Trentino,Trento",
           'Emilia-Romagna': "Lambrusco", 'Umbria': "Montefalco,Sagrantino,Orvieto", 'Marche': "Verdicchio dei Castelli di Jesi,Rosso Conero,Matelica",
           'Abruzzo': "Montepulciano d'Abruzzo,Trebbiano d'Abruzzo,Cerasuolo d'Abruzzo", 'Campania': "Taurasi,Fiano di Avellino,Greco di Tufo,Irpinia,Falerno",
           'Basilicata': "Aglianico del Vulture", 'Puglia': "Primitivo di Manduria,Salice Salentino,Salento",
           'Sicily': "Etna,Cerasuolo di Vittoria,Marsala,Pantelleria,Vittoria", 'Sardinia': "Cannonau,Vermentino di Gallura",
           'Tuscany': "Rosso di Montalcino,Montalcino,Sant'Antimo,Morellino di Scansano,Toscana,Super Tuscan,Vin Santo,Montecucco,Rosso di Montepulciano,Chianti Rufina,Chianti Colli Senesi"},
 'Spain': {'Penedès': "Cava,Corpinnat", 'Jerez (Sherry)': "Sherry,Manzanilla,Fino,Amontillado,Oloroso,Palo Cortado,Sanlucar", 'Rioja': "Rioja Alavesa,Rioja Alta", 'Galicia': "Godello"},
 'Portugal': {'Douro': "Port,Porto,Tawny,Colheita", 'Madeira': "Madeira", 'Alentejo': "Alentejano"},
 'United States': {'California': "Sonoma County,Santa Barbara,Sta. Rita Hills,Santa Rita Hills,Santa Cruz Mountains,Paso Robles,Anderson Valley,Chalk Hill,Knights Valley,Spring Mountain,Diamond Mountain,Atlas Peak,Calistoga,St. Helena,Saint Helena,Yountville,Coombsville,Santa Lucia Highlands,Edna Valley,Arroyo Grande,Ballard Canyon,Happy Canyon,Santa Ynez,Sonoma,Napa,California,Monterey,Petaluma Gap,Fort Ross-Seaview,Green Valley,Carneros,El Dorado,Amador",
                   'Oregon': "Eola-Amity Hills,Dundee Hills,Chehalem Mountains,Ribbon Ridge,Yamhill-Carlton,McMinnville,Oregon", 'Washington': "Red Mountain,Yakima Valley,Horse Heaven Hills,Washington State", 'New York': "Finger Lakes,Long Island,North Fork"},
 'New Zealand': {'Canterbury': "Waipara", 'Wairarapa': "Wairarapa"}, 'South Africa': {'Walker Bay': "Hemel-en-Aarde"},
 'Georgia': {'Kakheti': "Kakheti,Kindzmarauli,Mukuzani,Tsinandali"}, 'Austria': {'Burgenland': "Burgenland"}, 'Germany': {'Mosel': "Saar,Ruwer"},
 'Hungary': {'Tokaj': "Tokaji,Aszu"}, 'Lebanon': {'Bekaa Valley': "Bekaa"},
 'Switzerland': {'Valais': "Valais,Wallis,Fendant,Sion,Fully,Chamoson,Salgesch,Visperterminen", 'Vaud': "Vaud,Lavaux,Dezaley,Calamin,Epesses,Chablais,Yvorne,Aigle,La Cote,Mont-sur-Rolle,Fechy,Chardonne,Villette,Saint-Saphorin",
                 'Neuchatel': "Neuchatel,Oeil de Perdrix", 'Geneva': "Geneve,Geneva", 'Ticino': "Ticino,Merlot del Ticino", 'Graubunden': "Graubunden,Bundner Herrschaft,Malans,Flasch,Jenins,Maienfeld"},
 'China': {'Ningxia': "Ningxia,Helan Mountain,Helan Shan", 'Yunnan': "Yunnan,Shangri-La,Ao Yun", 'Shandong': "Shandong,Penglai,Yantai", 'Xinjiang': "Xinjiang", 'Hebei': "Huailai"},
 'Japan': {'Yamanashi': "Yamanashi,Koshu Valley", 'Nagano': "Nagano", 'Hokkaido': "Hokkaido,Yoichi"},
 'Canada': {'British Columbia': "Okanagan,Similkameen,Naramata,Golden Mile Bench,British Columbia", 'Ontario': "Niagara,Niagara Peninsula,Prince Edward County,Beamsville Bench,Twenty Mile Bench,Lake Erie North Shore,Ontario", 'Nova Scotia': "Nova Scotia,Annapolis Valley,Tidal Bay", 'Quebec': "Quebec"},
 'Uruguay': {'Canelones': "Canelones", 'Maldonado': "Maldonado,Garzon", 'Montevideo': "Montevideo"},
 'Mexico': {'Baja California': "Valle de Guadalupe,Baja California,Ensenada", 'Coahuila': "Parras,Coahuila", 'Queretaro': "Queretaro"},
 'Brazil': {'Serra Gaucha': "Serra Gaucha,Vale dos Vinhedos,Campanha Gaucha", 'Santa Catarina': "Santa Catarina"},
 'Croatia': {'Istria': "Istria,Istra", 'Dalmatia': "Dalmatia,Peljesac,Dingac,Postup,Hvar,Korcula", 'Slavonia': "Slavonia,Kutjevo"},
 'Slovenia': {'Primorska': "Brda,Goriska Brda,Vipava,Kras,Primorska", 'Podravje': "Stajerska,Styria Slovenia,Podravje,Ptuj"},
 'Romania': {'Dealu Mare': "Dealu Mare", 'Dragasani': "Dragasani", 'Moldova region': "Cotnari", 'Dobrogea': "Dobrogea,Murfatlar"},
 'Bulgaria': {'Thracian Valley': "Thracian Valley,Thracian Lowlands", 'Struma Valley': "Melnik,Struma Valley"},
 'Moldova': {'Codru': "Codru", 'Stefan Voda': "Stefan Voda,Purcari", 'Valul lui Traian': "Valul lui Traian"},
 'Cyprus': {'Commandaria': "Commandaria"}, 'Armenia': {'Vayots Dzor': "Vayots Dzor,Areni"},
 'Israel': {'Galilee': "Galilee,Upper Galilee", 'Golan Heights': "Golan Heights,Golan", 'Judean Hills': "Judean Hills"},
 'Turkey': {'Anatolia': "Anatolia,Cappadocia", 'Thrace': "Turkish Thrace"},
 'England': {'England': "English Sparkling,English Wine"}, 'Wales': {'Wales': "Welsh Wine"},
}
for country, regd in EXTRA.items():
    for region, names in regd.items():
        for nm in names.split(','):
            PLACES.setdefault(fold(nm), (nm, region, country))
COUNTRIES = {fold(c): c for c in "France,Italy,Spain,Portugal,Germany,Austria,Hungary,Greece,United States,Chile,Argentina,Australia,New Zealand,South Africa,Lebanon,Georgia,Slovenia,Croatia,Switzerland,England,Canada,Uruguay,Brazil,Mexico,Israel,Japan,China,Armenia,Moldova,Romania,Bulgaria,Cyprus,Turkey,Czech Republic,Slovakia,Serbia,Macedonia,Wales,Luxembourg,Morocco,Peru,Bolivia,India".split(',')}
COUNTRIES.update({'usa': 'United States', 'us': 'United States', 'united states of america': 'United States', 'america': 'United States', 'uk': 'England', 'united kingdom': 'England', 'nz': 'New Zealand', 'rsa': 'South Africa'})
PLACE_RX = re.compile(r'\b(' + '|'.join(sorted(map(re.escape, PLACES), key=len, reverse=True)) + r')\b')

# ---------- grapes ----------
gr = yaml.safe_load(open(os.path.join(ROOT, 'content/grapes.yaml')))
GRAPES, BERRY = {}, {}
for g in gr:
    for nm in [g['name']] + list(g.get('aka') or []) + re.split(r'\s*&\s*', g['name']):
        if len(nm) >= 4: GRAPES[fold(nm)] = g['name']
    BERRY[g['name']] = (g.get('berry') or '')
for a, b in {'Garnacha Blanca':'Grenache Blanc','Grenache Blanc':'Grenache Blanc','Garnatxa Blanca':'Grenache Blanc','Pinot Noir Precoce':'Pinot Noir','Shiraz':'Syrah','Garnacha':'Grenache','Monastrell':'Mourvèdre','Mataro':'Mourvèdre','Primitivo':'Zinfandel','Pinot Gris':'Pinot Grigio','Grauburgunder':'Pinot Grigio','Spatburgunder':'Pinot Noir','Pinot Nero':'Pinot Noir','Weissburgunder':'Pinot Blanc','Pinot Bianco':'Pinot Blanc','Alvarinho':'Albariño','Tinta Roriz':'Tempranillo','Tinto Fino':'Tempranillo','Kekfrankos':'Blaufränkisch','Lemberger':'Blaufränkisch','Pinot Meunier':'Meunier','Cinsaut':'Cinsault','Carignane':'Carignan','Carinena':'Carignan','Samso':'Carignan','Semillon':'Sémillon','Moscato':'Muscat','Moscatel':'Muscat','Muskateller':'Muscat','Sylvaner':'Silvaner','Prugnolo Gentile':'Sangiovese','Morellino':'Sangiovese','Spanna':'Nebbiolo','Chiavennasca':'Nebbiolo','Cot':'Malbec','Steen':'Chenin Blanc','Ugni Blanc':'Trebbiano','Viura':'Macabeo','Cabernet':'Cabernet Sauvignon'}.items():
    GRAPES.setdefault(fold(a), b)
for nm in "Trousseau,Poulsard,Savagnin,Aligote,Chasselas,Godello,Hondarrabi Zuri,Saperavi,Rkatsiteli,Frappato,Nerello Mascalese,Carricante,Lagrein,Schiava,Teroldego,Refosco,Ribolla Gialla,Friulano,Arneis,Freisa,Grignolino,Ruche,Pelaverga,Timorasso,Sagrantino,Pecorino,Passerina,Falanghina,Piedirosso,Bobal,Graciano,Verdelho,Sercial,Malvasia,Petite Sirah,Petit Manseng,Gros Manseng,Negrette,Mauzac,Colombard,Picpoul,Clairette,Rolle,Counoise,Grolleau,Pineau d'Aunis,Romorantin,Welschriesling,Rotgipfler,Zierfandler,St. Laurent,Harslevelu,Kadarka,Moschofilero,Malagousia,Roditis,Mavrodaphne,Limniona,Vidiano,Loureiro,Arinto,Encruzado,Touriga Franca,Castelao,Alicante Bouschet,Valdiguie,Sauvignon Gris,Kerner,Muller-Thurgau,Scheurebe,Bacchus,Carmenere,Listan Negro,Mazuelo,Cannonau,Nero di Troia,Uva di Troia,Susumaniello,Ciliegiolo,Canaiolo,Colorino,Vernaccia,Ansonica,Grillo,Catarratto,Inzolia,Zibibbo".split(','):
    GRAPES.setdefault(fold(nm), nm)
GRAPE_RX = re.compile(r'\b(' + '|'.join(sorted(map(re.escape, GRAPES), key=len, reverse=True)) + r')\b')

# ---------- aromas ----------
ar = yaml.safe_load(open(os.path.join(ROOT, 'content/aromas.yaml')))
AROMA = {fold(it): it for t in ar for c in t['categories'] for it in c['items']}
VOCAB = {it for t in ar for c in t['categories'] for it in c['items']}   # the app's aroma wheel: the only words pairings.py may add
for a, b in {'cassis':'Blackcurrant','black currant':'Blackcurrant','red currant':'Redcurrant','cherries':'Cherry','cherry':'Cherry','morello cherry':'Black cherry','sour cherry':'Red cherry','plum':'Plum','plums':'Plum','citrus':'Citrus','orange':'Orange peel','tangerine':'Orange peel','blood orange':'Blood orange','cocoa':'Chocolate','dark chocolate':'Chocolate','espresso':'Coffee','mocha':'Coffee','graphite':'Graphite','pencil lead':'Graphite','pencil shavings':'Graphite','iodine':'Saline','sea spray':'Saline','salinity':'Saline','salty':'Saline','oyster shell':'Saline','tar':'Tar','rose petal':'Rose','rose petals':'Rose','violets':'Violet','herbs':'Dried herbs','sage':'Sage','rosemary':'Rosemary','bay leaf':'Bay leaf','tea':'Tea','black tea':'Tea','olive':'Olive','olives':'Olive','iron':'Iron','ginger':'Ginger','cinnamon':'Cinnamon','anise':'Anise','star anise':'Anise','menthol':'Mint','pine':'Pine','beeswax':'Beeswax','lanolin':'Wet wool','honeyed':'Honey','licorice':'Liquorice','pepper':'Black pepper','peppery':'Black pepper','tobacco leaf':'Tobacco','cigar box':'Cedar','cedarwood':'Cedar','toasty':'Toast','smoky':'Smoke','nutty':'Hazelnut','almonds':'Almond','brioche':'Brioche','lemon curd':'Lemon','lemons':'Lemon','limes':'Lime','apples':'Green apple','apple':'Green apple','pears':'Pear','peaches':'Peach','apricots':'Apricot','raspberries':'Raspberry','strawberries':'Strawberry','blackberries':'Blackberry','blueberries':'Blueberry','figs':'Fig','minerality':'Wet stones','mineral':'Wet stones','flinty':'Flint','gunflint':'Flint','earthy':'Earth','mushrooms':'Mushroom','truffles':'Truffle','leathery':'Leather','gamey':'Game','game':'Game','violet':'Violet','jasmine':'Jasmine','white flowers':'Blossom','floral':'Blossom','elderflower':'Elderflower','grapefruit':'Grapefruit','pineapple':'Pineapple','passionfruit':'Passion fruit','lychees':'Lychee','marmalade':'Marmalade','caramel':'Caramel','toffee':'Toffee','walnuts':'Walnut','hazelnuts':'Hazelnut','vanilla':'Vanilla','spice':'Sweet spice','spices':'Sweet spice','baking spice':'Sweet spice','clove':'Cloves','dried fruit':'Dried fruit','raisins':'Raisin','petrol':'Petrol','kerosene':'Petrol','smoke':'Smoke','forest floor':'Forest floor','underbrush':'Forest floor','sous bois':'Forest floor','garrigue':'Garrigue','thyme':'Thyme','lavender':'Lavender','honeysuckle':'Honeysuckle'}.items():
    AROMA.setdefault(fold(a), b)
AROMA_RX = re.compile(r'\b(' + '|'.join(sorted(map(re.escape, AROMA), key=len, reverse=True)) + r')\b')
STYLE = [('full-bodied', r'full[- ]bodied|full body|powerful|opulent'), ('medium-bodied', r'medium[- ]bodied'), ('light-bodied', r'light[- ]bodied|light and fresh|delicate'),
         ('dry', r'\bbone[- ]dry|\bdry\b'), ('off-dry', r'off[- ]dry|feinherb|halbtrocken'), ('sweet', r'\bsweet wine|lusciously sweet|dessert wine|botrytis|late harvest|ice ?wine'),
         ('firm tannins', r'firm tannins|grippy|tannic'), ('silky tannins', r'silky|supple tannins|fine[- ]grained tannins|velvety'), ('high acidity', r'high acidity|bright acidity|racy|vibrant acidity|crisp'),
         ('oaked', r'new oak|oak[- ]aged|barrique|aged in oak|french oak'), ('unoaked', r'unoaked|no oak|stainless steel'), ('long finish', r'long finish|lingering finish|persistent finish'),
         ('organic/biodynamic', r'organic|biodynamic'), ('natural', r'natural wine|low[- ]intervention|no added sulfites|zero sulfur'), ('age-worthy', r'age[- ]?worthy|will age|cellar(?:ing)? potential|reward (?:cellaring|patience)')]

# ---------- scores ----------
CRIT = [('Wine Advocate', r"wine advocate|robert parker|parker's|\bparker\b"), ('Wine Spectator', r'wine spectator'), ('James Suckling', r'james suckling|suckling'),
        ('Vinous', r'vinous|antonio galloni|galloni|stephen tanzer|tanzer'), ('Jeb Dunnuck', r'jeb dunnuck|dunnuck'), ('Decanter', r'decanter'), ('Wine Enthusiast', r'wine enthusiast'),
        ('Burghound', r'burghound|allen meadows'), ('Jancis Robinson', r'jancis robinson|jancis'), ('Tim Atkin', r'tim atkin'), ('Wine & Spirits', r'wine (?:&|and) spirits magazine'),
        ('Falstaff', r'falstaff'), ('James Halliday', r'halliday'), ('Neal Martin', r'neal martin'), ('Jane Anson', r'jane anson'), ('Lisa Perrotti-Brown', r'perrotti[- ]brown'),
        ('William Kelley', r'william kelley'), ('Bob Campbell', r'bob campbell'), ('Raymond Chan', r'raymond chan'), ('Wine Align', r'winealign'), ('Gilbert & Gaillard', r'gilbert (?:&|et) gaillard'),
        ('Andreas Larsson', r'andreas larsson'), ('Jasper Morris', r'jasper morris'), ('Wine Independent', r'the wine independent'), ('Owen Bargreen', r'owen bargreen')]
ABBR = {'RP':'Wine Advocate','WA':'Wine Advocate','TWA':'Wine Advocate','WS':'Wine Spectator','JS':'James Suckling','VM':'Vinous','AG':'Vinous','JD':'Jeb Dunnuck','WE':'Wine Enthusiast',
        'BH':'Burghound','JR':'Jancis Robinson','TA':'Tim Atkin','NM':'Neal Martin','JA':'Jane Anson','LPB':'Lisa Perrotti-Brown','JH':'James Halliday','DEC':'Decanter','DE':'Decanter','W&S':'Wine & Spirits','FAL':'Falstaff'}
NUM = r'(\d{2,3}(?:\.\d)?)(?:\s*[-–]\s*(\d{2,3}))?\s*\+?(?!\d)'
RX_A = [(n, re.compile(r'(?:' + p + r")(?:'s)?[^0-9.]{0,40}?" + NUM + r'\s*(?:points?|pts?|/100|/20|\b)', re.I)) for n, p in CRIT]
RX_B = [(n, re.compile(NUM + r'\s*(?:points?|pts?|/100|/20)[^0-9.]{0,25}?(?:' + p + ')', re.I)) for n, p in CRIT]
AB = '|'.join(sorted(map(re.escape, ABBR), key=len, reverse=True))
RX_C = re.compile(r'(?<![A-Za-z])(' + AB + r')\s*[:\-]?\s*' + NUM, re.I)
RX_D = re.compile(r'(?<![\d.])' + NUM + r'\s*(?:pts?|points?)?\s*[(\[]?(' + AB + r')(?![A-Za-z])', re.I)
def score_ok(c, v, hi):
    s = (v + hi) / 2 if hi and hi > v else v
    if c == 'Jancis Robinson' and 12 <= s <= 20: return s, '/20'
    if 80 <= s <= 100: return s, ''
    return None, None
def scores_in(text):
    found = {}
    for n, rx in RX_A + RX_B:
        for m in rx.finditer(text):
            s, sc = score_ok(n, float(m.group(1)), float(m.group(2)) if m.group(2) else None)
            if s: found.setdefault(n, (s, sc))
    for m in RX_C.finditer(text):
        n = ABBR[m.group(1).upper()]; s, sc = score_ok(n, float(m.group(2)), float(m.group(3)) if m.group(3) else None)
        if s and m.group(1).isupper(): found.setdefault(n, (s, sc))
    for m in RX_D.finditer(text):
        n = ABBR[m.group(3).upper()]; s, sc = score_ok(n, float(m.group(1)), float(m.group(2)) if m.group(2) else None)
        if s and m.group(3).isupper(): found.setdefault(n, (s, sc))
    return found

# ---------- tags ----------
def tag_value(tags, keys):
    for t in tags:
        m = re.match(r'^\s*(?:wine\s+)?(' + keys + r')\s*[_:|>]\s*(.+?)\s*$', t, re.I) or re.match(r'^\s*(.+?)_(' + keys + r')\s*$', t, re.I)
        if m:
            v = m.group(2) if m.re.pattern.startswith('^\\s*(?:wine') else m.group(1)
            if v and not re.search(r'undefined|other|n/a', v, re.I): return v.strip()
    return None
COLORS = [('Sparkling', r'sparkling|champagne|cr[eé]mant|cava|prosecco|pet[- ]?nat|franciacorta|spumante|sekt|\bbrut\b|blanc de blancs|blanc de noirs|frizzante|lambrusco'),
          ('Fortified', r'\bport\b|porto|sherry|madeira|marsala|fortified|manzanilla|\bfino\b|oloroso|amontillado|palo cortado|banyuls|\bmaury\b|tawny|vin doux naturel'),
          ('Sweet', r'sauternes|barsac|tokaji|aszu|\bsweet\b|dessert|late harvest|ice ?wine|eiswein|beerenauslese|\bTBA\b|vin santo|recioto|passito|moscato d.asti|vendange tardive'),
          ('Rosé', r'\bros[eé]\b|rosado|rosato|cerasuolo|\bblush\b|\btavel\b'), ('Orange', r'\borange wine|skin[- ]contact|amber wine|\bramato\b'),
          ('White', r'\bwhite\b|\bblanc\b|bianco|blanco|weiss|branco'), ('Red', r'\bred\b|\brouge\b|rosso|tinto|\brot\b')]
def color_of(blob, grapes):
    for c, rx in COLORS:
        if re.search(rx, blob, re.I): return c
    for g in grapes:
        b = BERRY.get(g, '').lower()
        if 'black' in b or 'red' in b or 'dark' in b: return 'Red'
        if 'green' in b or 'white' in b or 'gold' in b or 'yellow' in b: return 'White'
    return ''

GRAPE_INFO = {g['name']: g for g in gr}
MONO = [(r'barolo|barbaresco|langhe nebbiolo|nebbiolo d.alba|gattinara|ghemme|valtellina|roero', None, 'Nebbiolo'), (r'brunello|rosso di montalcino|chianti|vino nobile|morellino', None, 'Sangiovese'),
        (r'chablis|meursault|puligny|chassagne|montrachet|corton-charlemagne|pouilly-fuisse|saint-veran|macon', None, 'Chardonnay'),
        (r'sancerre|pouilly-fume|menetou|quincy|reuilly|marlborough', 'White', 'Sauvignon Blanc'), (r'vouvray|savennieres|montlouis|coteaux du layon|jasnieres', None, 'Chenin Blanc'),
        (r'muscadet', None, 'Melon de Bourgogne'), (r'morgon|fleurie|moulin-a-vent|brouilly|chiroubles|julienas|chenas|regnie|saint-amour|beaujolais', 'Red', 'Gamay'),
        (r'cote-rotie|hermitage|cornas|saint-joseph|crozes', 'Red', 'Syrah'), (r'condrieu|chateau-grillet', None, 'Viognier'), (r'rioja|ribera del duero|toro', 'Red', 'Tempranillo'),
        (r'rias baixas', None, 'Albariño'), (r'mosel|rheingau|nahe|wachau|clare valley|eden valley', 'White', 'Riesling'), (r'amarone|valpolicella|ripasso|bardolino', None, 'Corvina'),
        (r'soave', None, 'Garganega'), (r'prosecco|conegliano|valdobbiadene', None, 'Glera'), (r'gavi', None, 'Cortese'), (r'taurasi|aglianico', None, 'Aglianico'),
        (r'cahors', None, 'Malbec'), (r'madiran', None, 'Tannat'), (r'tokaj', None, 'Furmint'), (r'santorini', None, 'Assyrtiko'), (r'naoussa|amyndeo', None, 'Xinomavro'), (r'nemea', None, 'Agiorgitiko'),
        (r'burgundy|bourgogne|cote de nuits|cote de beaune|gevrey|vosne|chambolle|nuits-saint-georges|pommard|volnay|morey|vougeot|echezeaux|chambertin|musigny|richebourg|romanee|beaune|savigny|santenay|marsannay|fixin|monthelie|aloxe|ladoix|pernand|mercurey|givry|rully|willamette|central otago|martinborough|sonoma coast|russian river|carneros|santa rita', 'Red', 'Pinot Noir'),
        (r'burgundy|bourgogne|cote de beaune|saint-aubin|rully|montagny|mercurey|willamette|sonoma coast|russian river|carneros', 'White', 'Chardonnay')]
def mono_grape(place, color):
    p = fold(place)
    if not p: return ''
    for rx, col, g in MONO:
        if re.search(rx, p) and (col is None or col == color): return g
    return ''
GR = r'(' + '|'.join(sorted(map(re.escape, GRAPES), key=len, reverse=True)) + r')'
BL_A = re.compile(r'(\d{1,3}(?:[.,]\d)?)\s*%\s*(?:of\s+)?' + GR + r'\b')
BL_B = re.compile(r'\b' + GR + r'\s*[:(]?\s*(\d{1,3}(?:[.,]\d)?)\s*%')
def blend_in(t):
    """[(grape, percent)] from text such as '60% Merlot, 40% Cabernet Franc' or 'Merlot 80%'. Empty if it doesn't add up."""
    for rx, gi, pi in ((BL_A, 2, 1), (BL_B, 1, 2)):
        found = []
        for m in rx.finditer(t):
            g = GRAPES[m.group(gi)]; v = float(m.group(pi).replace(',', '.'))
            if 0 < v <= 100 and g not in [x[0] for x in found]: found.append((g, v))
        tot = sum(v for _, v in found)
        if found and (90 <= tot <= 101 or (len(found) == 1 and found[0][1] == 100)): return sorted(found, key=lambda x: -x[1])
    return []
# place names that are also ordinary words in a shop description ('notes of cassis' is not the Provence appellation)
AMBIGUOUS_IN_TEXT = {'cassis', 'graves', 'port', 'toro', 'bellet', 'tavel', 'lirac', 'rully', 'mercurey', 'sherry'}
WHITE_NAME = re.compile(r"\b(blanc|bianco|blanco|branco|white|weiss|weisswein)\b")
RED_NAME = re.compile(r"\b(blanc de noirs?|rouge|rosso|tinto|red|rose|rosado|rosato|cheval blanc|mas blanc|white (?:zinfandel|merlot|grenache|pinot noir|shiraz))\b")
def place_from(text, description=False):
    for m in PLACE_RX.finditer(fold(text)):
        if description and m.group(1) in AMBIGUOUS_IN_TEXT:
            continue
        return PLACES[m.group(1)]
    return None
SHOP_COUNTRY = {'www.chapeldown.com': 'England', 'lymebaywinery.co.uk': 'England', 'www.ridgeview.co.uk': 'England', 'www.grapebritannia.co.uk': 'England'}
def analyse(name, d):
    """Facts from one shop product (d may be None: name only)."""
    host = re.sub(r'^https?://([^/]+)/.*$', r'\1', d['url']) if d and d.get('url') else ''
    tags = d['tags'] if d else []
    text = d['text'] if d else ''
    out = {}
    tc = tag_value(tags, 'country') or None
    if not tc:
        for t in tags + ([d['type']] if d else []):
            for part in re.split(r'[-/|,]', t):
                if fold(part.strip()) in COUNTRIES: tc = COUNTRIES[fold(part.strip())]; break
            if tc: break
    if tc: out['country'] = COUNTRIES.get(fold(tc), tc.title() if tc.islower() else tc)
    if host in SHOP_COUNTRY and 'country' not in out: out['country'] = SHOP_COUNTRY[host]
    treg = tag_value(tags, 'region')
    tapp = tag_value(tags, 'appellation|subregion|sub[- ]region|origin|aoc|doc|ava')
    hit = place_from(name) or (place_from(' '.join([tapp or '', treg or ''] + tags)) if tags else None) or place_from(text[:400], description=True)
    if hit:
        out['appellation'], out['region'], c = hit
        if 'country' not in out: out['country'] = c
        elif out['country'] != c and not place_from(name): out.pop('appellation'); out.pop('region')
    if treg and 'region' not in out: out['region'] = treg
    if tapp and 'appellation' not in out: out['appellation'] = tapp
    gs = []
    for t in tags:
        m = re.match(r'^\s*(?:grape(?: variety)?|varietal|variety|grapes?|cepage|rebsorte|vitigno)\s*[_:|>]\s*(.+)$', t, re.I) or re.match(r'^(.+)_grape$', t, re.I)
        if m:
            g = GRAPES.get(fold(m.group(1).strip()), m.group(1).strip().title())
            if g not in gs: gs.append(g)
    for m in GRAPE_RX.finditer(fold(name + ' ' + ' '.join(tags))):
        g = GRAPES[m.group(1)]
        if g not in gs: gs.append(g)
    if not gs:
        for m in GRAPE_RX.finditer(fold(text[:600])):
            g = GRAPES[m.group(1)]
            if g not in gs: gs.append(g)
            if len(gs) >= 3: break
    out['grapes'] = gs[:4]
    out['blend'] = blend_in(fold(text + ' ' + name))
    tcol = None
    for t in tags + ([d['type']] if d else []):
        for c, rx in COLORS:
            if re.search(r'^(?:type[_:| ]*)?' + rx + r'(?:[ _]wine)?$', t.strip(), re.I) or (re.search(r'(?:^|[-_ ])(' + c + r')(?:[-_ ]|$)', t, re.I) and (c != 'Orange' or re.search(r'wine|type', t, re.I))): tcol = c; break
        if tcol: break
    out['color'] = tcol or color_of(name + ' ' + ' '.join(tags), gs) or color_of(text[:300], gs)
    ft = fold(text)
    aromas = []
    for m in AROMA_RX.finditer(ft):
        a = AROMA[m.group(1)]
        if a not in aromas: aromas.append(a)
    out['aromas'] = aromas[:8]
    out['style'] = [s for s, rx in STYLE if re.search(rx, ft, re.I)][:5]
    out['scores'] = scores_in(text + ' | ' + ' | '.join(tags)) if d else {}
    return out

def main():
    ddir = sys.argv[1]
    DET = {}
    import gzip
    for f in glob.glob(os.path.join(ddir, '*.jsonl')) + glob.glob(os.path.join(ddir, '*.jsonl.gz')):
        for line in (gzip.open(f, 'rt', encoding='utf-8') if f.endswith('.gz') else open(f, encoding='utf-8')):
            try: p = json.loads(line)
            except Exception: continue
            DET[p['url']] = {'url': p['url'], 'title': p.get('title', ''), 'type': p.get('type', ''), 'vendor': p.get('vendor', ''), 'tags': p.get('tags') or [], 'text': p.get('text', '')}
    print('shop products with details', len(DET))
    # facts kept from the previous build for shops that are not re-harvested (supermarkets, English wineries): sources/legacy_details.csv
    LEG, SCO = {}, {}
    lp = P + 'sources/legacy_details.csv'
    if os.path.exists(lp):
        for r in csv.DictReader(open(lp, encoding='utf-8')):
            sc = {}
            for part in (r['scores'] or '').split(' ; '):
                m = re.match(r'(.+?): ([\d.]+)(/20)?$', part.strip())
                if m: sc[m.group(1)] = (float(m.group(2)), m.group(3) or '')
            bl = [(m.group(1), float(m.group(2))) for m in re.finditer(r'([^,%]+?)\s+([\d.]+)%', r['grape_blend'] or '')]
            if r.get('scores_only') == 'yes':
                if sc: SCO[r['url']] = sc
                continue
            LEG[r['url']] = {'country': r['country'], 'region': r['region'], 'appellation': r['appellation'], 'color': r['color'],
                             'grapes': [g.strip() for g in r['grapes'].split(',') if g.strip()],
                             'aromas': [a.strip() for a in r['aromas'].split(',') if a.strip()] if r['aromas_source'].startswith('shop') else [],
                             'style': [], 'scores': sc, 'blend': [(g.strip(), v) for g, v in bl] if r['blend_source'].startswith('shop') else []}
        print('legacy facts', len(LEG), 'pages with kept scores', len(SCO))
    PAGE = {}   # url -> {critic: (score, scale)} read from product pages (optional 2nd argument: folder of JSONL)
    NORM = {'antonio galloni': 'Vinous', 'vinous media': 'Vinous', 'vinous': 'Vinous', 'robert parker': 'Wine Advocate', "robert parker's wine advocate": 'Wine Advocate',
            'the wine advocate': 'Wine Advocate', 'wine advocate': 'Wine Advocate', 'parker': 'Wine Advocate', 'jancis robinson': 'Jancis Robinson', 'jancisrobinson.com': 'Jancis Robinson',
            'allen meadows': 'Burghound', 'burghound': 'Burghound', 'stephen tanzer': 'Vinous', 'international wine cellars': 'Vinous', "kerin o'keefe": "Kerin O'Keefe", 'james suckling': 'James Suckling', 'wine spectator': 'Wine Spectator',
            'jeb dunnuck': 'Jeb Dunnuck', 'decanter': 'Decanter', 'wine enthusiast': 'Wine Enthusiast', 'neal martin': 'Neal Martin', 'jane anson': 'Jane Anson',
            'the wine independent': 'Wine Independent', 'lisa perrotti-brown': 'Lisa Perrotti-Brown', 'william kelley': 'William Kelley', 'tim atkin': 'Tim Atkin',
            'jasper morris': 'Jasper Morris', 'falstaff': 'Falstaff', 'james halliday': 'James Halliday', 'wine & spirits': 'Wine & Spirits'}
    if len(sys.argv) > 2:
        # product pages fetched by fetch_score_pages.py (score-pages branch): short snippets around critic names
        AWARD = re.compile(r'medal|award|trophy|competition|concours|mundus|challenge|world wine|wine show|\bgold\b|\bsilver\b|\bbronze\b', re.I)
        for f in glob.glob(os.path.join(sys.argv[2], '*.pages.jsonl.gz')):
            import gzip
            pages = [json.loads(l) for l in gzip.open(f, 'rt', encoding='utf-8')]
            CRITW = re.compile(r'wine advocate|parker|spectator|suckling|vinous|galloni|dunnuck|decanter|enthusiast|burghound|jancis|robinson|atkin|halliday|falstaff|neal martin|anson|\b(?:WA|RP|WS|JS|VM|JD|WE|JR|BH|AG|NM|JA)\b', re.I)
            def core(x):                               # the words right around the critic's name
                m = CRITW.search(x)
                return x[max(0, m.start() - 50):m.end() + 50] if m else x
            seen = C.Counter(c for pg in pages for c in {core(x) for x in pg.get('snippets') or []})
            limit = max(3, len(pages) // 50)          # text on many pages of a shop is its menu or footer, not this wine
            for pg in pages:
                parts = []
                for x in pg.get('snippets') or []:
                    if seen[core(x)] > limit: continue
                    # keep only the part of a snippet that is not an award line
                    parts += [y for y in re.split(r'(?<=[.!|])\s+', x) if not AWARD.search(y)]
                found = scores_in(' | '.join(parts)) if parts else {}
                if found: PAGE[pg['url']] = found
        print('product pages with scores', len(PAGE))
        for f in glob.glob(os.path.join(sys.argv[2], '*.jsonl')):
            for line in open(f):
                try: p = json.loads(line)
                except Exception: continue
                d = {}
                for crit, val in p.get('scores') or []:
                    m = re.match(r'([\d.]+)(?:\s*-\s*([\d.]+))?(/20)?', str(val))
                    if not m: continue
                    v = float(m.group(1)); hi = float(m.group(2)) if m.group(2) else None
                    v = (v + hi) / 2 if hi and hi > v else v
                    name = NORM.get(fold(crit).strip(), crit.strip())
                    if m.group(3) or (name == 'Jancis Robinson' and v <= 20): d.setdefault(name, (v, '/20'))
                    elif 80 <= v <= 100: d.setdefault(name, (v, ''))
                if d: PAGE[p['url']] = d
        print('product pages with scores', len(PAGE))
    cols = ['wine','producer','vintage','size_ml','color','country','region','appellation','grapes','grape_blend','blend_source','aromas','aromas_source','food','avg_score','scores','score_links','details_link','score_sources']
    w = csv.DictWriter(open(P + 'wine_details.csv', 'w', newline=''), fieldnames=cols, extrasaction='ignore')
    w.writeheader(); stats = C.Counter(); ROWS = []
    for r in csv.DictReader(open(P + 'wine_prices.csv')):
        urls = [u.split(': ', 1)[1] for u in r['links'].split(' ; ') if ': ' in u]
        facts = [(u, analyse(r['wine'], DET.get(u))) for u in urls if u in DET] + [(u, dict(LEG[u])) for u in urls if u in LEG and u not in DET]
        for u, f in facts:          # critics' scores kept from the previous build
            for k, v in SCO.get(u, {}).items(): f['scores'].setdefault(k, v)
        for u in urls:
            if u in SCO and not any(uu == u for uu, _ in facts):
                facts.append((u, {'scores': dict(SCO[u]), 'grapes': [], 'aromas': [], 'style': [], 'blend': []}))
        if not facts: facts = [(None, analyse(r['wine'], None))]
        elif not any(u in DET for u, _ in facts): facts.append((None, analyse(r['wine'], None)))
        for u in urls:
            if u in PAGE:
                hitf = next((f for uu, f in facts if uu == u), None)
                if hitf is None: hitf = analyse(r['wine'], DET.get(u)); facts.append((u, hitf))
                for k, v in PAGE[u].items(): hitf['scores'].setdefault(k, v)
        def vote(k):
            c = C.Counter(f[k] for _, f in facts if f.get(k))
            return c.most_common(1)[0][0] if c else ''
        country, region, app, color = vote('country'), vote('region'), vote('appellation'), vote('color')
        if app and region and fold(app) == fold(region): app = ''
        grapes = []; aromas = C.Counter(); style = []
        for _, f in facts:
            for g in f['grapes']:
                if g not in grapes: grapes.append(g)
            for i, a in enumerate(f['aromas']): aromas[a] += 10 - i
            for s in f['style']:
                if s not in style: style.append(s)
        arl = [a for a, _ in aromas.most_common(6)]
        blend = next((f['blend'] for _, f in facts if f.get('blend')), [])
        crit = C.defaultdict(list); links = []; src = {}
        for u, f in facts:
            for n, (s, sc) in f['scores'].items():
                crit[(n, sc)].append(s)
                if u and u not in links: links.append(u)
                if u: src.setdefault((n, sc), u)        # the page that quotes this critic's score
        sc_list = [(n, sc, S.mean(v)) for (n, sc), v in crit.items()]
        hundred = [s for n, sc, s in sc_list if not sc]
        avg = f'{S.mean(hundred):.1f}' if hundred else ''
        bits = []
        kind = (color + ' wine') if color and color not in ('Sparkling', 'Fortified') else (color.lower() + ' wine' if color else 'Wine')
        kind = kind[0].upper() + kind[1:]
        where = ', '.join(x for x in [app or region, country] if x)
        bits.append(kind + (f' from {where}' if where else '') + '.')
        if grapes: bits.append('Grapes: ' + ', '.join(grapes) + '.')
        if style: bits.append('Style: ' + ', '.join(style) + '.')
        if arl: bits.append('Aromas: ' + ', '.join(a.lower() for a in arl) + '.')
        if avg: bits.append(f'Critics: {avg}/100 on average from {len(hundred)} score' + ('s' if len(hundred) > 1 else '') + '.')
        detail = next((u for u in urls if u in DET and len(DET[u]['text']) > 80), (urls[0] if urls else r.get('cheapest_link', '')))
        ROWS.append({'_crit': {(n, sc): s for n, sc, s in sc_list}, '_links': links, '_src': src, '_bits': bits, '_style': list(style), 'wine': r['wine'], 'producer': r['producer'], 'vintage': r['vintage'], 'size_ml': r['size_ml'], 'color': color, 'country': country,
                    'region': region, 'appellation': app, 'grapes': ', '.join(grapes), 'aromas': ', '.join(arl), 'notes': ' '.join(bits), 'avg_score': avg,
                    'details_link': detail, 'grape_blend': ', '.join(f'{g} {v:g}%' for g, v in blend), 'blend_source': 'shop description' if blend else ''})
    def wkey(row):
        n = re.sub(r'\b(magnum|double magnum|jeroboam|imperial|half bottle|\d+(?:\.\d+)?\s*(?:ml|cl|l|ltr|litre))\b', ' ', fold(row['wine']))
        return (' '.join(sorted(set(re.findall(r'[a-z0-9]+', n)))), row['vintage'])
    share = {}
    for row in ROWS:
        if row['_crit'] and row['vintage']:
            k = wkey(row); cur = share.setdefault(k, ({}, [], {}))
            for key, v in row['_crit'].items(): cur[0].setdefault(key, v)
            for key, v in row['_src'].items(): cur[2].setdefault(key, v)
            for u in row['_links']:
                if u not in cur[1]: cur[1].append(u)
    # same wine, other vintages/sizes: share facts that do not depend on the vintage
    same = {}
    for row in ROWS:
        k = wkey(dict(row, vintage=''))[0]
        cur = same.setdefault(k, {})
        for f in ('country', 'region', 'appellation', 'grapes', 'color', 'aromas'):
            if row[f] and f not in cur: cur[f] = row[f]
    blends = {}
    for row in ROWS:
        if row['grape_blend']: blends.setdefault(wkey(row), row['grape_blend'])
    for row in ROWS:
        row['aromas_source'] = 'shop description' if row['aromas'] else ''
        if not row['grape_blend'] and blends.get(wkey(row)): row['grape_blend'] = blends[wkey(row)]; row['blend_source'] = 'shop description (other size)'
        cur = same.get(wkey(dict(row, vintage=''))[0], {})
        for f in ('country', 'region', 'appellation', 'grapes', 'color'):
            if not row[f] and cur.get(f): row[f] = cur[f]
        if not row['aromas'] and cur.get('aromas'): row['aromas'] = cur['aromas']; row['aromas_source'] = 'shop description (other vintage)'
        if not row['grapes']:
            g = mono_grape(row['appellation'] or row['region'], row['color'])
            if g: row['grapes'] = g
        def is_red(g): b = BERRY.get(g, '').lower(); return 'black' in b or 'red' in b or 'dark' in b
        # the name says white ('Chateau Pape Clement Blanc') but the facts came from the estate's red: trust the name
        if WHITE_NAME.search(fold(row['wine'])) and not RED_NAME.search(fold(row['wine'])) and row['color'] in ('Red', 'Rosé'):
            row['color'] = 'White'
            keep = [g.strip() for g in row['grapes'].split(',') if g.strip() and not is_red(g.strip())]
            row['grapes'] = ', '.join(keep)
            if any(is_red(x.rsplit(' ', 1)[0]) for x in row['grape_blend'].split(', ') if x): row['grape_blend'] = ''; row['blend_source'] = ''
            if row['aromas_source'] != 'shop description': row['aromas'] = ''; row['aromas_source'] = ''
            if not row['grapes']:
                g = mono_grape(row['appellation'] or row['region'], row['color'])
                if g: row['grapes'] = g
        gl = [g.strip() for g in row['grapes'].split(',') if g.strip()]
        rule = mono_grape(row['appellation'] or row['region'], row['color'])
        bl = [x.rsplit(' ', 1)[0] for x in row['grape_blend'].split(', ') if x]
        mixed = row['color'] == 'White' and any(is_red(g) for g in bl) or row['color'] == 'Red' and bl and not any(is_red(g) for g in bl)
        if row['grape_blend'] and (mixed or rule and row['color'] != 'Sparkling' and not row['grape_blend'].startswith(rule)):
            row['grape_blend'] = ''; row['blend_source'] = ''   # the description was about another wine
        if not row['grape_blend']:
            g = rule
            if g and (not gl or gl == [g]): row['grape_blend'] = f'{g} 100%'; row['blend_source'] = 'appellation rule'
        if not row['color'] and gl: row['color'] = color_of('', gl)
        if not row['aromas'] and gl and gl[0] in GRAPE_INFO:
            row['aromas'] = ', '.join(GRAPE_INFO[gl[0]]['aromas'][:6]); row['aromas_source'] = f'typical for {gl[0]}'
        if not row['color']: row['color'] = pairings.guess_colour(row)     # only for plainly red-only / white-only names
        pairings.top_up(row, gl, GRAPE_INFO, VOCAB)          # at least 3 aromas
        row['food'] = pairings.food(row, gl, GRAPE_INFO)     # up to 4 dishes
        if gl and gl[0] in GRAPE_INFO and not any(x in row['_style'] for x in ('full-bodied', 'medium-bodied', 'light-bodied')):
            gi = GRAPE_INFO[gl[0]]; lv = {1: 'light', 2: 'medium-', 3: 'medium', 4: 'medium+', 5: 'full'}
            extra = []
            if gi.get('body'): extra.append({1: 'light-bodied', 2: 'light-bodied', 3: 'medium-bodied', 4: 'full-bodied', 5: 'full-bodied'}.get(gi['body'], ''))
            if gi.get('acidity', 0) >= 4: extra.append('high acidity')
            if gi.get('tannin', 0) >= 4: extra.append('firm tannins')
            row['_style'] += [f'{x} (typical)' for x in extra if x]
        kind = (row['color'] + ' wine') if row['color'] and row['color'] not in ('Sparkling', 'Fortified') else (row['color'].lower() + ' wine' if row['color'] else 'Wine')
        kind = kind[0].upper() + kind[1:]
        where = ', '.join(x for x in [row['appellation'] or row['region'], row['country']] if x)
        b = [kind + (f' from {where}' if where else '') + '.']
        if row['grape_blend']: b.append('Grapes: ' + row['grape_blend'] + '.')
        elif row['grapes']: b.append('Grapes: ' + row['grapes'] + '.')
        if row['_style']: b.append('Style: ' + ', '.join(row['_style'][:6]) + '.')
        if row['aromas']: b.append(('Aromas: ' if row['aromas_source'].startswith('shop') else 'Typical aromas: ') + row['aromas'].lower() + '.')
        row['_bits'] = b
    # Wine Enthusiast scores from the public dataset (sources/wine_enthusiast_scores.csv; scores only, no review text):
    # only for wines with no other critic's score, same vintage and winery, never linked (owner's decision, Nov 2026)
    WE = {}
    wp = P + 'sources/wine_enthusiast_scores.csv'
    WESTOP = set('the a an de du des la le les di del della dei d l y and et e wine wines vin vino red white rose rosso bianco blanco tinto rouge blanc nv '
                 'chateau ch domaine magnum half bottle ml cl estate winery cellars vineyards'.split())
    wt = lambda x: {t for t in re.findall(r'[a-z0-9]+', fold(x)) if t not in WESTOP and not re.fullmatch(r'(19|20)\d\d', t)}
    def wcolour(x):
        f = fold(x)
        if re.search(r'\bros[eé]\b|rosato|rosado', f): return 'Rosé'
        if re.search(r'\bwhite\b|\bblanc\b|bianco|blanco|branco', f): return 'White'
        if re.search(r'\bred\b|\brouge\b|rosso|tinto', f): return 'Red'
        return ''
    if os.path.exists(wp):
        for r in csv.DictReader(open(wp, encoding='utf-8')):
            y = re.search(r'\b(19[5-9]\d|20[0-2]\d)\b', r['title'])
            if not y or not r['winery']: continue
            try: pts = float(r['points'])
            except ValueError: continue
            if not 80 <= pts <= 100: continue
            wk = wt(r['winery'])
            if not wk: continue
            paren = ' '.join(re.findall(r'\(([^)]*)\)', r['title']))
            place = wt(' '.join([paren, r['province'], r['region_1'], r['country']]))
            core = wt(re.sub(r'\([^)]*\)', ' ', r['title'])) - wk - place
            WE.setdefault((y.group(1), sorted(wk)[0]), []).append((wk, place, core, pts, wcolour(r['title'] + ' ' + r['variety'])))
        print('Wine Enthusiast scores loaded', sum(len(v) for v in WE.values()))
    def we_score(row):
        """Same vintage, the winery in our name, and exactly the same remaining words (place names left out): no second wines,
        neighbouring châteaux or other cuvées. A rosé or white review never scores a wine of another colour."""
        if not WE or not row['vintage'][:4].isdigit(): return None
        mine = wt(row['wine'] + ' ' + row['producer'])
        hits = set()
        for t in mine:
            for wk, place, core, pts, col in WE.get((row['vintage'], t), []):
                if not wk <= mine or (mine - wk - place) != core: continue
                if col and row['color'] and col != row['color'] and not (col == 'White' and row['color'] == 'Sparkling'): continue
                hits.add(pts)
        return hits.pop() if len(hits) == 1 else None      # two different reviews fit: not sure which one, leave it
    we_hits = 0
    for row in ROWS:
        row.pop('_style', None)
        if row['vintage'] and wkey(row) in share:
            crit, links, srcs = share[wkey(row)]
            for key, v in crit.items(): row['_crit'].setdefault(key, v)
            for key, v in srcs.items(): row['_src'].setdefault(key, v)
            for u in links:
                if u not in row['_links']: row['_links'].append(u)
        if not row['_crit'] and WE:      # only when no shop quotes any critic for this wine
            v = we_score(row)
            if v: row['_crit'][('Wine Enthusiast', '')] = v; we_hits += 1
        crit = row.pop('_crit'); links = row.pop('_links'); bits = row.pop('_bits'); src = row.pop('_src')
        hundred = [v for (n, sc), v in crit.items() if not sc]
        row['avg_score'] = f'{S.mean(hundred):.1f}' if hundred else ''
        bits = [b for b in bits if not b.startswith('Critics:')]
        if hundred: bits.append(f"Critics: {row['avg_score']}/100 on average from {len(hundred)} score" + ('s' if len(hundred) > 1 else '') + '.')
        row['notes'] = ' '.join(bits)
        order = sorted(crit.items(), key=lambda x: -x[1])
        row['scores'] = ' ; '.join(f'{n}: {v:g}{sc}' for (n, sc), v in order)
        row['score_sources'] = ' ; '.join(f'{n}: {src.get((n, sc)) or (links[0] if links else "")}' for (n, sc), v in order)
        row['score_links'] = ' ; '.join(links)
        w.writerow(row)
        stats['rows'] += 1
        for k in ('country', 'region', 'appellation', 'color', 'grapes', 'aromas', 'avg_score'):
            if row[k]: stats[k] += 1
    print(dict(stats), 'Wine Enthusiast (dataset) scores used', we_hits)
if __name__ == '__main__':
    main()
