//
//  Icons.swift
//  App icon language: the open-source **Hugeicons** stroke set (24×24 SVGs in the
//  `Hugeicons/` asset-catalog namespace, rendered as tintable template images).
//  `PH.*` are the semantic names the whole app refers to; each maps to a Hugeicon
//  asset. Swap a value here to restyle that icon everywhere — every call site goes
//  through `PhIcon` (SwiftUI) or `phImage` (UIKit tab bars / bar buttons).
//

import SwiftUI
import UIKit

/// Semantic icon names → Hugeicons asset (under the `Hugeicons/` namespace).
enum PH {
    static let house        = "home-01"
    static let folder       = "folder-01"
    static let grid         = "dashboard-square-01"   // squares-four (library grid)
    static let editText     = "text-font"             // Aa (text / font)
    static let highlighter  = "highlighter"
    static let sign         = "signature"
    static let image        = "image-01"
    static let filePlus     = "file-add"
    static let plus         = "add-01"
    static let search       = "search-01"
    static let caretRight   = "arrow-right-02"
    static let caretLeft    = "arrow-left-02"
    static let caretDown    = "arrow-down-02"
    static let minus        = "remove-01"
    static let textT        = "text"                  // T (font / size)
    static let more         = "more-horizontal"       // dots-three
    static let undo         = "undo-02"
    static let redo         = "redo-02"
    static let save         = "download-01"            // save / download
    static let share        = "share-08"               // share-network
    static let profile      = "user-circle"
    static let pdf          = "pdf-02"
    static let eraser       = "eraser"
    static let note         = "note-edit"              // note-pencil
    static let comment      = "comment-01"             // sticky-note comment
    static let polygon      = "polygon"                // multi-point polygon shape
    static let redact       = "incognito"              // redaction (permanently hide content)
    static let draw         = "brush"                  // freehand ink
    static let box          = "square"                 // rectangle
    static let hand         = "hold-04"                // grab / pan
    static let eye          = "view"                   // open eye (Read / view mode)
    static let clock        = "clock-01"               // clock (Recents tab)
    static let underline    = "text-underline"
    static let strike       = "text--strikethrough"
    static let bold         = "text-bold"
    static let italic       = "text-italic"
    static let zoomIn       = "zoom-in-area"
    static let zoomOut      = "zoom-out-area"
    static let alignLeft    = "text-align-left"
    static let palette      = "paint-board"
    static let trash        = "delete-02"
    static let docImage     = "image-01"               // image (banner)
    static let pencil       = "pencil-edit-02"
    static let camera       = "camera-01"
    static let translate    = "translate"              // 文A
    static let circle       = "circle"                 // plain circle / ellipse
    static let scan         = "center-focus"           // capture / viewfinder frame
    static let globe        = "global"
    static let swap         = "exchange-01"
    static let bolt         = "flash"                  // lightning
    static let xCircle      = "cancel-circle"
    static let x            = "cancel-01"              // plain cross / close
    static let copy         = "copy-01"

    // Tool-specific.
    static let compress     = "arrow-shrink-02"        // arrows-in (compress)
    static let bookmark     = "bookmark-01"
    static let fileText     = "file-01"                // file with text
    static let fileDown     = "file-download"          // file extract
    static let gear         = "setting-02"             // settings / properties
    static let table        = "table"
    static let hash         = "grid"                   // number sign / grid (#)
    static let picture      = "image-02"               // image / photo
    static let key          = "key-01"
    static let link         = "link-01"
    static let list         = "left-to-right-list-bullet"
    static let listNum      = "left-to-right-list-number"
    static let lock         = "square-lock-02"         // padlock (closed)
    static let lockOpen     = "square-unlock-02"       // padlock (open)
    static let seal         = "stamp"                  // stamp / seal
    static let sliders      = "preference-horizontal"  // sliders / faders
    static let paperclip    = "attachment-01"
    static let penNib       = "pen-tool-01"
    static let printer      = "printer"
    static let qr           = "qr-code"
    static let shield       = "shield-01"
    static let shieldCheck  = "security-check"         // shield with check
    static let terminal     = "source-code"            // code (</>)
    static let layers       = "layers-01"              // stacked layers (flatten)
    static let columns      = "layout-2-column"        // two columns (split)
    static let selection    = "crop"                   // crop / selection frame
    static let tag          = "tag-01"

    // Added so former SF Symbols share the Hugeicons language.
    static let check        = "tick-02"                // was checkmark
    static let arrowRight   = "arrow-right-02"          // was arrow.right
    static let playFill     = "play"                   // was play.fill
    static let sunMax       = "sun-02"                 // was sun.max
    static let sunMin       = "sun-01"                 // was sun.min
    static let help         = "help-circle"            // was questionmark.circle
    static let expand       = "arrow-expand-01"        // was arrow.up.left.and.arrow.down.right
    static let checkCircle  = "checkmark-circle-02"    // was checkmark.circle.fill (toggle on)

    /// Asset-catalog namespace for all of the above.
    static let namespace = "Hugeicons"
}

