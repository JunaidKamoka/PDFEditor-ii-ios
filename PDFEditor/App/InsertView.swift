//
//  InsertView.swift
//  Insert Pages — add a blank page or all pages from another PDF at a chosen spot.
//

import SwiftUI
import UniformTypeIdentifiers

private let insRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct InsertView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var pageCount = 0
    @State private var position = 1            // 1-based: insert BEFORE this page (count+1 = end)
    @State private var mode = 0                // 0 blank, 1 from PDF
    @State private var sizeIdx = 0             // 0 match, 1 A4, 2 Letter
    @State private var picking = false
    @State private var insertURL: URL?

    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?

    private let sizes: [(String, CGSize)] = [("Match document", .zero), ("A4", CGSize(width: 595, height: 842)),
                                             ("US Letter", CGSize(width: 612, height: 792))]

    var body: some View {
        NavStack {
            Group {
                if running { progress }
                else if let output { resultView(output) }
                else { form }
            }
            .navigationTitle("Insert Pages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .onAppear { if pageCount == 0 { pageCount = ToolService.pageCount(input); position = pageCount + 1 } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf]) { res in
                if case .success(let f) = res { insertURL = copyIn(f) }
            }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var form: some View {
        Form {
            Section("What to insert") {
                Picker("Type", selection: $mode) { Text("Blank page").tag(0); Text("Another PDF").tag(1) }
                    .pickerStyle(.segmented)
                if mode == 0 {
                    Picker("Page size", selection: $sizeIdx) {
                        ForEach(0..<sizes.count, id: \.self) { Text(sizes[$0].0).tag($0) }
                    }
                } else {
                    Button { picking = true } label: {
                        HStack { PhIcon(PH.folder, size: 18); Text(insertURL?.lastPathComponent ?? "Choose a PDF…").lineLimit(1); Spacer() }
                    }
                }
            }
            Section("Where") {
                Stepper(positionLabel, value: $position, in: 1...(pageCount + 1))
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            Section {
                Button { apply() } label: { HStack(spacing: 8) { PhIcon(PH.filePlus, size: 17); Text("Insert") }.frame(maxWidth: .infinity).font(.app(16, weight: .semibold)) }
                    .disabled(mode == 1 && insertURL == nil)
                    .listRowBackground((mode == 1 && insertURL == nil) ? Color.gray : insRed)
                    .foregroundStyle(.white)
            }
        }
    }

    private var positionLabel: String {
        if position > pageCount { return "At the end (after page \(pageCount))" }
        return position == 1 ? "At the beginning" : "Before page \(position)"
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Inserting…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                     PhIcon(PH.filePlus, size: 32).foregroundStyle(.green) }
            Text("Pages inserted!").font(.app(22, weight: .bold))
            VStack(spacing: 12) {
                Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", insRed) }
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

    private func copyIn(_ src: URL) -> URL? {
        let needs = src.startAccessingSecurityScopedResource()
        defer { if needs { src.stopAccessingSecurityScopedResource() } }
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("insert-\(UUID().uuidString.prefix(6)).pdf")
        return (try? FileManager.default.copyItem(at: src, to: dst)) != nil ? dst : nil
    }

    private func apply() {
        running = true; errorText = nil
        let at = position - 1     // 0-based
        ToolService.insertPages(input, at: at, insertURL: mode == 1 ? insertURL : nil,
                                blank: mode == 0 ? sizes[sizeIdx].1 : .zero) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }
}
