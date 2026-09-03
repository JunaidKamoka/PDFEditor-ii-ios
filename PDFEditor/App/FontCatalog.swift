//
//  FontCatalog.swift
//  The font families offered in the editor (same set as iLovePDF). Each maps to
//  a bundled TTF that gets EMBEDDED into the PDF, plus an iOS family name used
//  only for on-screen measuring (native Arial/Times/Courier/Helvetica where the
//  metrics match the embedded clone; the registered clone otherwise).
//

import UIKit

/// PDF/PostScript font weights we can detect and (for multi-weight families) preserve.
enum FontWeight: String, CaseIterable {
    case light = "Light", regular = "Regular", medium = "Medium",
         semibold = "SemiBold", bold = "Bold", extrabold = "ExtraBold", black = "Black"

    static let order: [FontWeight] = [.light, .regular, .medium, .semibold, .bold, .extrabold, .black]
    var rank: Int { FontWeight.order.firstIndex(of: self) ?? 1 }
    /// Semibold and up read as "bold" for the editor's B toggle.
    var isBold: Bool { rank >= FontWeight.semibold.rank }

    /// Detect a weight from a font name (subset prefix may already be stripped).
    static func detect(_ name: String) -> FontWeight {
        let n = name.lowercased().replacingOccurrences(of: " ", with: "")
                                 .replacingOccurrences(of: "-", with: "")
        if n.contains("black") || n.contains("heavy")  { return .black }
        if n.contains("extrabold") || n.contains("ultrabold") || n.contains("ultra") { return .extrabold }
        if n.contains("semibold") || n.contains("demibold") || n.contains("demi") { return .semibold }
        if n.contains("bold")   { return .bold }
        if n.contains("medium") { return .medium }
        if n.contains("light") || n.contains("thin") || n.contains("hairline") { return .light }
        return .regular
    }
}

struct FontFamily: Identifiable, Hashable {
    enum Kind { case sans, serif, mono }
    let id: String            // display name (unique)
    let fileBase: String      // bundled TTF basename root, e.g. "Arimo"
    let measureFamily: String // iOS family name for UIFont measuring
    let kind: Kind
    var hasItalic: Bool = true                       // some families ship no italic styles (e.g. Onest)
    var weights: [FontWeight] = [.regular, .bold]    // most families ship only these two
    var display: String { id }

    /// Snap a requested weight to the nearest one this family actually ships.
    func nearest(_ w: FontWeight) -> FontWeight {
        if weights.contains(w) { return w }
        return weights.min(by: { abs($0.rank - w.rank) < abs($1.rank - w.rank) }) ?? .regular
    }

    /// Bundled TTF basename to embed for a weight + style.
    func file(weight: FontWeight, italic: Bool) -> String {
        let w = nearest(weight)
        let it = italic && hasItalic
        if weights == [.regular, .bold] {            // Regular/Bold(+Italic) families
            let bold = (w == .bold)
            let s = bold && it ? "BoldItalic" : bold ? "Bold" : it ? "Italic" : "Regular"
            return "\(fileBase)-\(s)"
        }
        return "\(fileBase)-\(w.rawValue)"           // named-weight families (e.g. Onest), no italics
    }
    func file(bold: Bool, italic: Bool) -> String { file(weight: bold ? .bold : .regular, italic: italic) }

    /// UIFont for measuring/editing. Named-weight families use the exact PostScript
    /// name so the weight is deterministic; others use the metric-matched family + traits.
    func uiFont(weight: FontWeight, italic: Bool, size: CGFloat) -> UIFont {
        let w = nearest(weight)
        if weights != [.regular, .bold], let f = UIFont(name: "\(fileBase)-\(w.rawValue)", size: size) {
            return f
        }
        var traits: UIFontDescriptor.SymbolicTraits = []
        if w.isBold { traits.insert(.traitBold) }
        if italic && hasItalic { traits.insert(.traitItalic) }
        let base = UIFontDescriptor(fontAttributes: [.family: measureFamily])
        let desc = traits.isEmpty ? base : (base.withSymbolicTraits(traits) ?? base)
        return UIFont(descriptor: desc, size: size)
    }
    func uiFont(bold: Bool, italic: Bool, size: CGFloat) -> UIFont {
        uiFont(weight: bold ? .bold : .regular, italic: italic, size: size)
    }
}