// MARK: - App theme font (Onest)
//
// Onest (bundled, SIL Open Font License) is the app's ONE UI typeface. Every piece
// of app chrome — labels, buttons, nav/tab bars, sheets, prompts — renders in Onest.
//
//   ▸ RULE: never use `.font(.system(...))` for app TEXT. Always use
//     `Font.app(_:weight:)` in SwiftUI, or `AppFont`/`AppTheme` in UIKit.
//     `.system(size:)` is allowed ONLY for sizing SF Symbols (Image(systemName:)),
//     never for text.
//
// Seven static weights ship (Light→Black); `Font.app(_:weight:)` maps a SwiftUI
// weight to the matching Onest face. Onest has no italic — use `.italic()` (a
// synthesized slant) on the rare occasion italic UI text is needed.
enum AppFont {
    /// Bundled Onest face (PostScript name) for a SwiftUI weight.
    static func name(for weight: Font.Weight) -> String {
        switch weight {
        case .black:                     return "Onest-Black"
        case .heavy:                     return "Onest-ExtraBold"
        case .bold:                      return "Onest-Bold"
        case .semibold:                  return "Onest-SemiBold"
        case .medium:                    return "Onest-Medium"
        case .light, .thin, .ultraLight: return "Onest-Light"
        default:                         return "Onest-Regular"
        }
    }
    /// Bundled Onest face for a UIKit weight (used for UIKit chrome).
    static func uiName(for weight: UIFont.Weight) -> String {
        switch weight {
        case .black:                     return "Onest-Black"
        case .heavy:                     return "Onest-ExtraBold"
        case .bold:                      return "Onest-Bold"
        case .semibold:                  return "Onest-SemiBold"
        case .medium:                    return "Onest-Medium"
        case .light, .thin, .ultraLight: return "Onest-Light"
        default:                         return "Onest-Regular"
        }
    }
}

extension Font {
    /// A sized app-theme font (Onest). Use for ALL app UI text — never `.system(...)`.
    static func app(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(AppFont.name(for: weight), size: size)
    }
}

extension View {
    /// Applies the app font as the default for all descendant Text that doesn't
    /// override it.
    func appFontEnvironment(_ size: CGFloat = 17) -> some View {
        environment(\.font, .app(size))
    }
}

/// Installs Onest on UIKit chrome (navigation bars, tab bars, bar buttons) so all
/// system-drawn titles and labels use Onest too. Call once at launch.
enum AppTheme {
    static func install() {
        func f(_ size: CGFloat, _ w: UIFont.Weight = .regular) -> UIFont {
            UIFont(name: AppFont.uiName(for: w), size: size) ?? .systemFont(ofSize: size, weight: w)
        }
        let nav = UINavigationBarAppearance()
        nav.configureWithDefaultBackground()
        nav.titleTextAttributes = [.font: f(17, .bold)]
        nav.largeTitleTextAttributes = [.font: f(32, .bold)]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav

        let item = UIBarButtonItemAppearance()
        item.normal.titleTextAttributes = [.font: f(16)]
        UINavigationBar.appearance().standardAppearance.buttonAppearance = item

        let tab = UITabBarItem.appearance()
        tab.setTitleTextAttributes([.font: f(11)], for: .normal)
    }
}

/// A Hugeicons template icon for SwiftUI. Tints with the ambient `foregroundColor`.
struct PhIcon: View {
    let glyph: String
    var size: CGFloat = 22
    init(_ glyph: String, size: CGFloat = 22) { self.glyph = glyph; self.size = size }
    var body: some View {
        Image("\(PH.namespace)/\(glyph)")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
    }
}

/// A Phosphor palette-icon button that opens the *native* iOS color picker
/// (UIColorPickerViewController) and binds the chosen color. Keeps the app's
/// custom icon language while using the full system Grid/Spectrum/Sliders picker.
struct NativeColorPicker: UIViewRepresentable {
    @Binding var color: Color
    var glyph: String = PH.palette
    var size: CGFloat = 22

    func makeUIView(context: Context) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(phImage(glyph, size: size), for: .normal)
        b.tintColor = .label
        b.addTarget(context.coordinator, action: #selector(Coordinator.tap), for: .touchUpInside)
        return b
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        context.coordinator.colorBinding = $color
    }

    func makeCoordinator() -> Coordinator { Coordinator(color: $color) }

    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        var colorBinding: Binding<Color>
        init(color: Binding<Color>) { self.colorBinding = color }

        @objc func tap() {
            let p = UIColorPickerViewController()
            p.selectedColor = UIColor(colorBinding.wrappedValue)
            p.supportsAlpha = false
            p.delegate = self
            topViewController()?.present(p, animated: true)
        }

        func colorPickerViewController(_ vc: UIColorPickerViewController,
                                       didSelect color: UIColor, continuously: Bool) {
            colorBinding.wrappedValue = Color(color)
        }

        private func topViewController() -> UIViewController? {
            let root = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first { $0.isKeyWindow }?.rootViewController
            var top = root
            while let presented = top?.presentedViewController { top = presented }
            return top
        }
    }
}

/// Renders a Hugeicon asset to a template UIImage (for tab bars / UIBarButtonItem).
func phImage(_ glyph: String, size: CGFloat = 24, weight: UIImage.SymbolWeight = .regular) -> UIImage {
    let base = (UIImage(named: "\(PH.namespace)/\(glyph)") ?? UIImage()).withRenderingMode(.alwaysOriginal)
    let target = CGSize(width: size, height: size)
    let img = UIGraphicsImageRenderer(size: target).image { _ in
        base.draw(in: CGRect(origin: .zero, size: target))
    }
    return img.withRenderingMode(.alwaysTemplate)
}
