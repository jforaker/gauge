// Run from the repository root: swift scripts/render-architecture.swift
// Generates docs/architecture-paper.svg, docs/architecture-night.svg,
// docs/architecture-paper.png, and docs/architecture-night.png (2x).
import AppKit
import CoreText

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let fontDir = root.appendingPathComponent("Sources/Gauge/Resources/Fonts")
for file in try FileManager.default.contentsOfDirectory(at: fontDir, includingPropertiesForKeys: nil) where file.pathExtension == "ttf" {
    CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
}

struct ThemePalette {
    let name: String
    let ground: String
    let ink: String
    let inkSoft: String
    let label: String
    let rule: String
    let ruleStrong: String
    let sand: String
    let accent: String
    let ochre: String
    let clay: String
}

let palettes: [ThemePalette] = [
    ThemePalette(
        name: "paper",
        ground: "#F6F5F1",
        ink: "#161616",
        inkSoft: "#4A4843",
        label: "#73706A",
        rule: "#DBDAD7",
        ruleStrong: "#C9C8C5",
        sand: "#D8D3C9",
        accent: "#4A5866",
        ochre: "#7C5D29",
        clay: "#A0583F"
    ),
    ThemePalette(
        name: "night",
        ground: "#111110",
        ink: "#ECEAE4",
        inkSoft: "#B5B2AA",
        label: "#8C8A84",
        rule: "#292928",
        ruleStrong: "#414140",
        sand: "#3A3935",
        accent: "#9AAFC6",
        ochre: "#B29362",
        clay: "#C5876F"
    )
]

func fmt(_ value: CGFloat) -> String {
    let rounded = (Double(value) * 100).rounded() / 100
    if rounded == rounded.rounded() { return String(Int(rounded)) }
    return String(format: "%.2f", rounded)
        .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
}

func svgPathData(for cgPath: CGPath) -> String {
    var out = ""
    cgPath.applyWithBlock { ptr in
        let el = ptr.pointee
        let pts = el.points
        switch el.type {
        case .moveToPoint:
            out += "M\(fmt(pts[0].x)) \(fmt(pts[0].y))"
        case .addLineToPoint:
            out += "L\(fmt(pts[0].x)) \(fmt(pts[0].y))"
        case .addQuadCurveToPoint:
            out += "Q\(fmt(pts[0].x)) \(fmt(pts[0].y)) \(fmt(pts[1].x)) \(fmt(pts[1].y))"
        case .addCurveToPoint:
            out += "C\(fmt(pts[0].x)) \(fmt(pts[0].y)) \(fmt(pts[1].x)) \(fmt(pts[1].y)) \(fmt(pts[2].x)) \(fmt(pts[2].y))"
        case .closeSubpath:
            out += "Z"
        @unknown default:
            break
        }
    }
    return out
}

enum TextTone { case ink, inkSoft, label }

final class PlateBuilder {
    private var rects: [String] = []
    private var circles: [String] = []
    private let inkPaths = CGMutablePath()
    private let inkSoftPaths = CGMutablePath()
    private let labelPaths = CGMutablePath()

    func rect(x: CGFloat? = nil, y: CGFloat? = nil, width: CGFloat, height: CGFloat, fill: String, crisp: Bool = true) {
        var attrs = ""
        if let x { attrs += " x=\"\(fmt(x))\"" }
        if let y { attrs += " y=\"\(fmt(y))\"" }
        attrs += " width=\"\(fmt(width))\" height=\"\(fmt(height))\" fill=\"\(fill)\""
        if crisp { attrs += " shape-rendering=\"crispEdges\"" }
        rects.append("<rect\(attrs)/>")
    }

    func circle(cx: CGFloat, cy: CGFloat, r: CGFloat, fill: String) {
        circles.append("<circle cx=\"\(fmt(cx))\" cy=\"\(fmt(cy))\" r=\"\(fmt(r))\" fill=\"\(fill)\"/>")
    }

