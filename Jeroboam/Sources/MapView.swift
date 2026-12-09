import SwiftUI

// MARK: - Data

struct WineMapV2: Decodable {
    struct Area: Decodable {
        let id: String
        let name: String
        let lv: Int
        let c: Int
        let shapes: [[Int]]
        let cx: Int
        let cy: Int
        let lx: Int?
        let ly: Int?
        let parent: String?
        let g: String?
        /// Finer coordinates: map units x k (detailed regions inside a bigger map).
        let k: Int?
    }
    struct City: Decodable { let n: String; let x: Int; let y: Int; let r: Int? }
    struct Label: Decodable { let t: String; let x: Int; let y: Int; let k: String }
    struct River: Decodable { let w: Int; let p: [Int] }
    struct Village: Decodable { let n: String; let x: Int; let y: Int; let w: Int?; let h: Int?; let a: Int? }
    struct Tint: Decodable { let c: Int; let shapes: [[Int]] }
    /// A wine region drawn K times finer than the map around it (coast, water, communes).
    struct Inset: Decodable {
        let k: Int
        let box: [Int]
        let land: [[Int]]
        let focus: [[Int]]
        let lakes: [[Int]]
        let rivers: [River]
        let communes: [[Int]]
        let villages: [Village]
    }

    let id: String
    let title: String
    let w: Int
    let h: Int
    let land: [[Int]]
    let focus: [[Int]]
    let lakes: [[Int]]
    let rivers: [River]
    let borders: [[Int]]?
    let areas: [Area]
    let cities: [City]
    let labels: [Label]
    let communes: [[Int]]?
    let villages: [Village]?
    let belts: [Int]?
    /// Points of interest (wineries), drawn as dots; names appear when zoomed in.
    let pois: [Village]?
    let tints: [Tint]?
    let insets: [Inset]?
    /// Zoom (relative to the whole map) at which levels 1, 2, 3… appear.
    let lod: [Double]?
    /// The real vineyard parcels (OpenStreetMap), drawn over the areas as you zoom in.
    let vines: [[Int]]?
}

/// Pre-built vector paths for a map, in map units.
final class MapGeometry {
    struct Area {
        let id: String
        let name: String
        let level: Int
        let color: Int
        let path: Path
        let centroid: CGPoint
        let label: CGPoint?
        let parent: String?
        let grapes: String?
        let area: CGFloat
        /// 0 = the parent's own colour; 1–3 = darker / lighter / darkest, so neighbouring areas of one family stay apart.
        var shade: Int = 0
        /// A level this map does not show (MapPlan): kept only so lessons can still highlight it by id.
        var hidden = false
        var index: Int { color }
        /// The area's colour: its family's colour (the region or denomination it belongs to) in its own shade.
        var tone: Color {
            let c = Palette.mapColor(color)
            switch shade {
            case 1: return c.mix(with: .black, 0.16)
            case 2: return c.mix(with: .white, 0.2)
            case 3: return c.mix(with: .black, 0.3)
            default: return c
            }
        }
    }

    let map: WineMapV2
    let land: Path
    let focus: Path
    let lakes: Path
    let landMask: Path
    let borders: Path
    let communes: Path
    let rivers: [(Path, CGFloat)]
    let areas: [Area]
    let hasChildren: Set<String>
    let maxLevel: Int
    /// Light province tints behind the wine areas.
    let tints: [(Path, Int)]
    /// Vineyard parcels.
    let vines: Path
    struct InsetGeo { let box: CGRect; let land: Path; let focus: Path; let lakes: Path; let rivers: [(Path, CGFloat)]; let communes: Path; let villages: [(name: String, at: CGPoint, size: CGSize, area: CGFloat)] }
    let insets: [InsetGeo]
    /// Zoom thresholds (relative to the whole map) for levels 1, 2, 3.
    let lod: [CGFloat]
    /// Level shown at a zoom relative to the whole-map view.
    func level(atRel rel: CGFloat) -> Int {
        var l = 0
        for (i, t) in lod.enumerated() where rel >= t { l = i + 1 }
        return min(l, maxLevel)
    }

    // Decoded maps stay in memory (the quiz generator and the journal look at many maps in a row).
    // TODO (maps, step 2): small pre-rendered thumbnails so the Atlas grid no longer needs whole maps in memory.
    private static var cache: [String: MapGeometry] = [:]
    private static let lock = NSLock()

    /// An already decoded map, or nil (never decodes).
    static func cached(_ id: String) -> MapGeometry? {
        lock.lock(); defer { lock.unlock() }
        return cache[id + MapPlan.signature(id)]
    }

    /// The map, decoded now if it is not in memory (full-size maps: explorer, lesson and region cards).
    static func get(_ id: String) -> MapGeometry? {
        if let g = cached(id) { return g }
        guard let g = decode(id) else { return nil }
        store(id, g)
        return g
    }

    /// The map, decoded away from the main thread (country thumbnails in the Atlas: a screenful of them no longer
    /// freezes the page while their files are read).
    static func load(_ id: String) async -> MapGeometry? {
        if let g = cached(id) { return g }
        let g = await Task.detached(priority: .userInitiated) { MapGeometry.decode(id) }.value
        if let g { store(id, g) }
        return g
    }

