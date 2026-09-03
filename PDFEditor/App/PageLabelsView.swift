//
//  PageLabelsView.swift
//  Page Labels — give pages custom numbering (decimal, Roman, letters) with a
//  prefix and start value, e.g. "i, ii, iii" or "A-1, A-2".
//

import SwiftUI

private let plRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct PageLabelsView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var styleIdx = 0
    @State private var prefix = ""
    @State private var start = 1
    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?

    // (label, style char code, sample)
    private let styles: [(String, Int, [String])] = [
        ("Decimal", Int(Character("D").asciiValue!), ["1", "2", "3"]),
        ("Roman lower", Int(Character("r").asciiValue!), ["i", "ii", "iii"]),
        ("Roman upper", Int(Character("R").asciiValue!), ["I", "II", "III"]),
        ("Letters lower", Int(Character("a").asciiValue!), ["a", "b", "c"]),
        ("Letters upper", Int(Character("A").asciiValue!), ["A", "B", "C"])
    ]

    private var sample: String {
        styles[styleIdx].2.map { prefix + $0 }.joined(separator: ", ") + ", …"
    }

    var body: some View {
        NavStack {
            Group {
                if running { progress }
                else if let output { resultView(output) }
                else { form }
            }
            .navigationTitle("Page Labels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var form: some View {
        Form {
            Section("Numbering style") {
                Picker("Style", selection: $styleIdx) {
                    ForEach(0..<styles.count, id: \.self) { Text(styles[$0].0).tag($0) }
                }
            }
            Section("Options") {
                TextField("Prefix (optional, e.g. A-)", text: $prefix).autocorrectionDisabled()
                Stepper("Start at \(start)", value: $start, in: 1...9999)
            }
            Section("Preview") {
                Text(sample).font(.app(16, weight: .medium)).foregroundStyle(plRed)
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            Section {
                Button { apply() } label: { HStack(spacing: 8) { PhIcon(PH.tag, size: 17); Text("Apply Labels") }.frame(maxWidth: .infinity).font(.app(16, weight: .semibold)) }
                    .listRowBackground(plRed).foregroundStyle(.white)
            }
        }
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Applying…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                     PhIcon(PH.textT, size: 32).foregroundStyle(.green) }
            Text("Labels applied!").font(.app(22, weight: .bold))
            VStack(spacing: 12) {
                Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", plRed) }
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

    private func apply() {
        running = true; errorText = nil
        ToolService.setPageLabels(input, style: styles[styleIdx].1, prefix: prefix, start: start) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }
}