    @discardableResult
    func text(_ string: String, fontName: String, size: CGFloat, tracking: CGFloat = 0, x: CGFloat, y: CGFloat, rightAligned: Bool = false, tone: TextTone) -> CGFloat {
        let font = CTFontCreateWithName(fontName as CFString, size, nil)
        let target: CGMutablePath
        switch tone {
        case .ink: target = inkPaths
        case .inkSoft: target = inkSoftPaths
        case .label: target = labelPaths
        }

        if tracking != 0 {
            let chars = Array(string.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: chars.count)
            CTFontGetGlyphsForCharacters(font, chars, &glyphs, chars.count)
            var advances = [CGSize](repeating: .zero, count: chars.count)
            CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, chars.count)
            var totalWidth: CGFloat = 0
            for i in 0..<chars.count {
                totalWidth += advances[i].width + (i < chars.count - 1 ? tracking : 0)
            }
            var cursor = rightAligned ? (x - totalWidth) : x
            for i in 0..<chars.count {
                if glyphs[i] != 0, let gp = CTFontCreatePathForGlyph(font, glyphs[i], nil) {
                    let t = CGAffineTransform(translationX: cursor, y: y).scaledBy(x: 1, y: -1)
                    target.addPath(gp, transform: t)
                }
                cursor += advances[i].width + (i < chars.count - 1 ? tracking : 0)
            }
            return totalWidth
        } else {
            let attr = NSAttributedString(string: string, attributes: [.font: font])
            let line = CTLineCreateWithAttributedString(attr)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let startX = rightAligned ? (x - width) : x
            let runs = CTLineGetGlyphRuns(line) as! [CTRun]
            for run in runs {
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRangeMake(0, count), &glyphs)
                CTRunGetPositions(run, CFRangeMake(0, count), &positions)
                for i in 0..<count {
                    if let gp = CTFontCreatePathForGlyph(font, glyphs[i], nil) {
                        let t = CGAffineTransform(translationX: startX + positions[i].x, y: y - positions[i].y).scaledBy(x: 1, y: -1)
                        target.addPath(gp, transform: t)
                    }
                }
            }
            return width
        }
    }

    func buildSVG(width: Int, height: Int, palette: ThemePalette) -> String {
        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\" viewBox=\"0 0 \(width) \(height)\" role=\"img\">",
            "<title>Architecture of Gauge</title>",
            "<desc>Menu bar status item, popover, in-memory store, GaugeCore, and the Codex, Claude, and Antigravity command-line tools.</desc>"
        ]
        lines.append(contentsOf: rects)
        lines.append(contentsOf: circles)
        lines.append("<path fill=\"\(palette.ink)\" d=\"\(svgPathData(for: inkPaths))\"/>")
        lines.append("<path fill=\"\(palette.inkSoft)\" d=\"\(svgPathData(for: inkSoftPaths))\"/>")
        lines.append("<path fill=\"\(palette.label)\" d=\"\(svgPathData(for: labelPaths))\"/>")
        lines.append("</svg>\n")
        return lines.joined(separator: "\n")
    }
}