    private static func decode(_ id: String) -> MapGeometry? {
        guard let url = Bundle.main.url(forResource: id, withExtension: "json", subdirectory: "Maps")
                ?? Bundle.main.url(forResource: id, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let m = try? JSONDecoder().decode(WineMapV2.self, from: data) else { return nil }
        return MapGeometry(m, id: id)
    }

    private static func store(_ id: String, _ g: MapGeometry) {
        lock.lock(); defer { lock.unlock() }
        let key = id + MapPlan.signature(id)
        if cache[key] == nil { cache[key] = g }
    }

    private static func pts(_ f: [Int], k: CGFloat = 1) -> [CGPoint] {
        stride(from: 0, to: f.count - 1, by: 2).map { CGPoint(x: CGFloat(f[$0]) / k, y: CGFloat(f[$0 + 1]) / k) }
    }

    private static func poly(_ list: [[Int]], k: CGFloat = 1) -> Path {
        var p = Path()
        for f in list {
            let ps = pts(f, k: k)
            guard ps.count > 2 else { continue }
            p.addLines(ps)
            p.closeSubpath()
        }
        return p
    }

    private static func lines(_ list: [[Int]], close: Bool = false, k: CGFloat = 1) -> Path {
        var p = Path()
        for f in list {
            let ps = pts(f, k: k)
            guard ps.count > 1 else { continue }
            p.addLines(ps)
            if close { p.closeSubpath() }
        }
        return p
    }

    private init(_ m: WineMapV2, id mapID: String) {
        map = m
        land = Self.poly(m.land)
        focus = Self.poly(m.focus)
        lakes = Self.poly(m.lakes)
        var mask = Path()
        mask.addPath(land)
        mask.addPath(focus)
        var insetList: [InsetGeo] = []
        for i in m.insets ?? [] {
            let k = CGFloat(i.k)
            guard i.box.count == 4 else { continue }
            let f = Self.poly(i.focus, k: k)
            mask.addPath(f)
            mask.addPath(Self.poly(i.land, k: k))
            insetList.append(InsetGeo(
                box: CGRect(x: CGFloat(i.box[0]), y: CGFloat(i.box[1]), width: CGFloat(i.box[2] - i.box[0]), height: CGFloat(i.box[3] - i.box[1])),
                land: Self.poly(i.land, k: k), focus: f, lakes: Self.poly(i.lakes, k: k),
                rivers: i.rivers.map { r in var q = Path(); q.addLines(Self.pts(r.p, k: k)); return (q, CGFloat(r.w)) },
                communes: Self.lines(i.communes, close: true, k: k),
                villages: i.villages.map { (name: $0.n, at: CGPoint(x: CGFloat($0.x) / k, y: CGFloat($0.y) / k),
                                            size: CGSize(width: CGFloat($0.w ?? 0) / k, height: CGFloat($0.h ?? 0) / k), area: CGFloat($0.a ?? 0) / (k * k)) }))
        }
        insets = insetList
        let rawLod = (m.lod ?? [1.9, 3.2]).map { CGFloat($0) }
        landMask = mask
        borders = Self.lines(m.borders ?? [])
        communes = Self.lines(m.communes ?? [], close: true)
        rivers = m.rivers.map { r in
            var p = Path()
            p.addLines(Self.pts(r.p))
            return (p, CGFloat(r.w))
        }
        var list: [Area] = []
        for a in m.areas {
            var p = Path()
            var total: CGFloat = 0
            let k = CGFloat(a.k ?? 1)
            for s in a.shapes {
                let ps = Self.pts(s, k: k)
                guard ps.count > 2 else { continue }
                p.addLines(ps)
                p.closeSubpath()
                total += abs(Self.area(ps))
            }
            let lab: CGPoint? = (a.lx != nil && a.ly != nil) ? CGPoint(x: CGFloat(a.lx!) / k, y: CGFloat(a.ly!) / k) : nil
            list.append(Area(id: a.id, name: a.name, level: a.lv, color: a.c, path: p,
                             centroid: CGPoint(x: CGFloat(a.cx) / k, y: CGFloat(a.cy) / k), label: lab, parent: a.parent,
                             grapes: a.g, area: total))
        }
        // MapPlan: the levels this map shows. A hidden level's areas stay (lessons highlight them by id) but are not drawn or
        // numbered; their children hang from the nearest shown ancestor.
        let rawByID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func shownAncestor(_ id: String?) -> String? {
            var cur = id
            var guardCount = 0
            while let c = cur, let a = rawByID[c], MapPlan.shown(mapID, raw: a.level) == nil, guardCount < 8 { cur = a.parent; guardCount += 1 }
            return cur.flatMap { rawByID[$0] != nil ? $0 : nil }
        }
        var lodFor: [Int: CGFloat] = [:]
        for raw in 1..<max(2, rawLod.count + 1) {
            if let s = MapPlan.shown(mapID, raw: raw), s >= 1, lodFor[s] == nil, raw - 1 < rawLod.count { lodFor[s] = rawLod[raw - 1] }
        }
        list = list.map { a in
            let shown = MapPlan.shown(mapID, raw: a.level)
            var b = Area(id: a.id, name: a.name, level: shown ?? max(0, (MapPlan.shown(mapID, raw: max(0, a.level - 1)) ?? 0)),
                         color: a.color, path: a.path, centroid: a.centroid, label: a.label,
                         parent: shownAncestor(a.parent), grapes: a.grapes, area: a.area)
            b.hidden = shown == nil
            return b
        }
        // Colours by family (owner, 2 Dec): an area takes the colour of the region or denomination it belongs to, in a shade of
        // its own that differs from its touching siblings (the Portuguese sub-regions were all one red).
        var byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let order = list.indices.sorted { list[$0].level < list[$1].level }
        var shadesTaken: [String: [(CGRect, Int)]] = [:]
        for i in order where !list[i].hidden {
            guard let pid = list[i].parent, let parent = byID[pid], !parent.hidden else { continue }
            let box = list[i].path.boundingRect
            let grown = box.insetBy(dx: -box.width * 0.05 - 1, dy: -box.height * 0.05 - 1)
            let near = (shadesTaken[pid] ?? []).filter { $0.0.intersects(grown) }.map(\.1)
            // a child on the same level as its parent (a nested AVA) never takes the parent's own shade
            let start = parent.level == list[i].level ? 1 : 0
            let used = Set(near + (parent.level == list[i].level ? [parent.shade] : []))
            let pick = ([0, 1, 2, 3].filter { $0 >= start }.first { !used.contains($0) }) ?? (shadesTaken[pid]?.count ?? 0) % 4
            list[i] = Area(id: list[i].id, name: list[i].name, level: list[i].level, color: parent.color, path: list[i].path,
                           centroid: list[i].centroid, label: list[i].label, parent: pid, grapes: list[i].grapes, area: list[i].area,
                           shade: pick, hidden: false)
            shadesTaken[pid, default: []].append((box, pick))
            byID[list[i].id] = list[i]
        }
        let shownMax = list.filter { !$0.hidden }.map(\.level).max() ?? 0
        lod = (1...max(1, shownMax)).map { lodFor[$0] ?? (rawLod.indices.contains($0 - 1) ? rawLod[$0 - 1] : CGFloat($0) * 1.6) }
        // painter's order: big regions at the back, the appellations inside them on top. By level first, and within a
        // level the larger area first, so a DOC nested in another DOC of the same level is never hidden.
        areas = list.enumerated().sorted { x, y in
            if x.element.level != y.element.level { return x.element.level < y.element.level }
            if abs(x.element.area - y.element.area) > 0.5 { return x.element.area > y.element.area }
            return x.offset < y.offset
        }.map(\.element)
        tints = (m.tints ?? []).map { (Self.poly($0.shapes), $0.c) }
        vines = Self.poly(m.vines ?? [])
        hasChildren = Set(list.filter { !$0.hidden }.compactMap(\.parent))
        maxLevel = list.filter { !$0.hidden }.map(\.level).max() ?? 0
    }

    static func area(_ p: [CGPoint]) -> CGFloat {
        var s: CGFloat = 0
        for i in 0..<p.count {
            let a = p[i], b = p[(i + 1) % p.count]
            s += a.x * b.y - b.x * a.y
        }
        return s / 2
    }

    /// Stable numbers for the areas visible at a level (top-to-bottom, left-to-right).
    func numbering(level: Int, zoom: CGFloat = 1) -> [String: Int] {
        var out: [String: Int] = [:]
        for (i, a) in numbered(level: level, zoom: zoom).enumerated() { out[a.id] = i + 1 }
        return out
    }

    func numbered(level: Int, zoom: CGFloat = 1) -> [Area] {
        // only the areas of the chosen level (owner, 2 Dec): in Regions you pick regions, in Appellations appellations
        areas.filter { isAt($0, level) }
        .sorted { ($0.centroid.y / 120).rounded() == ($1.centroid.y / 120).rounded() ? $0.centroid.x < $1.centroid.x : $0.centroid.y < $1.centroid.y }
    }

    /// An area that belongs to a level's view: that level's own areas, plus deeper-less ones above it (a region with nothing
    /// inside it, like Marlborough, is also its own sub-region).
    func isAt(_ a: Area, _ level: Int) -> Bool {
        !a.hidden && (a.level == level || (a.level < level && !hasChildren.contains(a.id)))
    }

    /// The deepest visible area containing a point (map units).
    func hit(_ pt: CGPoint, maxLevel lv: Int, exact: Bool = false) -> Area? {
        areas.filter { !$0.hidden && (exact ? isAt($0, lv) : $0.level <= lv) && $0.path.contains(pt) }
            .sorted { ($0.level, -$0.area) > ($1.level, -$1.area) }
            .first
    }
}

// MARK: - Rendering

/// Level-of-detail thresholds (zoom = 1 fits the whole map).
private enum LOD {
    static let level1: CGFloat = 1.9
    static let level2: CGFloat = 3.2
    static let communes: CGFloat = 2.4
    static let villages: CGFloat = 4.0
}

struct MapRenderer {
    let g: MapGeometry
    var zoom: CGFloat = 1
    var offset: CGSize = .zero
    var highlight: Set<String> = []
    var selected: String? = nil
    var showLabels = true
    var showCities = true
    var labelScale: CGFloat = 1
    var dark = false
    var forcedLevel: Int? = nil
    var deepen = false
    /// With a chosen level as the minimum, deeper levels still appear as you zoom in (explorer on maps with zoom steps).
    /// Zoom at which the map first appears; detail levels are relative to it.
    var lodBase: CGFloat = 1
    var rel: CGFloat { zoom / max(0.01, lodBase) }
    /// Show a single highlighted area's name automatically (off in quiz questions).
    var autoCallout = true
    /// Small card thumbnails: whole country, clean colors, no specks, hairline borders.
    var thumb = false
    /// Explorer "Regions" mode: only the big regions, solid; appellations hidden.
    var regionsOnly = false
    /// Lesson maps: everything except the highlighted areas (and their parents) as outlines only.
    var focusOnly = false
    /// Practice "which appellation" maps: everything but the highlighted area almost invisible.
    var solo = false
    /// No numbered badges (a highlighted map must show which area is highlighted).
    var hideNumbers = false
    /// Commune names inside the wine regions of the France map, each written only where it fits in its commune.
    var placeNames = false

    func visibleLevel() -> Int {
        if let f = forcedLevel { return deepen && f >= 1 ? max(f, g.level(atRel: rel)) : f }
        return g.level(atRel: rel)
    }

    /// Converts a point in the view to map units.
    func toMap(_ p: CGPoint, size: CGSize) -> CGPoint {
        let fit = size.width / CGFloat(g.map.w)
        let s = fit * zoom
        return CGPoint(x: (p.x - offset.width) / s, y: (p.y - offset.height) / s)
    }

    func draw(in ctx: inout GraphicsContext, size: CGSize) {
        let fit = size.width / CGFloat(g.map.w)
        let s = fit * zoom
        let hair = 1 / s
        let lv = visibleLevel()
        let full = CGRect(origin: .zero, size: size)
        let mapRect = CGRect(x: offset.width, y: offset.height, width: CGFloat(g.map.w) * s, height: CGFloat(g.map.h) * s)
        if thumb || mapRect.contains(full.insetBy(dx: 1, dy: 1)) {
            ctx.fill(Path(full), with: .color(Palette.sea))
        } else {
            // the map is smaller than the view: it floats on the page
            ctx.fill(Path(full), with: .color(Palette.paper))
            ctx.fill(Path(mapRect), with: .color(Palette.sea))
        }

        func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * s + offset.width, y: p.y * s + offset.height) }

        if let b = g.map.belts, b.count == 4 {
            for i in stride(from: 0, to: 4, by: 2) {
                let y0 = CGFloat(b[i]) * s + offset.height, y1 = CGFloat(b[i + 1]) * s + offset.height
                ctx.fill(Path(CGRect(x: 0, y: y0, width: size.width, height: y1 - y0)), with: .color(Palette.bordeaux.opacity(dark ? 0.22 : 0.10)))
            }
        }

