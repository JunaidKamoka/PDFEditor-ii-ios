# App font — Onest (the app theme typeface)

**Onest** (SIL Open Font License — free to bundle/ship) is the **one and only**
typeface for all app UI. Open Sans has been removed completely.

## The rule (follow this everywhere)
- **Always** style app text with **`Font.app(_:weight:)`** in SwiftUI, or
  **`AppFont` / `AppTheme`** for UIKit chrome (nav bars, tab bars, bar buttons).
  All of these are defined in `PDFEditor/App/Icons.swift`.
- **Never** use `.font(.system(...))` for text. `.system(size:)` is allowed **only**
  to size SF Symbols (`Image(systemName:)`), never for letters.
- Do **not** introduce any other UI font, and do not hard‑code `"Onest-…"` strings —
  go through `Font.app` / `AppFont` so weight mapping stays in one place.

## Weights — 7 bundled static faces
`Font.app(size, weight:)` maps a SwiftUI weight to the right Onest face:

| `Font.Weight` | Onest face (PostScript name) |
|---|---|
| `.light` / `.thin` / `.ultraLight` | `Onest-Light` |
| `.regular` (default) | `Onest-Regular` |
| `.medium` | `Onest-Medium` |
| `.semibold` | `Onest-SemiBold` |
| `.bold` | `Onest-Bold` |
| `.heavy` | `Onest-ExtraBold` |
| `.black` | `Onest-Black` |

```swift
Text("Save").font(.app(16, weight: .semibold))   // SwiftUI
// UIKit: UIFont(name: AppFont.uiName(for: .bold), size: 17)
```

Onest has **no italic** — if italic UI text is ever truly needed, use SwiftUI's
synthesized `.italic()`.

## Files
- TTFs: `PDFEditor/Resources/Fonts/Onest-{Light,Regular,Medium,SemiBold,Bold,ExtraBold,Black}.ttf`
- Registered in `PDFEditor/Resources/Info.plist` → `UIAppFonts`
- After adding/removing font files, run `xcodegen generate` (the `Fonts` group is an
  explicit file list, not a folder reference).

## Deliberately NOT the app theme (leave these alone)
- **`FontCatalog.swift`** fonts (Arimo, Tinos, Roboto, Carlito, …) are **PDF content**
  fonts the user applies to *document* text — unrelated to app chrome.
- Watermark / page‑number / form‑field **previews** use `.system()` on purpose, to
  mirror how the saved PDF will look (not the app theme).
- The splash logo (“PDF” / “EDITOR”) is brand artwork matching the app icon.
