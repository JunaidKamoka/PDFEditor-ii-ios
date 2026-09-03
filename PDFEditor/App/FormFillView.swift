//
//  FormFillView.swift
//  Fill Forms — detects interactive AcroForm fields and overlays native inputs
//  (text boxes, checkboxes, dropdowns) right on top of each widget, then writes
//  the values back into the PDF.
//

import SwiftUI

private let ffRed = Color(red: 0.85, green: 0.13, blue: 0.13)
/// OPAQUE light-red field fill — covers the value already baked into the page
/// image so the live control's value doesn't overlap the rendered one.
private let ffFieldBg = Color(red: 0.992, green: 0.933, blue: 0.933)

// pdf_widget_type values
private enum WType { static let button = 1, checkbox = 2, combobox = 3, listbox = 4,
                            radio = 5, signature = 6, text = 7 }

struct FormFillView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var fields: [MuFormField] = []
    @State private var values: [Int: String] = [:]
    @State private var loading = true
    @State private var page = 0
    @State private var pageCount = 0
    @State private var pageImage: UIImage?
    @State private var pageSize = CGSize(width: 612, height: 792)

    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?
    @State private var pickerField: Int?      // combobox/listbox options sheet target
    @FocusState private var focusedField: Int?
    @StateObject private var zoomCtl = ZoomController()

    var body: some View {
        NavStack {
            Group {
                if loading { ProgressView("Finding fields…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if fields.isEmpty { empty }
                else if running { progress }
                else if let output { resultView(output) }
                else { editor }
            }
            .navigationTitle("Fill Form")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !fields.isEmpty && output == nil {
                        Button { apply() } label: { HStack(spacing: 5) { PhIcon(PH.check, size: 15); Text("Done").font(.app(16, weight: .bold)) }.foregroundStyle(ffRed) }
                    }
                }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { focusedField = nil } }
            }
            .reviewOnSuccess(output != nil)
            .onAppear(perform: load)
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
            .alert("Couldn't save the form", isPresented: Binding(
                get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? "Try again.")
            }
        }
        .appSheet(isPresented: Binding(get: { pickerField != nil }, set: { if !$0 { pickerField = nil } })) {
            if let idx = pickerField, let f = fields.first(where: { $0.index == idx }) {
                VStack(spacing: 2) {
                    SheetHeader(title: "Select option")
                    // Scrolls — state/country dropdowns can have dozens of options.
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(f.options ?? [], id: \.self) { opt in
                                SheetActionRow(glyph: values[idx] == opt ? PH.check : PH.list, title: opt, tint: ffRed) {
                                    values[idx] = opt; pickerField = nil
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 360)
                }
            }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            pageArea.frame(maxHeight: .infinity)
            if pageCount > 1 {
                Divider()
                HStack(spacing: 18) {
                    Button { step(-1) } label: { PhIcon(PH.caretLeft, size: 16) }.disabled(page == 0)
                    Text("Page \(page + 1) of \(pageCount)").font(.app(13, weight: .semibold)).monospacedDigit()
                    Button { step(1) } label: { PhIcon(PH.caretRight, size: 16) }.disabled(page >= pageCount - 1)
                }.padding(.vertical, 10).foregroundStyle(.primary)
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    private var pageArea: some View {
        GeometryReader { geo in
            let avail = CGSize(width: geo.size.width - 16, height: geo.size.height - 16)
            let scale = min(avail.width / max(pageSize.width, 1), avail.height / max(pageSize.height, 1))
            let dispW = pageSize.width * scale, dispH = pageSize.height * scale
            // Pinch-zoom + pan so small fields can be filled precisely. Single-finger
            // taps still reach the field controls (delaysContentTouches).
            ZoomableScrollView(contentSize: CGSize(width: dispW, height: dispH),
                               minZoom: 1, maxZoom: 6, controller: zoomCtl) {
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(Color.white).frame(width: dispW, height: dispH)
                    if let pageImage {
                        Image(uiImage: pageImage).resizable().frame(width: dispW, height: dispH)
                    }
                    ForEach(fields.filter { $0.page == page }, id: \.index) { f in
                        fieldOverlay(f, scale: scale)
                    }
                }
                .frame(width: dispW, height: dispH)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(.systemGray4), lineWidth: 0.5))
            }
        }
    }

    @ViewBuilder
    private func fieldOverlay(_ f: MuFormField, scale: CGFloat) -> some View {
        // f.rect is in PDF space (origin BOTTOM-left, y up); the rendered page image
        // is top-left (y down). Flip Y so each widget sits on its field.
        let topY = (pageSize.height - f.rect.maxY) * scale
        let r = CGRect(x: f.rect.minX * scale, y: topY,
                       width: f.rect.width * scale, height: f.rect.height * scale)
        let idx = f.index
        switch f.type {
        case WType.text:
            TextField("", text: binding(idx))
                .font(.system(size: max(9, min(r.height * 0.6, 15))))
                .padding(.horizontal, 3)
                .frame(width: r.width, height: r.height, alignment: .leading)
                .background(ffFieldBg)
                .overlay(Rectangle().stroke(ffRed.opacity(0.5), lineWidth: 1))
                .focused($focusedField, equals: idx)
                .offset(x: r.minX, y: r.minY)
        case WType.checkbox, WType.radio:
            let on = isOn(idx)
            ZStack {
                Rectangle().fill(on ? ffRed : ffFieldBg)   // opaque — hides the baked checkbox
                if on { PhIcon(PH.check, size: max(8, r.height * 0.5)).foregroundStyle(.white) }
            }
            .overlay(Rectangle().stroke(ffRed.opacity(0.6), lineWidth: 1))
            .frame(width: r.width, height: r.height)
            .offset(x: r.minX, y: r.minY)
            .onTapGesture {
                if f.type == WType.radio {
                    // Selecting one option deselects its group siblings (same field name).
                    for s in fields where s.type == WType.radio && s.name == f.name { values[s.index] = "0" }
                    values[idx] = "1"
                } else {
                    values[idx] = on ? "0" : "1"
                }
            }
        case WType.combobox, WType.listbox:
            Button { pickerField = idx } label: {
                HStack(spacing: 2) {
                    Text(values[idx] ?? "").font(.system(size: max(9, min(r.height * 0.55, 14)))).lineLimit(1)
                    Spacer(minLength: 0); PhIcon(PH.caretDown, size: 9)
                }
                .padding(.horizontal, 3)
                .frame(width: r.width, height: r.height)
                .background(ffFieldBg).overlay(Rectangle().stroke(ffRed.opacity(0.5), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .offset(x: r.minX, y: r.minY)
        default: EmptyView()
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            PhIcon(PH.sign, size: 44).foregroundStyle(.secondary)
            Text("No form fields").font(.app(17, weight: .semibold))
            Text("This PDF has no interactive form. Try Fill & Sign to add text and signatures freely.")
                .font(.app(13)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 30)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Saving…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                     PhIcon(PH.sign, size: 34).foregroundStyle(.green) }
            Text("Form filled!").font(.app(22, weight: .bold))
            VStack(spacing: 12) {
                Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", ffRed) }
                Button { _ = library.importFile(from: url); dismiss() } label: { row(PH.folder, "Add to Library", .gray) }
                Button { shareURL = url } label: { row(PH.share, "Share / Save to Files", .blue) }
            }.padding(.horizontal)
            Spacer()
        }.padding(.top, 36)
    }

    private func row(_ glyph: String, _ title: String, _ tint: Color) -> some View {
        HStack(spacing: 12) { PhIcon(glyph, size: 20).foregroundStyle(.white)
                              Text(title).font(.app(16, weight: .semibold)).foregroundStyle(.white); Spacer() }
            .padding(.horizontal, 16).padding(.vertical, 14).background(tint, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: helpers

    private func binding(_ i: Int) -> Binding<String> {
        Binding(get: { values[i] ?? "" }, set: { values[i] = $0 })
    }
    private func isOn(_ i: Int) -> Bool {
        let v = (values[i] ?? "").lowercased()
        return !(v.isEmpty || v == "0" || v == "off" || v == "false")
    }

    private func load() {
        pageCount = ToolService.pageCount(input)
        ToolService.formFields(input) { fs in
            fields = fs
            for f in fs { values[f.index] = f.value }
            loading = false
            renderPage()
        }
    }

    private func step(_ d: Int) {
        let p = page + d
        guard p >= 0, p < pageCount else { return }
        page = p; focusedField = nil; zoomCtl.set(1, animated: false); renderPage()
    }

    private func renderPage() {
        let idx = page
        ToolService.queue.async {
            guard let doc = MuDocument(path: input.path), doc.pageCount > 0 else { return }
            let i = min(max(idx, 0), doc.pageCount - 1)
            let size = doc.size(ofPage: i)
            let scale = size.width > 0 ? 1100 / size.width : 1
            let img = doc.renderPage(i, scale: scale)
            DispatchQueue.main.async { if idx == page { pageImage = img; pageSize = size } }
        }
    }

    private func apply() {
        focusedField = nil; running = true; errorText = nil
        ToolService.fillForm(input, values: values) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }
}