        ctx.drawLayer { layer in
            layer.translateBy(x: offset.width, y: offset.height)
            layer.scaleBy(x: s, y: s)
            layer.fill(g.land, with: .color(Palette.land))
            if !thumb { layer.stroke(g.land, with: .color(Palette.border.opacity(0.7)), lineWidth: hair * 0.7) }
        }
        // The focus country "pops out": a soft lift shadow under bright land, neighbours stay muted.
        if g.map.belts == nil && !thumb {
            let t = CGAffineTransform(translationX: offset.width, y: offset.height).scaledBy(x: s, y: s)
            let fp = g.focus.applying(t)
            ctx.drawLayer { l in
                l.addFilter(.shadow(color: .black.opacity(dark ? 0.6 : 0.24), radius: thumb ? 3 : 10, x: 0, y: thumb ? 1 : 4))
                l.fill(fp, with: .color(Palette.focusLand))
            }
        }
        ctx.drawLayer { layer in
            layer.translateBy(x: offset.width, y: offset.height)
            layer.scaleBy(x: s, y: s)
            layer.fill(g.focus, with: .color(Palette.focusLand))
            // detailed regions (Bordeaux, Burgundy) replace the coarse coast and land inside their box
            if !thumb {
                for i in g.insets {
                    var l = layer
                    l.clip(to: Path(i.box))
                    l.fill(Path(i.box), with: .color(Palette.sea))
                    l.fill(i.land, with: .color(Palette.land))
                    l.fill(i.focus, with: .color(Palette.focusLand))
                    l.stroke(i.focus, with: .color(Palette.border.mix(with: .black, 0.15)), lineWidth: hair * 1.2)
                }
            }
            if showLabels || showCities {
                layer.stroke(g.borders, with: .color(Palette.adminLine), lineWidth: hair * 0.8)
            }

            if g.map.belts != nil {
                layer.fill(g.focus, with: .color(Palette.bordeaux.opacity(dark ? 0.75 : 0.62)))
            }

            var regions = layer
            regions.clip(to: g.landMask)
            for (p, c) in g.tints where !thumb {
                let col = dark ? Palette.mapColor(c).opacity(0.22) : Palette.mapColor(c).mix(with: .white, 0.74)
                regions.fill(p, with: .color(col))
                regions.stroke(p, with: .color(Palette.focusLand.opacity(0.9)), lineWidth: hair * 0.8)
            }
            let ids = Set(g.areas.map(\.id))
            let anyHL = !highlight.intersection(ids).isEmpty || selected != nil
            // Atlas style: big regions with appellations inside are pale washes, the appellations
            // themselves carry the strong color (always visible, thumbnails included).
            let drawLevel = max(lv, 1)
            // diagonal hatch (screen spacing ~5 pt) for the big regions: a faded texture instead of a solid fill
            let hatch: Path = {
                var p = Path()
                let vis = CGRect(x: -offset.width / s, y: -offset.height / s, width: size.width / s, height: size.height / s)
                let step = (thumb ? 2.5 : 5.0) / s   // thumbnails: half the spacing (owner, 2 Dec)
                var x = vis.minX - vis.height
                while x < vis.maxX {
                    p.move(to: CGPoint(x: x, y: vis.maxY)); p.addLine(to: CGPoint(x: x + vis.height, y: vis.minY))
                    x += step
                }
                return p
            }()
            var lifted: [MapGeometry.Area] = []
            for a in g.areas where a.level <= (regionsOnly ? 0 : drawLevel) && (!a.hidden || highlight.contains(a.id)) {
                // everything above the level shown is background: a hatch in its colour (owner, 2 Dec)
                let isContainer = g.hasChildren.contains(a.id) && a.level < drawLevel
                let color = a.tone
                let isHL = highlight.contains(a.id) || selected == a.id
                if regionsOnly {
                    // regions view: each region as a hatch in its color, no solid fill
                    let base = a.tone
                    let dim = anyHL && !isHL ? 0.45 : 1.0
                    regions.fill(a.path, with: .color(dark ? base.opacity(0.16 * dim) : base.mix(with: .white, 0.88).opacity(dim)))
                    var hc = regions
                    hc.clip(to: a.path)
                    hc.stroke(hatch, with: .color(base.opacity((dark ? 0.7 : 0.62) * dim)), lineWidth: hair * 1.1)
                    regions.stroke(a.path, with: .color(base.opacity(0.85 * dim)), lineWidth: hair * 1.2)
                    if isHL { regions.stroke(a.path, with: .color(Palette.ink.opacity(0.75)), lineWidth: hair * 1.6) }
                    continue
                }
                if focusOnly && !isHL && !highlight.contains(a.parent ?? "") && !g.areas.contains(where: { highlight.contains($0.id) && $0.parent == a.id }) {
                    // not part of the lesson: a quiet outline only
                    regions.stroke(a.path, with: .color(a.tone.opacity(solo ? 0.16 : 0.35)), lineWidth: hair * 0.8)
                    continue
                }
                if (isContainer || (thumb && a.level == 0 && g.maxLevel > 0)) && !isHL {
                    // big regions: a faint tint plus a faded hatch in the region's color; appellations stay solid. Once the
                    // finer level is drawn on top, the hatch steps back to half strength.
                    let base = a.tone
                    let under = a.level < lv ? 0.5 : 1.0
                    let dim = (anyHL && !(highlight.contains(a.parent ?? "")) ? 0.35 : 1.0) * under
                    // the regions and zones under the appellations stay clearly hatched, so both layers read together
                    regions.fill(a.path, with: .color(dark ? base.opacity(0.18 * dim) : base.mix(with: .white, 0.84).opacity(dim)))
                    var hc = regions
                    hc.clip(to: a.path)
                    hc.stroke(hatch, with: .color(base.opacity((dark ? 0.6 : 0.55) * dim)), lineWidth: hair * 1.0)
                    regions.stroke(a.path, with: .color(base.opacity(0.75 * dim)), lineWidth: hair * 1.1)
                    continue
                }
                // only the one area you picked (or a single highlighted area) is lifted with the thick white edge; several highlighted
                // areas (a region page's whole list) stay plain fills (owner, 2 Dec)
                if !isContainer && (selected == a.id || (selected == nil && highlight.count == 1 && highlight.contains(a.id))) {
                    lifted.append(a); continue
                }
                var opacity: Double = 1
                if anyHL && !isHL && !(highlight.contains(a.parent ?? "") ) && !isContainer { opacity *= 0.2 }
                regions.fill(a.path, with: .color(color.opacity(opacity)))
                // a fine white edge between appellations; only the selected one gets the thick white edge
                regions.stroke(a.path, with: .color(isContainer ? a.tone.opacity(0.55) : Palette.focusLand.opacity(0.95)),
                               lineWidth: hair * (isContainer ? 0.9 : 0.9))
                if !isContainer {
                    // a fine dark edge inside the white gap, so neighbouring appellations always read as separate
                    regions.stroke(a.path, with: .color(color.mix(with: .black, 0.35).opacity(opacity * 0.8)), lineWidth: hair * 0.6)
                }
            }
            // the selected appellation above all the others, with a clear white edge a little thicker than the rest (owner, 2 Dec)
            for a in lifted { regions.fill(a.path, with: .color(a.tone)) }   // its white edge comes after the water
            // where the vines really grow: small dark parcels over the areas, fading in as you zoom
            let deepest = lv >= g.maxLevel   // vines, commune lines and village names only at the finest level (owner, 2 Dec)
            // only once they are big enough to read as parcels, not specks (owner, 2 Dec)
            if !thumb && deepest && !g.vines.isEmpty && rel >= 2.6 {
                let t = min(1, (rel - 2.6) / 1.2)
                regions.fill(g.vines, with: .color((dark ? Color.black : Palette.ink).opacity((dark ? 0.42 : 0.26) * t)))
            }
            let communeZoom = g.insets.isEmpty ? LOD.communes : (g.lod.count > 1 ? g.lod[1] * 1.3 : LOD.communes)
            // commune and parcel lines: hairlines, only when zoomed in far enough to be clean (owner, 2 Dec)
            let lineZoom = max(communeZoom, 3.0)
            if !thumb && deepest && rel >= lineZoom && g.insets.isEmpty {
                let t = min(1, (rel - lineZoom) / 0.8)
                regions.stroke(g.communes, with: .color(Palette.focusLand.opacity(0.75 * t)), lineWidth: hair * 0.35)
            }
            // the commune lines of the wine regions: fine line work over the appellations, from a modest zoom on
            if !thumb && deepest && rel >= 3.2 {
                let t = min(1, (rel - 3.2) / 0.8)
                for i in g.insets { regions.stroke(i.communes, with: .color(Palette.focusLand.opacity(0.7 * t)), lineWidth: hair * 0.35) }
            }
            layer.fill(g.lakes, with: .color(Palette.sea))
            for i in g.insets where !thumb {
                layer.fill(i.lakes, with: .color(Palette.sea))
                for (r, w) in i.rivers where showLabels || showCities {
                    layer.stroke(r, with: .color(Palette.river), style: StrokeStyle(lineWidth: (w >= 2 ? 1.3 : 0.8) * hair, lineCap: .round, lineJoin: .round))
                }
            }
            for (r, w) in g.rivers where showLabels || showCities {
                layer.stroke(r, with: .color(Palette.river), style: StrokeStyle(lineWidth: (w >= 2 ? 1.3 : 0.8) * hair, lineCap: .round, lineJoin: .round))
            }
            if !thumb { layer.stroke(g.focus, with: .color(Palette.border.mix(with: .black, 0.15)), lineWidth: hair * 1.6) }
            // the selected area's thick white edge, all the way round, the water side too (owner, 2 Dec)
            for a in lifted { layer.stroke(a.path, with: .color(.white), lineWidth: hair * 2.4) }
        }