func renderPlate(for palette: ThemePalette) -> String {
    let b = PlateBuilder()
    let width: CGFloat = 960
    let height: CGFloat = 1356
    let left: CGFloat = 56
    let right: CGFloat = 904
    let innerLeft: CGFloat = 108

    // Ground
    b.rect(width: width, height: height, fill: palette.ground, crisp: false)

    // Header
    b.text("GAUGE", fontName: "CutiveMono-Regular", size: 34, tracking: 14.28, x: left, y: 84, tone: .ink)
    b.circle(cx: 226.55, cy: 74.28, r: 2.5, fill: palette.accent)
    b.text("SS–04", fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: right, y: 78.5, rightAligned: true, tone: .label)
    b.text("AI USAGE", fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: left, y: 114, tone: .label)
    b.text("From the menu bar to the three provider CLIs.", fontName: "Barlow-Regular", size: 15, x: left, y: 150, tone: .ink)
    b.text("GAUGEAPP  ·  ACCESSORY  ·  FONTS AT LAUNCH", fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: left, y: 176, tone: .label)

    b.rect(x: left, y: 204, width: 848, height: 1, fill: palette.rule)

    // 01 MENU BAR
    b.text("01", fontName: "IBMPlexMono-Light", size: 22, x: left, y: 246, tone: .ink)
    b.text("MENU BAR", fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: innerLeft + 4, y: 242, tone: .label)
    b.text("GaugeStatusController", fontName: "Barlow-Regular", size: 13, x: right, y: 242, rightAligned: true, tone: .inkSoft)

    // Menu bar glyph preview
    b.rect(x: 112, y: 278, width: 36, height: 1, fill: palette.ink)
    b.rect(x: 112, y: 308, width: 36, height: 1, fill: palette.ink)
    for tick in 0..<5 {
        b.rect(x: 112 + CGFloat(tick * 8), y: 286, width: 4, height: 16, fill: palette.ink)
    }
    b.circle(cx: 168, cy: 294, r: 2.5, fill: palette.accent)

    b.text("Template glyph, 22 points. macOS supplies the menu bar color.", fontName: "Barlow-Regular", size: 14, x: 188, y: 280, tone: .ink)
    b.text("The dot beside it follows the lowest reading.", fontName: "Barlow-Regular", size: 14, x: 188, y: 302, tone: .inkSoft)
    b.text("A click opens a transient popover. It does not animate.", fontName: "Barlow-Regular", size: 14, x: 188, y: 324, tone: .inkSoft)

    b.rect(x: left, y: 348, width: 848, height: 1, fill: palette.rule)

    // 02 POPOVER
    b.text("02", fontName: "IBMPlexMono-Light", size: 22, x: left, y: 390, tone: .ink)
    b.text("POPOVER", fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: innerLeft, y: 386, tone: .label)
    b.text("GaugePanel", fontName: "Barlow-Regular", size: 13, x: right, y: 386, rightAligned: true, tone: .inkSoft)

    // Framed schematic popover box with all 3 providers (Codex, Claude, Antigravity)
    let boxX: CGFloat = 108
    let boxY: CGFloat = 416
    let boxW: CGFloat = 796
    let boxH: CGFloat = 152
    b.rect(x: boxX, y: boxY, width: boxW, height: boxH, fill: palette.ground)
    b.rect(x: boxX, y: boxY, width: boxW, height: 1, fill: palette.ruleStrong)
    b.rect(x: boxX, y: boxY + boxH - 1, width: boxW, height: 1, fill: palette.ruleStrong)
    b.rect(x: boxX, y: boxY, width: 1, height: boxH, fill: palette.ruleStrong)
    b.rect(x: boxX + boxW - 1, y: boxY, width: 1, height: boxH, fill: palette.ruleStrong)

    let providers: [(name: String, x: CGFloat, sessionFilled: Int, weeklyFilled: Int)] = [
        ("CODEX", 132, 23, 19),
        ("CLAUDE", 398, 17, 14),
        ("ANTIGRAVITY", 664, 21, 10)
    ]
    let ticksPerMiniBar = 25 // 25 * 2pt + 24 * 2pt = 98pt per window; 98 + 20 + 98 = 216pt per provider
    for p in providers {
        b.text(p.name, fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: p.x, y: 452, tone: .label)
        b.text("SESSION", fontName: "IBMPlexMono-Regular", size: 10, tracking: 1.6, x: p.x, y: 478, tone: .label)
        b.text("WEEKLY", fontName: "IBMPlexMono-Regular", size: 10, tracking: 1.6, x: p.x + 118, y: 478, tone: .label)
        for i in 0..<ticksPerMiniBar {
            let fill = i < p.sessionFilled ? palette.ink : palette.sand
            b.rect(x: p.x + CGFloat(i * 4), y: 490, width: 2, height: 8, fill: fill)
        }
        for i in 0..<ticksPerMiniBar {
            let fill = i < p.weeklyFilled ? palette.ink : palette.sand
            b.rect(x: p.x + 118 + CGFloat(i * 4), y: 490, width: 2, height: 8, fill: fill)
        }
    }

    b.rect(x: 132, y: 516, width: 748, height: 1, fill: palette.rule)
    b.circle(cx: 134, cy: 536.5, r: 2, fill: palette.accent)
    b.text("REFRESHES EVERY 5 MIN", fontName: "IBMPlexMono-Regular", size: 10, tracking: 1.6, x: 146, y: 540, tone: .label)
    b.text("Quit", fontName: "Barlow-Regular", size: 13, x: 880, y: 540, rightAligned: true, tone: .inkSoft)

    b.text("Reset labels advance every thirty seconds. Numerals count in place.", fontName: "Barlow-Regular", size: 14, x: innerLeft, y: 598, tone: .ink)
    b.text("The live dot pulses for 2.4 seconds, and holds still under Reduce Motion.", fontName: "Barlow-Regular", size: 14, x: innerLeft, y: 620, tone: .inkSoft)

    b.rect(x: left, y: 652, width: 848, height: 1, fill: palette.rule)

    // 03 MEMORY
    b.text("03", fontName: "IBMPlexMono-Light", size: 22, x: left, y: 694, tone: .ink)
    b.text("MEMORY", fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: innerLeft + 4, y: 690, tone: .label)
    b.text("UsageStore", fontName: "Barlow-Regular", size: 13, x: right, y: 690, rightAligned: true, tone: .inkSoft)

    let memCols: [(label: String, body: String, x: CGFloat)] = [
        ("LAUNCH", "On open.", 108),
        ("5 MIN", "Repeating timer.", 308),
        ("WAKE", "After sleep.", 508),
        ("MANUAL", "The refresh button.", 708)
    ]
    for col in memCols {
        b.text(col.label, fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: col.x, y: 730, tone: .label)
        b.text(col.body, fontName: "Barlow-Regular", size: 14, x: col.x, y: 752, tone: .ink)
    }
    b.text("All three CLIs are read together. A failed refresh keeps the last reading and its time.", fontName: "Barlow-Regular", size: 14, x: innerLeft, y: 784, tone: .ink)
    b.text("Readings stay in memory. Nothing is written to disk.", fontName: "Barlow-Regular", size: 14, x: innerLeft, y: 806, tone: .inkSoft)

    b.rect(x: left, y: 838, width: 848, height: 1, fill: palette.rule)

    // 04 CORE
    b.text("04", fontName: "IBMPlexMono-Light", size: 22, x: left, y: 880, tone: .ink)
    b.text("CORE", fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: innerLeft, y: 876, tone: .label)
    b.text("GaugeCore", fontName: "Barlow-Regular", size: 13, x: right, y: 876, rightAligned: true, tone: .inkSoft)

    let coreCols: [(label: String, line1: String, line2: String, line3: String?, x: CGFloat)] = [
        ("PROVIDERCLIENT", "JSON lines, in parallel.", "25 second limit.", nil, 108),
        ("USAGEPARSER", "Codex session, week, or month.", "Claude five-hour and seven-day.", "Antigravity Gemini quotas.", 308),
        ("GAUGETICKLAYOUT", "Two-point ticks and gaps.", "Snapped to the pixel grid.", nil, 508),
        ("GAUGEMOTION", "160 ms ease out.", "The pulse is the only loop.", nil, 708)
    ]
    for col in coreCols {
        b.text(col.label, fontName: "IBMPlexMono-Regular", size: 10, tracking: 1.6, x: col.x, y: 916, tone: .label)
        b.text(col.line1, fontName: "Barlow-Regular", size: 13, x: col.x, y: 938, tone: .ink)
        b.text(col.line2, fontName: "Barlow-Regular", size: 13, x: col.x, y: 958, tone: .inkSoft)
        if let line3 = col.line3 {
            b.text(line3, fontName: "Barlow-Regular", size: 13, x: col.x, y: 978, tone: .inkSoft)
        }
    }

    b.text("GAUGEVERDICT", fontName: "IBMPlexMono-Regular", size: 10, tracking: 1.6, x: innerLeft, y: 1012, tone: .label)
    b.text("The lowest window colors the menu bar dot.", fontName: "Barlow-Regular", size: 13, x: 216, y: 1012, tone: .inkSoft)

    let verdicts: [(x: CGFloat, filled: Int, color: String, word: String, range: String)] = [
        (108, 5, palette.accent, "GOOD", "ABOVE 50%"),
        (373.33, 3, palette.ochre, "FAIR", "20–50%"),
        (638.67, 1, palette.clay, "POOR", "BELOW 20%")
    ]
    for v in verdicts {
        for i in 0..<5 {
            b.circle(cx: v.x + CGFloat(i) * 11, cy: 1040, r: 2, fill: i < v.filled ? v.color : palette.sand)
        }
        let w = b.text(v.word, fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: v.x + 60, y: 1044, tone: .label)
        b.text(v.range, fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: v.x + 60 + w + 12, y: 1044, tone: .inkSoft)
    }

    b.rect(x: left, y: 1072, width: 848, height: 1, fill: palette.rule)

    // 05 OUTSIDE
    b.text("05", fontName: "IBMPlexMono-Light", size: 22, x: left, y: 1114, tone: .ink)
    b.text("OUTSIDE", fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: innerLeft, y: 1110, tone: .label)
    b.text("No network of Gauge’s own", fontName: "Barlow-Regular", size: 13, x: right, y: 1110, rightAligned: true, tone: .inkSoft)

    let outCols: [(label: String, line1: String, line2: String, x: CGFloat, monoLine1: Bool)] = [
        ("LOGIN SHELL", "PATH only.", "Three second limit.", 108, false),
        ("CODEX", "app-server.", "account/rateLimits/read", 308, false),
        ("CLAUDE", "stream-json control.", "get_usage. No prompt.", 508, false),
        ("ANTIGRAVITY", "agy usage --json.", "Gemini model quotas.", 708, false)
    ]
    for col in outCols {
        b.text(col.label, fontName: "IBMPlexMono-Regular", size: 11, tracking: 1.76, x: col.x, y: 1150, tone: .label)
        if col.line1.contains("--") {
            let parts = col.line1.components(separatedBy: "--")
            let w0 = b.text(parts[0] + "-", fontName: "Barlow-Regular", size: 14, x: col.x, y: 1174, tone: .ink)
            b.text("-" + parts[1], fontName: "Barlow-Regular", size: 14, x: col.x + w0 + 1, y: 1174, tone: .ink)
        } else {
            b.text(col.line1, fontName: "Barlow-Regular", size: 14, x: col.x, y: 1174, tone: .ink)
        }
        b.text(col.line2, fontName: "Barlow-Regular", size: 14, x: col.x, y: 1196, tone: .inkSoft)
    }
    b.text("Credentials stay with the CLIs. Gauge does not copy them.", fontName: "Barlow-Regular", size: 14, x: innerLeft, y: 1228, tone: .ink)

    b.rect(x: left, y: 1260, width: 848, height: 1, fill: palette.rule)

    // Footer
    b.text("The delegate builds the store and the status item.", fontName: "Barlow-Regular", size: 13, x: left, y: 1292, tone: .inkSoft)
    b.text("Diagnose and preview read once, then quit.", fontName: "Barlow-Regular", size: 13, x: left, y: 1312, tone: .inkSoft)
    b.text("by Small Currents", fontName: "Barlow-Regular", size: 13, x: right, y: 1310, rightAligned: true, tone: .inkSoft)

    return b.buildSVG(width: Int(width), height: Int(height), palette: palette)
}

for palette in palettes {
    let svg = renderPlate(for: palette)
    let svgURL = root.appendingPathComponent("docs/architecture-\(palette.name).svg")
    try svg.write(to: svgURL, atomically: true, encoding: .utf8)
    print("Wrote \(svgURL.path)")

    guard let data = svg.data(using: .utf8), let image = NSImage(data: data) else {
        fatalError("Failed to rasterize \(svgURL.path)")
    }
    let scale = 2
    let pxW = Int(image.size.width) * scale
    let pxH = Int(image.size.height) * scale
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW,
        pixelsHigh: pxH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: pxW * 4,
        bitsPerPixel: 32
    )!
    bitmap.size = image.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(origin: .zero, size: image.size))
    NSGraphicsContext.restoreGraphicsState()

    let pngURL = root.appendingPathComponent("docs/architecture-\(palette.name).png")
    try bitmap.representation(using: .png, properties: [:])!.write(to: pngURL)
    print("Wrote \(pngURL.path)")
}