enum FontCatalog {
    // The picker list (mirrors iLovePDF). `measureFamily` uses iOS-native fonts
    // where they're metric-compatible with the embedded clone.
    static let families: [FontFamily] = [
        FontFamily(id: "Helvetica",        fileBase: "Arimo",      measureFamily: "Helvetica",        kind: .sans),
        FontFamily(id: "Onest",            fileBase: "Onest",      measureFamily: "Onest",            kind: .sans, hasItalic: false,
                   weights: [.light, .regular, .medium, .semibold, .bold, .extrabold, .black]),
        FontFamily(id: "Arimo",            fileBase: "Arimo",      measureFamily: "Arial",            kind: .sans),
        FontFamily(id: "Liberation Sans",  fileBase: "Arimo",      measureFamily: "Arial",            kind: .sans),
        FontFamily(id: "Roboto",           fileBase: "Roboto",     measureFamily: "Roboto",           kind: .sans),
        FontFamily(id: "Carlito",          fileBase: "Carlito",    measureFamily: "Carlito",          kind: .sans),
        FontFamily(id: "Tinos",            fileBase: "Tinos",      measureFamily: "Times New Roman",  kind: .serif),
        FontFamily(id: "Liberation Serif", fileBase: "Tinos",      measureFamily: "Times New Roman",  kind: .serif),
        FontFamily(id: "Caladea",          fileBase: "Caladea",    measureFamily: "Caladea",          kind: .serif),
        FontFamily(id: "Cousine",          fileBase: "Cousine",    measureFamily: "Courier New",      kind: .mono),
        FontFamily(id: "Liberation Mono",  fileBase: "Cousine",    measureFamily: "Courier New",      kind: .mono),
        FontFamily(id: "Roboto Mono",      fileBase: "RobotoMono", measureFamily: "Roboto Mono",      kind: .mono),
    ]

    static func family(id: String) -> FontFamily {
        families.first { $0.id == id } ?? families[0]
    }

    /// Auto-detect the closest family for a detected PDF font. Name-based first
    /// (flags are unreliable on subset fonts — Monaco reports serif=1, mono=0),
    /// stripping the subset prefix ("AAAAAB+Monaco" -> "Monaco").
    static func match(name: String, serif: Bool, mono: Bool) -> FontFamily {
        let raw = name.contains("+") ? String(name.split(separator: "+").last ?? "") : name
        let n = raw.lowercased()
        func has(_ keys: [String]) -> Bool { keys.contains { n.contains($0) } }

        if has(["onest"]) { return family(id: "Onest") }
        if has(["roboto mono", "robotomono"]) { return family(id: "Roboto Mono") }
        if has(["roboto"]) { return family(id: "Roboto") }
        if has(["courier", "cousine", "monaco", "menlo", "consol", "typewriter", "liberation mono", "mono"]) { return family(id: "Cousine") }
        if has(["cambria", "caladea"]) { return family(id: "Caladea") }
        if has(["calibri", "carlito"]) { return family(id: "Carlito") }
        if has(["liberation serif"]) { return family(id: "Liberation Serif") }
        if has(["times", "tinos", "roman", "georgia", "garamond", "minion", "book antiqua"]) { return family(id: "Tinos") }
        if has(["helvetica neue", "helvetica"]) { return family(id: "Helvetica") }
        if has(["arial", "arimo", "liberation sans"]) { return family(id: "Arimo") }
        if has(["verdana", "tahoma", "segoe", "calibri", "sans"]) { return family(id: "Arimo") }
        // Flags only as a last resort.
        if mono { return family(id: "Cousine") }
        if serif { return family(id: "Tinos") }
        return family(id: "Helvetica")
    }
}