        if !thumb {
            let mr = CGRect(x: offset.width, y: offset.height, width: CGFloat(g.map.w) * s, height: CGFloat(g.map.h) * s)
            let f: CGFloat = 36
            let sea = Palette.paper
            if mr.minY > 0.5 {
                ctx.fill(Path(CGRect(x: 0, y: mr.minY, width: size.width, height: f)), with: .linearGradient(Gradient(colors: [sea, sea.opacity(0)]), startPoint: CGPoint(x: 0, y: mr.minY), endPoint: CGPoint(x: 0, y: mr.minY + f)))
            }
            if mr.maxY < size.height - 0.5 {
                ctx.fill(Path(CGRect(x: 0, y: mr.maxY - f, width: size.width, height: f)), with: .linearGradient(Gradient(colors: [sea.opacity(0), sea]), startPoint: CGPoint(x: 0, y: mr.maxY - f), endPoint: CGPoint(x: 0, y: mr.maxY)))
            }
            if mr.minX > 0.5 {
                ctx.fill(Path(CGRect(x: mr.minX, y: 0, width: f, height: size.height)), with: .linearGradient(Gradient(colors: [sea, sea.opacity(0)]), startPoint: CGPoint(x: mr.minX, y: 0), endPoint: CGPoint(x: mr.minX + f, y: 0)))
            }
            if mr.maxX < size.width - 0.5 {
                ctx.fill(Path(CGRect(x: mr.maxX - f, y: 0, width: f, height: size.height)), with: .linearGradient(Gradient(colors: [sea.opacity(0), sea]), startPoint: CGPoint(x: mr.maxX - f, y: 0), endPoint: CGPoint(x: mr.maxX, y: 0)))
            }
        }
        // many wineries (Chile, South Africa…): the dots wait for a closer zoom, so the country view stays clean
        let poiZoom: CGFloat = (g.map.pois?.count ?? 0) > 60 ? 2.6 : 0
        if !thumb, rel >= poiZoom, let pois = g.map.pois {
            let r: CGFloat = poiZoom > 0 ? 2.2 : (rel >= 1.6 ? 3.2 : 2.4)
            for p in pois {
                let c = screen(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
                let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                ctx.fill(dot, with: .color(Palette.bordeaux))
                ctx.stroke(dot, with: .color(.white), lineWidth: 0.9)
            }
        }
        guard showLabels else { return }
        var taken: [CGRect] = []
        let inset = full.insetBy(dx: 2, dy: 2)
        func place(_ text: Text, at p: CGPoint, anchor: UnitPoint, force: Bool = false, halo: Bool = true) -> CGRect? {
            var t = ctx
            let resolved = t.resolve(text)
            let sz = resolved.measure(in: CGSize(width: 260, height: 120))
            let rect = CGRect(x: p.x - sz.width * anchor.x, y: p.y - sz.height * anchor.y, width: sz.width, height: sz.height)
            if !force {
                if !inset.contains(rect) { return nil }
                if taken.contains(where: { $0.insetBy(dx: -3, dy: -2).intersects(rect) }) { return nil }
            }
            taken.append(rect)
            if halo { t.addFilter(.shadow(color: Palette.focusLand.opacity(0.95), radius: 1.8)) }
            t.draw(resolved, at: p, anchor: anchor)
            return rect
        }
        let ls = labelScale

        if !thumb, rel >= max(1.6, poiZoom * 1.6), let pois = g.map.pois {
            for p in pois {
                let c = screen(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
                _ = place(Text(p.n).font(.system(size: 9.5 * ls, weight: .semibold)).foregroundColor(Palette.ink.opacity(0.85)),
                          at: CGPoint(x: c.x + 5, y: c.y), anchor: .leading)
            }
        }
        for l in g.map.labels {
            let p = screen(CGPoint(x: CGFloat(l.x), y: CGFloat(l.y)))
            switch l.k {
            case "sea":
                _ = place(Text(l.t).font(.system(size: 11 * ls, weight: .medium).italic()).foregroundColor(Palette.slate), at: p, anchor: .center, halo: false)
            case "river":
                _ = place(Text(l.t).font(.system(size: 9.5 * ls, weight: .medium).italic()).foregroundColor(Palette.river), at: p, anchor: .center)
            default:
                _ = place(Text(l.t.uppercased()).font(.system(size: 9 * ls, weight: .bold)).kerning(1.8).foregroundColor(Palette.inkFaint), at: p, anchor: .center, halo: false)
            }
        }

        // Area labels: small numbered badges (names appear in a callout when an area is tapped).
        let shownLevel = lv
        let numbers = g.numbering(level: shownLevel, zoom: zoom)
        let calloutID = calloutArea
        let candidates = g.areas.filter { g.isAt($0, shownLevel) }.sorted { a, b in
            if a.level != b.level { return a.level > b.level }
            return a.area < b.area
        }
        func badge(_ n: Int, color: Color, at c: CGPoint) {
            let r: CGFloat = 7.5 * max(1, ls * 0.95)
            let rect = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
            guard inset.contains(rect), !taken.contains(where: { $0.insetBy(dx: -0.5, dy: -0.5).intersects(rect) }) else { return }
            taken.append(rect)
            let circle = Path(ellipseIn: rect)
            ctx.fill(circle, with: .color(color.mix(with: .black, 0.28)))
            ctx.stroke(circle, with: .color(.white.opacity(0.95)), lineWidth: 1)
            ctx.draw(Text("\(n)").font(.system(size: r * 1.12, weight: .bold).monospacedDigit()).foregroundColor(.white), at: c)
        }
        // Names inside the areas, when they fit: white on a solid appellation, dark on a hatched area. Anything that does not
        // fit keeps its number (the list below the map has the names).
        var named = Set<String>()
        if !hideNumbers && !focusOnly && !solo {
            func luminance(_ c: Color) -> CGFloat {
                var r: CGFloat = 0, gr: CGFloat = 0, b: CGFloat = 0, al: CGFloat = 0
                UIColor(c).getRed(&r, green: &gr, blue: &b, alpha: &al)
                return 0.299 * r + 0.587 * gr + 0.114 * b
            }
            let nameList = g.areas.filter { g.isAt($0, shownLevel) }.sorted { a, b in
                if a.level != b.level { return a.level > b.level }
                return a.area < b.area
            }
            for a in nameList where a.id != calloutID {
                let isContainer = g.hasChildren.contains(a.id) && a.level < shownLevel
                let isHL = highlight.contains(a.id) || selected == a.id
                // a region that is only background to its own appellations gets no name where they cover its centre
                if isContainer && g.areas.contains(where: { $0.parent == a.id && $0.level <= shownLevel && $0.path.contains(a.centroid) }) { continue }
                let b = a.path.boundingRect
                let sb = CGRect(x: b.minX * s + offset.width, y: b.minY * s + offset.height, width: b.width * s, height: b.height * s)
                guard sb.width >= 22, sb.height >= 12, full.intersects(sb) else { continue }
                let hatched = regionsOnly || ((isContainer || (a.level == 0 && g.maxLevel > 0)) && !isHL)
                let fill = a.tone
                // areas faded behind a selection are pale: dark text there too
                let faded = (!highlight.isEmpty || selected != nil) && !isHL && !highlight.contains(a.parent ?? "") && !isContainer
                let ink: Color = (hatched || faded) ? Palette.ink.opacity(0.85) : (luminance(fill) < 0.6 ? .white : Palette.ink)
                let fs = 11 * ls
                let chars = Array(a.name)
                var options: [[String]] = [[a.name]]
                var cut: Int? = nil
                for (i, ch) in chars.enumerated() where ch == " " || ch == "-" {
                    if cut == nil || abs(i - chars.count / 2) < abs(cut! - chars.count / 2) { cut = i }
                }
                if let i = cut {
                    let l1 = String(chars[...i]).trimmingCharacters(in: .whitespaces)
                    let l2 = String(chars[(i + 1)...]).trimmingCharacters(in: .whitespaces)
                    if !l1.isEmpty && !l2.isEmpty { options.append([l1, l2]) }
                }
                let screenArea = a.area * s * s
                for opt in options {
                    var t = ctx
                    let resolved = opt.map { t.resolve(Text($0).font(.system(size: fs, weight: .semibold)).foregroundColor(ink)) }
                    let sizes = resolved.map { $0.measure(in: CGSize(width: 300, height: 60)) }
                    let w = sizes.map(\.width).max() ?? 0
                    let h = sizes.map(\.height).reduce(0, +)
                    guard w <= sb.width * 0.88, h <= sb.height * 0.8, screenArea >= w * h * 2.4 else { continue }
                    let c = screen(a.centroid)
                    let cx = min(max(c.x, sb.minX + w / 2 + 1), sb.maxX - w / 2 - 1)
                    let cy = min(max(c.y, sb.minY + h / 2 + 1), sb.maxY - h / 2 - 1)
                    let rect = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
                    guard inset.contains(rect), !taken.contains(where: { $0.insetBy(dx: -2, dy: -1).intersects(rect) }) else { break }
                    taken.append(rect)
                    var y = rect.minY
                    for (r, sz) in zip(resolved, sizes) {
                        ctx.draw(r, at: CGPoint(x: cx, y: y + sz.height / 2), anchor: .center)
                        y += sz.height
                    }
                    named.insert(a.id)
                    break
                }
            }
        }
        for a in candidates where a.id != calloutID && !hideNumbers && !named.contains(a.id) {
            let c = screen(a.centroid)
            let b = a.path.boundingRect
            if let n = numbers[a.id], max(b.width * s, b.height * s) >= 3 {
                badge(n, color: a.tone, at: c)
            }
        }

        if lv >= g.maxLevel, rel >= LOD.villages || ((forcedLevel ?? 0) >= 2 && rel >= 2), let vs = g.map.villages {
            for v in vs {
                let p = screen(CGPoint(x: CGFloat(v.x), y: CGFloat(v.y)))
                guard full.contains(p) else { continue }
                // like the French commune names: upright, white on a filled area, grey elsewhere, no blurry halo (owner, 2 Dec)
                let onFill: Bool = {
                    guard let a = g.hit(CGPoint(x: CGFloat(v.x), y: CGFloat(v.y)), maxLevel: lv, exact: true) else { return false }
                    var r: CGFloat = 0, gr: CGFloat = 0, b: CGFloat = 0, al: CGFloat = 0
                    UIColor(a.tone).getRed(&r, green: &gr, blue: &b, alpha: &al)
                    return 0.299 * r + 0.587 * gr + 0.114 * b < 0.62
                }()
                _ = place(Text(v.n).font(.system(size: 9.5 * ls, weight: .medium))
                    .foregroundColor(onFill ? Color.white.opacity(0.92) : Palette.ink.opacity(0.72)), at: p, anchor: .center, halo: false)
            }
        }
        // the smaller places (communes) inside the appellations: sharp text, only where the name fits inside the commune
        if placeNames, !thumb, rel >= 2.2, !g.insets.isEmpty {
            let fs = 9.5 * ls
            for i in g.insets {
                for v in i.villages where v.size.width > 0 {
                    let w = v.size.width * s, h = v.size.height * s
                    guard w >= 24, h >= 10 else { continue }
                    let c = screen(v.at)
                    guard full.insetBy(dx: -40, dy: -20).contains(c) else { continue }
                    var t = ctx
                    // on a filled appellation the name is white, on a pale or hatched area dark grey: no outline either way
                    // (the white-outlined black names looked messy, owner 2 Dec)
                    let under = g.hit(v.at, maxLevel: lv, exact: true)
                    let onFill: Bool = {
                        guard let a = under else { return false }
                        var r: CGFloat = 0, gr: CGFloat = 0, b: CGFloat = 0, al: CGFloat = 0
                        UIColor(a.tone).getRed(&r, green: &gr, blue: &b, alpha: &al)
                        return 0.299 * r + 0.587 * gr + 0.114 * b < 0.62
                    }()
                    let ink = t.resolve(Text(v.name).font(.system(size: fs, weight: .medium))
                        .foregroundColor(onFill ? Color.white.opacity(0.92) : Palette.ink.opacity(0.72)))
                    let sz = ink.measure(in: CGSize(width: 220, height: 30))
                    guard sz.width <= w * 0.9, sz.height <= h * 0.8, v.area * s * s >= sz.width * sz.height * 2.4 else { continue }
                    let rect = CGRect(x: c.x - sz.width / 2, y: c.y - sz.height / 2, width: sz.width, height: sz.height)
                    guard inset.contains(rect), !taken.contains(where: { $0.insetBy(dx: -1.5, dy: -1).intersects(rect) }) else { continue }
                    taken.append(rect)
                    ctx.draw(ink, at: c, anchor: .center)
                }
            }
        }
        if showCities {
            for c in g.map.cities where (c.r ?? 1) == 0 || rel >= 1.5 {
                let p = screen(CGPoint(x: CGFloat(c.x), y: CGFloat(c.y)))
                let r: CGFloat = (c.r ?? 1) == 0 ? 3 : 2.3
                let txt = Text(c.n).font(.system(size: ((c.r ?? 1) == 0 ? 10.5 : 9.5) * ls, weight: (c.r ?? 1) == 0 ? .semibold : .regular)).foregroundColor(Palette.ink)
                if place(txt, at: CGPoint(x: p.x + 6, y: p.y), anchor: .leading) != nil
                    || place(txt, at: CGPoint(x: p.x - 6, y: p.y), anchor: .trailing) != nil {
                    let dot = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                    ctx.fill(dot, with: .color(Palette.focusLand))
                    ctx.stroke(dot, with: .color(Palette.ink), lineWidth: 1.4)
                }
            }
        }
        drawCallout(in: &ctx, size: size)
    }

    /// The area whose name is shown in a callout: the tapped one, else a single highlighted area.
    var calloutArea: String? {
        if let s = selected { return s }
        guard autoCallout else { return nil }
        let ids = highlight.intersection(Set(g.areas.map(\.id)))
        return ids.count == 1 ? ids.first : nil
    }

    /// A small boxed name with a pointer, anchored on the area.
    func drawCallout(in ctx: inout GraphicsContext, size: CGSize) {
        guard let id = calloutArea, let a = g.areas.first(where: { $0.id == id }) else { return }
        let fit = size.width / CGFloat(g.map.w)
        let s = fit * zoom
        let c = CGPoint(x: a.centroid.x * s + offset.width, y: a.centroid.y * s + offset.height)
        var t = ctx
        let title = t.resolve(Text(a.name).font(.system(size: 12.5 * max(1, labelScale * 0.9), weight: .semibold)).foregroundColor(Palette.ink))
        let tsz = title.measure(in: CGSize(width: 240, height: 60))
        let w = tsz.width + 30, h = tsz.height + 12
        let below = c.y - h - 12 < 4
        var x = c.x - w / 2
        x = min(max(4, x), size.width - w - 4)
        let y = below ? c.y + 12 : c.y - h - 10
        let box = CGRect(x: x, y: y, width: w, height: h)
        var p = Path(roundedRect: box, cornerRadius: 8, style: .continuous)
        let tipX = min(max(box.minX + 10, c.x), box.maxX - 10)
        var tip = Path()
        if below {
            tip.move(to: CGPoint(x: tipX - 6, y: box.minY)); tip.addLine(to: CGPoint(x: tipX, y: box.minY - 6)); tip.addLine(to: CGPoint(x: tipX + 6, y: box.minY))
        } else {
            tip.move(to: CGPoint(x: tipX - 6, y: box.maxY)); tip.addLine(to: CGPoint(x: tipX, y: box.maxY + 6)); tip.addLine(to: CGPoint(x: tipX + 6, y: box.maxY))
        }
        tip.closeSubpath()
        p.addPath(tip)
        t.drawLayer { l in
            l.addFilter(.shadow(color: .black.opacity(dark ? 0.5 : 0.18), radius: 6, y: 2))
            l.fill(p, with: .color(Palette.card))
        }
        let dotR: CGFloat = 4
        t.fill(Path(ellipseIn: CGRect(x: box.minX + 10 - dotR, y: box.midY - dotR, width: 2 * dotR, height: 2 * dotR)), with: .color(Palette.mapColor(a.color)))
        t.draw(title, at: CGPoint(x: box.minX + 20, y: box.midY), anchor: .leading)
        let ring = Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6))
        t.fill(ring, with: .color(Palette.ink))
        t.stroke(ring, with: .color(.white), lineWidth: 1.2)
    }
}

// MARK: - Static map (cards, lessons)

struct WineMapView: View {
    let mapID: String
    var highlight: Set<String> = []
    var pins: [String] = []
    var showLabels = true
    var showCities = true
    var labelScale: CGFloat = 1
    /// Fill the given frame, centered on the wine areas (cards); otherwise keep the map's own aspect ratio.
    var fill = false
    var autoCallout = true
    /// Card thumbnail: shows the whole country with clean colors.
    var thumbnail = false
    /// Atlas country cards only: crop the surrounding grey/sea even tighter.
    var tightThumb = false
    /// Atlas hero cards: framed on the wine areas (not the whole country), like the opened map but smaller.
    var wineFrame = false
    /// Lesson map: zoom onto the highlighted areas; everything else as outlines.
    var focusOnly = false
    /// Quiz map: the whole map, only the highlighted area visible.
    var solo = false
    var onSelect: ((String) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @State private var tapped: String? = nil
    /// Thumbnails decode their map in the background; this holds it once it is ready.
    @State private var loaded: MapGeometry? = nil
    @State private var loadFailed = false

    private var geometry: MapGeometry? {
        guard thumbnail else { return MapGeometry.get(mapID) }
        if let l = loaded, l.map.id == mapID { return l }
        return MapGeometry.cached(mapID)
    }

    private func layout(_ g: MapGeometry, _ size: CGSize) -> (zoom: CGFloat, offset: CGSize) {
        if thumbnail { return g.thumbLayout(size: size, tight: tightThumb, wine: wineFrame) }
        guard fill else { return (1, .zero) }
        let focusRect: CGRect? = {
            if !focusOnly, pins.isEmpty, let r = g.zoneRect(for: highlight) { return r }
            let hl = g.areas.filter { highlight.contains($0.id) && (focusOnly || $0.level == 0) }
            guard !hl.isEmpty, pins.isEmpty else { return nil }
            return hl.map { $0.path.boundingRect }.reduce(CGRect.null) { $0.union($1) }
        }()
        if focusOnly, !solo, let f = focusRect {
            return g.fitLayout(size: size, target: f.insetBy(dx: -f.width * 0.25 - 40, dy: -f.height * 0.25 - 40))
        }
        return g.fitLayout(size: size, target: focusRect)
    }

    var body: some View {
        if let g = geometry {
            let canvas = Canvas { ctx, size in
                let (zoom, offset) = layout(g, size)
                var r = MapRenderer(g: g)
                r.zoom = zoom
                r.lodBase = zoom
                r.offset = offset
                r.highlight = highlight
                r.selected = tapped
                r.autoCallout = autoCallout
                r.showLabels = showLabels && pins.isEmpty
                r.showCities = showCities
                r.labelScale = labelScale
                r.dark = scheme == .dark
                r.thumb = thumbnail
                r.focusOnly = (focusOnly || solo) && !highlight.isEmpty
                r.solo = solo
                r.hideNumbers = !highlight.isEmpty && pins.isEmpty && onSelect == nil
                let deepest = g.areas.filter { highlight.contains($0.id) }.map(\.level).max() ?? 0
                r.forcedLevel = deepest
                r.draw(in: &ctx, size: size)
                let s = size.width / CGFloat(g.map.w) * zoom
                func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * s + offset.width, y: p.y * s + offset.height) }
                if !pins.isEmpty {
                    for (i, id) in pins.enumerated() {
                        guard let a = g.areas.first(where: { $0.id == id }), id != tapped else { continue }
                        let p = screen(a.centroid)
                        let rr: CGFloat = 8.5
                        let circle = Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: 2 * rr, height: 2 * rr))
                        ctx.fill(circle, with: .color(Palette.mapColor(a.color).mix(with: .black, 0.28)))
                        ctx.stroke(circle, with: .color(.white), lineWidth: 1)
                        ctx.draw(Text("\(i + 1)").font(.system(size: 9.5, weight: .bold).monospacedDigit()).foregroundColor(.white), at: p)
                    }
                    if tapped != nil { r.drawCallout(in: &ctx, size: size) }
                }
            }
            Group {
                if fill { canvas } else { canvas.aspectRatio(CGFloat(g.map.w) / CGFloat(g.map.h), contentMode: .fit) }
            }
            .overlay {
                if let onSelect {
                    GeometryReader { geo in
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { pt in
                                let (zoom, offset) = layout(g, geo.size)
                                var r = MapRenderer(g: g)
                                r.zoom = zoom
                                r.offset = offset
                                let m = r.toMap(pt, size: geo.size)
                                let s = geo.size.width / CGFloat(g.map.w) * zoom
                                func d(_ a: MapGeometry.Area) -> CGFloat {
                                    hypot(a.centroid.x * s + offset.width - pt.x, a.centroid.y * s + offset.height - pt.y)
                                }
                                let pinHit = pins.compactMap { id in g.areas.first { $0.id == id } }.min { d($0) < d($1) }.flatMap { d($0) < 16 ? $0 : nil }
                                if let a = pinHit ?? g.hit(m, maxLevel: 0) ?? g.hit(m, maxLevel: 2) {
                                    Haptics.tap()
                                    if tapped == a.id { onSelect(a.id) } else { withAnimation(.easeOut(duration: 0.15)) { tapped = a.id } }
                                } else {
                                    tapped = nil
                                }
                            }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Map of \(g.map.title)")
        } else if thumbnail && !loadFailed {
            // the sea colour for the moment the map takes to load
            Rectangle().fill(Palette.sea.opacity(0.55))
                .task(id: mapID) {
                    if let g = await MapGeometry.load(mapID) { loaded = g } else { loadFailed = true }
                }
        } else {
            RoundedRectangle(cornerRadius: 12).fill(Palette.cardAlt).frame(height: 160)
                .overlay(Text("Map unavailable").font(.footnote).foregroundStyle(Palette.inkSoft))
        }
    }
}

extension MapGeometry {
    /// How to frame highlighted areas on a map with nested levels: a cru inside its village, a village with its neighbours,
    /// a sub-region or region whole.
    func zoneRect(for ids: Set<String>) -> CGRect? {
        guard !insets.isEmpty, !ids.isEmpty else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: areas.map { ($0.id, $0) })
        var rect: CGRect? = nil
        for a in areas where ids.contains(a.id) {
            var r = a.path.boundingRect
            switch a.level {
            case 3:
                // a vineyard of a kilometre or so: frame it with its neighbours on the slope
                r = r.insetBy(dx: -r.width * 2.5, dy: -r.height * 2.5)
            case 2:
                r = r.insetBy(dx: -r.width * 0.9, dy: -r.height * 0.9)
            default: break
            }
            rect = rect.map { $0.union(r) } ?? r
        }
        return rect
    }

    /// Bounding box of the wine areas (map units); the focus country when there are none.
    var contentBounds: CGRect {
        let a = areas.filter { $0.level == 0 }.map { $0.path.boundingRect }.reduce(CGRect.null) { $0.union($1) }
        if !a.isNull, a.width > 1 { return a }
        let f = focus.boundingRect
        if !f.isNull, f.width > 1 { return f }
        return CGRect(x: 0, y: 0, width: CGFloat(map.w), height: CGFloat(map.h))
    }

    /// Zoom and offset that center `target` (default: the wine areas) and always cover the whole view with map.
    func fitLayout(size: CGSize, target: CGRect? = nil, padding: CGFloat = 0.1, top: CGFloat = 0, bottom: CGFloat = 0, allowContain: Bool = false) -> (zoom: CGFloat, offset: CGSize) {
        let W = CGFloat(map.w), H = CGFloat(map.h)
        guard size.width > 0, size.height > 0 else { return (1, .zero) }
        let t = target ?? contentBounds
        let fit = size.width / W
        let cover = max(size.width / W, size.height / H)
        let band = max(size.height * 0.35, size.height - top - bottom)
        let content = min(size.width * (1 - 2 * padding) / max(1, t.width), band * (1 - 2 * padding) / max(1, t.height))
        let s = min(max(allowContain ? fit : cover, content), cover * (insets.isEmpty ? 10 : 400))
        func axis(_ v: CGFloat, view: CGFloat, content: CGFloat) -> CGFloat {
            if content <= view { return (view - content) / 2 }
            return min(0, max(view - content, v))
        }
        var off = CGSize(width: axis(size.width / 2 - t.midX * s, view: size.width, content: W * s),
                         height: axis(top + band / 2 - t.midY * s, view: size.height, content: H * s))
        if allowContain && H * s <= size.height {
            // the whole map is shorter than the screen: center it in the band between header and card
            off.height = max(0, min(size.height - H * s, top + (band - H * s) / 2))
        }
        return (s / fit, off)
    }

    /// Thumbnail framing: the whole focus country (or the wine areas when they are a small part of a big country), contained.
    func thumbLayout(size: CGSize, tight: Bool = false, wine: Bool = false) -> (zoom: CGFloat, offset: CGSize) {
        let W = CGFloat(map.w), H = CGFloat(map.h)
        guard size.width > 0, size.height > 0 else { return (1, .zero) }
        var t = focus.boundingRect
        let c = contentBounds
        if t.isEmpty || t.width * t.height > c.width * c.height * 6 || wine { t = c }
        let fit = size.width / W
        let pad: CGFloat = tight ? 0.015 : 0.07
        let content = min(size.width * (1 - 2 * pad) / max(1, t.width), size.height * (1 - 2 * pad) / max(1, t.height)) * (tight ? 1.08 : 1)
        // Fit the whole country, but never smaller than the map itself: a map narrower than the card left sea-blue bands
        // down both sides (Germany). A tall country may then lose a sliver top and bottom.
        let s = max(content, max(size.width / W, size.height / H))
        func axis(_ v: CGFloat, view: CGFloat, content: CGFloat) -> CGFloat {
            if content <= view { return (view - content) / 2 }
            return min(0, max(view - content, v))
        }
        let off = CGSize(width: axis(size.width / 2 - t.midX * s, view: size.width, content: W * s),
                         height: axis(size.height / 2 - t.midY * s, view: size.height, content: H * s))
        return (s / fit, off)
    }

    /// The smallest zoom (relative to fitting the width) that still covers the view.
    func coverZoom(size: CGSize) -> CGFloat {
        let W = CGFloat(map.w), H = CGFloat(map.h)
        guard size.width > 0 else { return 1 }
        return max(size.width / W, size.height / H) / (size.width / W)
    }
}

// MARK: - Interactive, zoomable map

struct ZoomableWineMap: View {
    let mapID: String
    var highlight: Set<String> = []
    var focus: String? = nil
    var forcedLevel: Int? = nil
    var deepen = false
    var regionsOnly = false
    var placeNames = false
    /// Two-pane layout: the list sits beside the map, so only the title card above it needs room.
    var wide = false
    var zoomCommand: Int = 0
    var onViewport: ((CGRect) -> Void)? = nil
    @Binding var selected: String?
    @Binding var zoom: CGFloat
    @State private var absZoom: CGFloat = 1
    @State private var lodBase: CGFloat = 1

    @State private var offset: CGSize = .zero
    @State private var baseZoom: CGFloat = 1
    @State private var baseOffset: CGSize = .zero
    @State private var pinchAnchor: CGPoint? = nil
    /// The size the map was last fitted to. Some phones (Display Zoom, odd text sizes) report sizes that wobble by a fraction
    /// of a point on every layout pass; refitting on each one snapped the map back and made pinch, drag and +/- do nothing.
    @State private var fittedSize: CGSize = .zero
    @Environment(\.colorScheme) private var scheme

    private let maxZoom: CGFloat = 14
    /// France and Italy have the most detail, so they can be zoomed one step deeper.
    private var maxFactor: CGFloat { mapID == "france" ? 300 : (mapID == "italy" ? 22 : 12) }

    private func reportViewport(_ size: CGSize, _ g: MapGeometry) {
        guard let cb = onViewport else { return }
        var r = MapRenderer(g: g)
        r.zoom = absZoom; r.lodBase = lodBase; r.offset = offset
        let a = r.toMap(.zero, size: size), b = r.toMap(CGPoint(x: size.width, y: size.height), size: size)
        cb(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)))
    }

    var body: some View {
        GeometryReader { geo in
            if let g = MapGeometry.get(mapID) {
                let size = geo.size
                Canvas { ctx, sz in
                    var r = MapRenderer(g: g)
                    r.zoom = absZoom
                    r.lodBase = lodBase
                    r.offset = offset
                    r.highlight = highlight
                    r.selected = selected
                    r.dark = scheme == .dark
                    r.forcedLevel = forcedLevel
                    r.deepen = deepen
                    r.regionsOnly = regionsOnly
                    r.placeNames = placeNames
                    r.draw(in: &ctx, size: sz)
                }
                .contentShape(Rectangle())
                .gesture(
                    SimultaneousGesture(
                        MagnifyGesture()
                            .onChanged { v in
                                let anchor = CGPoint(x: v.startAnchor.x * size.width, y: v.startAnchor.y * size.height)
                                let newZoom = min(lodBase * maxFactor, max(g.coverZoom(size: size), baseZoom * v.magnification))
                                let k = newZoom / baseZoom
                                absZoom = newZoom
                                offset = clamp(CGSize(width: anchor.x - (anchor.x - baseOffset.width) * k,
                                                      height: anchor.y - (anchor.y - baseOffset.height) * k), size: size, g: g)
                            }
                            .onEnded { _ in baseZoom = absZoom; baseOffset = offset },
                        DragGesture(minimumDistance: 4)
                            .onChanged { v in
                                offset = clamp(CGSize(width: baseOffset.width + v.translation.width,
                                                      height: baseOffset.height + v.translation.height), size: size, g: g)
                            }
                            .onEnded { _ in baseOffset = offset }
                    )
                )
                .onTapGesture(count: 2) { pt in
                    zoomBy(2, at: pt, size: size, g: g)
                }
                .onChange(of: zoomCommand) { old, new in
                    zoomBy(new > old ? 1.8 : 1 / 1.8, at: CGPoint(x: size.width / 2, y: size.height / 2), size: size, g: g)
                }
                .onTapGesture { pt in
                    var r = MapRenderer(g: g)
                    r.zoom = absZoom
                    r.lodBase = lodBase
                    r.offset = offset
                    let m = r.toMap(pt, size: size)
                    r.forcedLevel = forcedLevel
                    r.deepen = deepen
                    r.regionsOnly = regionsOnly
                    if let a = g.hit(m, maxLevel: r.visibleLevel(), exact: true) {
                        Haptics.tap()
                        withAnimation(.easeInOut(duration: 0.2)) { selected = a.id }
                    } else {
                        selected = nil
                    }
                }
                .onAppear { fitInitial(size: size, g: g) }
                .onChange(of: size) { _, new in
                    // only a real change (opening, rotating, folding) refits; rounding wobbles keep the reader's zoom
                    if abs(new.width - fittedSize.width) > 8 || abs(new.height - fittedSize.height) > 8 { fitInitial(size: new, g: g) }
                }
            }
        }
        .clipped()
        .onChange(of: absZoom) { _, v in zoom = v / max(0.01, lodBase) }
        .overlay {
            GeometryReader { geo in
                Color.clear
                    .onChange(of: absZoom) { _, _ in if let g = MapGeometry.get(mapID) { reportViewport(geo.size, g) } }
                    .onChange(of: offset) { _, _ in if let g = MapGeometry.get(mapID) { reportViewport(geo.size, g) } }
                    .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { if let g = MapGeometry.get(mapID) { reportViewport(geo.size, g) } } }
            }
            .allowsHitTesting(false)
        }
    }

    /// Open centered on the wine areas (or the focused one), with the map covering the whole screen.
    private func fitInitial(size: CGSize, g: MapGeometry) {
        guard size.width > 0 else { return }
        fittedSize = size
        // detail levels are measured from the whole-map view
        let (base, _) = g.fitLayout(size: size, padding: 0.14)
        // open wide: the wine areas plus a generous ring of the surrounding country and neighbours
        var c = g.contentBounds
        let f = g.focus.boundingRect
        if !f.isEmpty && f.width * f.height < c.width * c.height * 3 { c = c.union(f) }
        var target: CGRect? = c.insetBy(dx: -c.width * 0.03, dy: -c.height * 0.03)
        // a focused area is selected (callout), but the map still opens on the whole region
        if focus != nil { target = c.insetBy(dx: -c.width * 0.2, dy: -c.height * 0.2) }
        // on the France map the explorer opens on the zone around the place that was asked for
        if let z = g.zoneRect(for: highlight.union(focus.map { [$0] } ?? [])) { target = z }
        // leave room for the header and the bottom card
        // the visible band sits between the header and the list card, with room to spare around the region
        let (z, o) = g.fitLayout(size: size, target: target, padding: 0.04, top: wide ? 130 : 175, bottom: wide ? 30 : 250, allowContain: false)
        absZoom = z; baseZoom = z; lodBase = base
        zoom = z / max(0.01, base)
        offset = clamp(o, size: size, g: g)
        baseOffset = offset
    }

    private func zoomBy(_ k: CGFloat, at pt: CGPoint, size: CGSize, g: MapGeometry) {
        let newZoom = min(lodBase * maxFactor, max(g.coverZoom(size: size), absZoom * k))
        let f = newZoom / absZoom
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            absZoom = newZoom
            offset = clamp(CGSize(width: pt.x - (pt.x - offset.width) * f, height: pt.y - (pt.y - offset.height) * f), size: size, g: g)
        }
        baseZoom = absZoom; baseOffset = offset
    }

    private func contentSize(_ size: CGSize, g: MapGeometry) -> CGSize {
        let fit = size.width / CGFloat(g.map.w)
        return CGSize(width: CGFloat(g.map.w) * fit * absZoom, height: CGFloat(g.map.h) * fit * absZoom)
    }

    private func centeredOffset(size: CGSize, g: MapGeometry) -> CGSize {
        let c = contentSize(size, g: g)
        return CGSize(width: 0, height: (size.height - c.height) / 2)
    }

    private func clamp(_ o: CGSize, size: CGSize, g: MapGeometry) -> CGSize {
        let c = contentSize(size, g: g)
        func axis(_ v: CGFloat, view: CGFloat, content: CGFloat, lo: CGFloat, hi: CGFloat) -> CGFloat {
            if content <= view { return max(0, min(view - content, lo + (view - lo - hi - content) / 2)) }
            return min(0, max(view - content, v))
        }
        return CGSize(width: axis(o.width, view: size.width, content: c.width, lo: 0, hi: 0),
                      height: axis(o.height, view: size.height, content: c.height, lo: wide ? 80 : 130, hi: wide ? 10 : 270))
    }
}

/// Full-screen map with pinch-to-zoom; deeper levels appear as you zoom in.
struct MapExplorer: View {
    let mapID: String
    var highlight: Set<String> = []
    var focus: String? = nil
    /// The level it opens on (snapshot tests); else the deepest.
    var startLayer: Int? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.coverClose) private var coverClose
    @State private var selected: String? = nil
    @State private var zoom: CGFloat = 1
    @State private var openRegion: Region? = nil
    @State private var openGrape: Grape? = nil
    @State private var resetToken = 0
    @State private var layer: Int? = nil
    @State private var zoomCommand = 0
    @State private var listExpanded = false
    @State private var placeNames = true
    @State private var viewport: CGRect? = nil

    @Environment(\.windowWidth) private var pageWidth
    @Environment(\.railColumn) private var railColumn
    private var isWide: Bool { pageWidth >= AdaptiveLayout.twoPaneThreshold }

    var body: some View {
        let _ = Usage.seen("map")
        let g = MapGeometry.get(mapID)
        GeometryReader { geo in
            HStack(spacing: 0) {
                // wide windows: exactly half the screen for the map, half for the text
                mapArea(g).frame(width: isWide ? geo.size.width / 2 : geo.size.width, height: geo.size.height)
                if isWide, let g {
                    sidebar(g).frame(width: geo.size.width / 2, height: geo.size.height).background(Palette.paper.ignoresSafeArea())
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: selected)
        // a phone shows the guide as a sheet; the Duo shows it in the right-hand column (see sidebar)
        .sheet(item: Binding(get: { isWide ? nil : openRegion }, set: { openRegion = $0 })) { r in
            regionGuide(r).plusSheetHost()
        }
        .sheet(item: $openGrape) { g in
            NavigationStack { PlusGate(quota: "grapes", id: g.id) { GrapeDetailView(grape: g) } }.plusSheetHost()
        }
        .plusSheetHost()
        .onAppear {
            if highlight.count == 1 { selected = highlight.first }
            // open on the appellations (the deepest level), with the regions as hatches behind
            if layer == nil, let g = MapGeometry.get(mapID), g.maxLevel > 0 { layer = min(startLayer ?? 2, g.maxLevel) }
        }
    }

    private func regionGuide(_ r: Region) -> some View {
        NavigationStack {
            PlusGate(country: r.gateCountry, reason: "Every country and appellation comes with Jero Plus.") { RegionDetailView(region: r) }
                .navigationDestination(for: Grape.self) { g in PlusGate(quota: "grapes", id: g.id) { GrapeDetailView(grape: g) } }
                .navigationDestination(for: Region.self) { r in PlusGate(country: r.gateCountry, reason: "Every country and appellation comes with Jero Plus.") { RegionDetailView(region: r) } }
        }
        .environment(\.inMapExplorer, true)
    }

    /// Wide windows: a column on the right with what the place is, the selected area, and the list.
    @ViewBuilder private func sidebar(_ g: MapGeometry) -> some View {
        if let r = openRegion {
            ZStack(alignment: .topLeading) {
                regionGuide(r).id(r.id).padding(.top, 40)
                Button { openRegion = nil } label: {
                    Label("Map", systemImage: "chevron.left").font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 7).background(Capsule().fill(Palette.card))
                        .overlay(Capsule().strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
                }
                .foregroundStyle(Palette.wine).padding(.leading, 14).padding(.top, 6)
            }
        } else {
            sidebarList(g)
        }
    }

    @ViewBuilder private func sidebarList(_ g: MapGeometry) -> some View {
        let region = ContentStore.shared.library.regions.first { $0.map == mapID && ($0.id == highlight.first || $0.id == focus) }
            ?? ContentStore.shared.library.regions.first { $0.map == mapID && $0.kind != "country" }
            ?? ContentStore.shared.library.regions.first { $0.map == mapID }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let r = region { aboutCard(r) }
                if let id = selected, let a = g.areas.first(where: { $0.id == id }) {
                    selectedCard(a, g: g)
                }
                let lv = min(g.maxLevel, layer ?? g.level(atRel: zoom))
                MapListCard(mapID: mapID, level: lv, visible: viewport, expanded: .constant(true)) { id in selected = id }
            }
            .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    /// What the place is: summary, grapes, climate and a few facts, so the column is never empty.
    private func aboutCard(_ r: Region) -> some View {
        let grapes = r.grapes.compactMap { ContentStore.shared.grape($0) }
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Eyebrow(r.kind == "country" ? "Country" : r.country, color: Palette.wine)
                Text(r.name).font(.system(size: 26, weight: .bold)).foregroundStyle(Palette.ink)
            }
            Text(rich(r.summary)).font(.system(size: 15)).foregroundStyle(Palette.ink.opacity(0.88)).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if !grapes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Eyebrow("Main grapes")
                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(grapes.prefix(8)) { g in grapeChip(g) }
                    }
                }
            }
            if let c = r.climate, !c.isEmpty {
                fact("sun.max", "Climate", rich(c))
            }
            if let s = ContentStore.shared.soil(r.id) {
                fact("mountain.2", "Soil", rich(s))
            }
            if let c = r.classification, !c.isEmpty {
                fact("rosette", "Quality system", rich(c))
            }
            ForEach(Array(([ContentStore.shared.areaFact(r.id)].compactMap { $0 } + (r.facts ?? [])).prefix(3).enumerated()), id: \.offset) { _, f in
                fact("sparkle", "Good to know", rich(f))
            }
            Button { openRegion = r } label: {
                Label("Open the \(r.name) guide", systemImage: "book")
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.top, 4)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.6), lineWidth: 0.5))
    }

    private func fact(_ icon: String, _ title: String, _ text: AttributedString) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Palette.wine).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.inkSoft)
                Text(text).font(.system(size: 14)).foregroundStyle(Palette.ink.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func mapArea(_ g: MapGeometry?) -> some View {
        ZStack(alignment: .top) {
            Palette.sea.ignoresSafeArea()
            ZoomableWineMap(mapID: mapID, highlight: highlight, focus: highlight.count == 1 ? highlight.first : focus,
                            forcedLevel: layer, regionsOnly: (layer ?? 0) == 0 && (g?.maxLevel ?? 0) > 0, placeNames: placeNames, wide: isWide,
                            zoomCommand: zoomCommand, onViewport: { viewport = $0 }, selected: $selected, zoom: $zoom)
                .id(resetToken)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(edges: isWide ? [] : .all)

            // header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Wine map", color: Palette.wine)
                    Text(g?.map.title ?? "").font(.system(size: 22, weight: .bold)).foregroundStyle(Palette.ink)
                        Text(levelHint).font(.system(size: 11.5)).foregroundStyle(Palette.inkSoft).lineLimit(1).minimumScaleFactor(0.7)
                    if (g?.maxLevel ?? 0) > 0 {
                        HStack(spacing: 4) {
                            // each country's own words (see MapTerms); three steps in France and Italy
                            let terms = MapTerms.for(mapID)
                            modeButton(terms.button(0), 0)
                            modeButton(terms.button(1), 1)
                            if (g?.maxLevel ?? 1) >= 2 { modeButton(terms.button(2), 2) }
                        }
                        .padding(3)
                        .background(Capsule().fill(Palette.cardAlt))
                        .padding(.top, 8)
                        // the smaller places inside the appellations (communes and their names), where they fit
                        if !(g?.insets.isEmpty ?? true) {
                            Button { withAnimation(.easeInOut(duration: 0.2)) { placeNames.toggle() }; Haptics.tap() } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: placeNames ? "checkmark.circle.fill" : "circle").font(.system(size: 11, weight: .semibold))
                                    Text("More details").font(.system(size: 12, weight: .semibold))
                                }
                                .foregroundStyle(placeNames ? Palette.onWine : Palette.ink)
                                .padding(.horizontal, 11).padding(.vertical, 5)
                                .background(Capsule().fill(placeNames ? Palette.wine : Palette.cardAlt))
                            }
                            .padding(.top, 6)
                            .accessibilityLabel(placeNames ? "Hide more details" : "Show more details")
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.focusLand.opacity(0.94)))
                Spacer()
                VStack(spacing: 10) {
                    circleButton("xmark") { if let c = coverClose { c() } else { dismiss() } }
                    if zoom > 1.01 { circleButton("arrow.down.right.and.arrow.up.left") { resetToken += 1; zoom = 1; selected = nil } }
                    Spacer().frame(height: 6)
                    circleButton("plus") { zoomCommand += 1 }
                    circleButton("minus") { zoomCommand -= 1 }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if !isWide { VStack {
                Spacer()
                if let id = selected, let a = g?.areas.first(where: { $0.id == id }) {
                    selectedCard(a, g: g!)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let g {
                    let lv = min(g.maxLevel, layer ?? g.level(atRel: zoom))
                    MapListCard(mapID: mapID, level: lv, visible: viewport, expanded: $listExpanded) { id in selected = id }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }
            }
            // the closed Duo: the tab rail stands in a column on the right; the cards stop before it
            .padding(.trailing, railColumn) }
        }
    }

    private func modeButton(_ title: String, _ value: Int) -> some View {
        let on = (layer ?? 0) == value
        return Button { withAnimation(.easeInOut(duration: 0.2)) { layer = value; selected = nil } } label: {
            Text(title).font(.system(size: 13, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(on ? Palette.onWine : Palette.ink)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Capsule().fill(on ? Palette.wine : .clear))
        }
        .buttonStyle(.plain)
    }

    private var levelHint: String {
        guard let g = MapGeometry.get(mapID) else { return "" }
        let t = MapTerms.for(mapID)
        if g.maxLevel == 0 { return t.line(0) }
        if let l = layer { return t.line(min(l, g.maxLevel)) }
        let zl = g.level(atRel: zoom)
        if zl >= 1 { return t.line(zl) }
        return "\(t.name(0)) · zoom in for \(t.name(1).lowercased())"
    }

    private func circleButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                .frame(width: 42, height: 42)
                .background(Circle().fill(Palette.focusLand.opacity(0.94)))
        }
        .accessibilityLabel(["xmark": "Close map", "plus": "Zoom in", "minus": "Zoom out"][icon] ?? "Show the whole map")
    }

    /// A grape as a button: picture, name and a chevron on a raised capsule; opens the grape's page.
    private func grapeChip(_ g: Grape) -> some View {
        Button { Haptics.tap(); openGrape = g } label: {
            HStack(spacing: 6) {
                GrapeBadge(grape: g, size: 22)
                Text(g.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.wine)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.wine.opacity(0.7))
            }
            .padding(.leading, 5).padding(.trailing, 10).padding(.vertical, 5)
            .background(Capsule().fill(Palette.card))
            .overlay(Capsule().strokeBorder(Palette.wine.opacity(0.35), lineWidth: 1))
            .shadow(color: Palette.wine.opacity(0.12), radius: 3, y: 1.5)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Open \(g.name)")
    }

    private func selectedCard(_ a: MapGeometry.Area, g: MapGeometry) -> some View {
        let parent = a.parent.flatMap { p in g.areas.first { $0.id == p } }
        // its own guide, else the guide of the place it belongs to (a zone or ward opens its valley or district)
        let own = ContentStore.shared.regionForMapArea(a.id)
        let region = own ?? parent.flatMap { ContentStore.shared.regionForMapArea($0.id) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 4).fill(Palette.mapColor(a.color)).frame(width: 6, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    if let p = parent { Eyebrow(p.name) }
                    Text(a.name).font(.system(size: 21, weight: .bold)).foregroundStyle(Palette.ink)
                }
                Spacer()
                Button { selected = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 22)).foregroundStyle(Palette.inkFaint)
                }
                .accessibilityLabel("Close")
            }
            let ownGrapes = own.map { $0.grapes.compactMap { ContentStore.shared.grape($0)?.name }.prefix(3).joined(separator: " · ") }
            let parentGrapes = region?.grapes.compactMap({ ContentStore.shared.grape($0)?.name }).prefix(3).joined(separator: " · ")
            if let gr = [a.grapes, ownGrapes, ContentStore.shared.areaGrapes(a.id), parentGrapes].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                // each grape is a button to its page (owner, 5 Dec: they must look pressable)
                let names = gr.split(whereSeparator: { $0 == "·" || $0 == "," || $0 == ";" })
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(Array(names.prefix(6).enumerated()), id: \.offset) { _, n in
                        if let g = GrapeIndex.shared.match(n) { grapeChip(g) }
                        else {
                            Text(n).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Palette.inkSoft)
                                .padding(.horizontal, 11).padding(.vertical, 7)
                                .background(Capsule().fill(Palette.line.opacity(0.35)))
                        }
                    }
                }
            }
            if let s = ContentStore.shared.soil(a.id) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "mountain.2").font(.system(size: 13)).foregroundStyle(Palette.wine)
                    Text(rich("**Soil:** " + s)).font(.system(size: 14)).foregroundStyle(Palette.ink.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let f = ContentStore.shared.areaFact(a.id) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "sparkle").font(.system(size: 13)).foregroundStyle(Palette.wine)
                    Text(rich(f)).font(.system(size: 14)).foregroundStyle(Palette.ink.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let r = region {
                Text(r.summary).font(.system(size: 14.5)).foregroundStyle(Palette.inkSoft).lineSpacing(2).lineLimit(3)
                Button { openRegion = r } label: {
                    HStack(spacing: 6) {
                        Text(own != nil ? "Open guide" : "Open the \(r.name) guide").font(.system(size: 15, weight: .semibold))
                        Image(systemName: "arrow.right").font(.system(size: 13, weight: .bold))
                    }
                    .foregroundStyle(Palette.wine)
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Palette.card))
        .shadow(color: .black.opacity(0.12), radius: 20, y: 6)
    }
}


/// Numbered key for a map's areas (matches the badges drawn on the map): a tidy two-column list.
struct MapLegend: View {
    let mapID: String
    var level: Int = 0
    var onSelect: ((String) -> Void)? = nil

    var body: some View {
        if let g = MapGeometry.get(mapID) {
            let list = g.numbered(level: level)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10, alignment: .leading), GridItem(.flexible(), spacing: 10, alignment: .leading)],
                      alignment: .leading, spacing: 8) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                    Button { onSelect?(a.id) } label: {
                        HStack(spacing: 8) {
                            Text("\(i + 1)").font(.system(size: 9.5, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Palette.mapColor(a.color).mix(with: .black, 0.28)))
                            Text(a.name).font(.system(size: 13)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(onSelect == nil)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
        }
    }
}

/// Bottom card on the full map: numbered list of the areas shown, collapsible.
struct MapListCard: View {
    let mapID: String
    var level: Int = 0
    /// The part of the map on screen, in map units: only the areas in view are listed, with the numbers drawn on the map.
    var visible: CGRect? = nil
    @Binding var expanded: Bool
    var onSelect: (String) -> Void

    var body: some View {
        if let g = MapGeometry.get(mapID) {
            let nums = g.numbering(level: level)
            let list = g.numbered(level: level).filter { a in
                guard let v = visible else { return true }
                return v.contains(a.centroid)
            }
            let title = MapTerms.for(mapID).name(level)
            VStack(spacing: 0) {
                Capsule().fill(Palette.line).frame(width: 36, height: 4).padding(.top, 8)
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { expanded.toggle() }
                } label: {
                    HStack {
                        Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.75)
                        Text("\(list.count)").font(.system(size: 13).monospacedDigit()).foregroundStyle(Palette.inkFaint)
                        Spacer(minLength: 8)
                        Text("Pinch to zoom").font(.system(size: 12)).foregroundStyle(Palette.inkFaint).lineLimit(1).minimumScaleFactor(0.7)
                        Image(systemName: expanded ? "chevron.down" : "chevron.up").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.inkSoft).padding(.leading, 6)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Hairline()
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { _, a in
                            Button { onSelect(a.id) } label: {
                                HStack(spacing: 12) {
                                    Text("\(nums[a.id] ?? 0)").font(.system(size: 10.5, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                                        .frame(width: 22, height: 22)
                                        .background(Circle().fill(Palette.mapColor(a.color).mix(with: .black, 0.28)))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(a.name).font(.system(size: 15)).foregroundStyle(Palette.ink).lineLimit(1)
                                        if let gr = a.grapes ?? ContentStore.shared.region(a.id)?.grapes.prefix(2).compactMap({ ContentStore.shared.grape($0)?.name }).joined(separator: " · "), !gr.isEmpty {
                                            Text(gr).font(.system(size: 12)).foregroundStyle(Palette.inkSoft).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.inkFaint)
                                }
                                .padding(.horizontal, 16).padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: expanded ? 330 : 150)
            }
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Palette.card))
            .shadow(color: .black.opacity(0.12), radius: 18, y: 4)
        }
    }
}
