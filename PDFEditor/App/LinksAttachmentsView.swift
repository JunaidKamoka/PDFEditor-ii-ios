//
//  LinksAttachmentsView.swift
//  Links — list every hyperlink, remove them all (sanitize).
//  Attachments — list / extract / add embedded files.
//

import SwiftUI
import UniformTypeIdentifiers

private let laRed = Color(red: 0.85, green: 0.13, blue: 0.13)

// MARK: - Links

struct LinksView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var links: [MuLink] = []
    @State private var loading = true
    @State private var running = false
    @State private var output: URL?
    @State private var shareURL: URL?

    var body: some View {
        NavStack {
            Group {
                if loading { ProgressView("Scanning links…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if running { prog("Removing…") }
                else if let output { result(output, "Links removed!", PH.share) }
                else if links.isEmpty { empty("No links", "This PDF has no hyperlinks.") }
                else { list }
            }
            .navigationTitle("Links")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .onAppear { if loading { ToolService.links(input) { links = $0; loading = false } } }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    ForEach(Array(links.enumerated()), id: \.offset) { _, l in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(l.uri).font(.app(14)).foregroundStyle(l.uri.hasPrefix("http") ? .blue : .primary)
                                .lineLimit(2).textSelection(.enabled)
                            Text("Page \(l.page + 1)").font(.app(12)).foregroundStyle(.secondary)
                        }
                    }
                } footer: { Text("\(links.count) link\(links.count == 1 ? "" : "s").").font(.app(12)) }
            }
            Divider()
            Button { remove() } label: {
                HStack(spacing: 8) { PhIcon(PH.trash, size: 17); Text("Remove All Links") }
                    .frame(maxWidth: .infinity).font(.app(16, weight: .semibold)).foregroundStyle(.white)
                    .padding(.vertical, 13).background(laRed, in: RoundedRectangle(cornerRadius: 14))
            }.padding(16)
        }
    }

    private func remove() {
        running = true
        ToolService.removeLinks(input) { res in
            running = false
            if case .success(let u) = res { output = u }
        }
    }

    private func result(_ url: URL, _ title: String, _ g: String) -> some View { resultBlock(url, title, library, onOpen, dismiss) { shareURL = $0 } }
    private func prog(_ t: String) -> some View { progBlock(t) }
    private func empty(_ t: String, _ s: String) -> some View { emptyBlock(t, s) }
}

// MARK: - Attachments

struct AttachmentsView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var items: [MuAttachment] = []
    @State private var loading = true
    @State private var running = false
    @State private var output: URL?
    @State private var picking = false
    @State private var shareURL: URL?

    var body: some View {
        NavStack {
            Group {
                if loading { ProgressView("Reading attachments…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if running { progBlock("Saving…") }
                else if let output { resultBlock(output, "Attachment added!", library, onOpen, dismiss) { shareURL = $0 } }
                else { content }
            }
            .navigationTitle("Attachments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) { Button { picking = true } label: { PhIcon(PH.plus, size: 20).foregroundStyle(laRed) } }
            }
            .onAppear { reload() }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { res in
                if case .success(let u) = res { addFile(u) }
            }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    @ViewBuilder private var content: some View {
        if items.isEmpty {
            emptyBlock("No attachments", "Tap + to embed a file into this PDF.")
        } else {
            List {
                ForEach(Array(items.enumerated()), id: \.offset) { _, a in
                    Button { extract(a) } label: {
                        HStack(spacing: 12) {
                            PhIcon(PH.folder, size: 20).foregroundStyle(laRed)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.name).font(.app(15, weight: .medium)).foregroundStyle(.primary)
                                Text(byteString(a.size)).font(.app(12)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            PhIcon(PH.save, size: 16).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func reload() { ToolService.attachments(input) { items = $0; loading = false } }

    private func extract(_ a: MuAttachment) {
        ToolService.extractAttachment(input, index: a.index, name: a.name) { url in
            if let url { shareURL = url }
        }
    }

    private func addFile(_ src: URL) {
        let need = src.startAccessingSecurityScopedResource()
        defer { if need { src.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: src) else { return }
        running = true
        ToolService.addAttachment(input, data: data, name: src.lastPathComponent) { res in
            running = false
            if case .success(let u) = res { output = u }
        }
    }

    private func byteString(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}

// MARK: - Shared blocks

@ViewBuilder
private func progBlock(_ t: String) -> some View {
    VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text(t).foregroundStyle(.secondary) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
}

@ViewBuilder
private func emptyBlock(_ title: String, _ sub: String) -> some View {
    VStack(spacing: 12) {
        PhIcon(PH.folder, size: 44).foregroundStyle(.secondary)
        Text(title).font(.app(17, weight: .semibold))
        Text(sub).font(.app(13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
}

@ViewBuilder
private func resultBlock(_ url: URL, _ title: String, _ library: LibraryModel,
                         _ onOpen: @escaping (PDFFile) -> Void, _ dismiss: DismissAction,
                         _ share: @escaping (URL) -> Void) -> some View {
    VStack(spacing: 18) {
        ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                 PhIcon(PH.save, size: 32).foregroundStyle(.green) }
        Text(title).font(.app(22, weight: .bold))
        VStack(spacing: 12) {
            Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { resRow(PH.editText, "Open in Editor", laRed) }
            Button { _ = library.importFile(from: url); dismiss() } label: { resRow(PH.folder, "Add to Library", .gray) }
            Button { share(url) } label: { resRow(PH.share, "Share / Save to Files", .blue) }
        }.padding(.horizontal)
        Spacer()
    }.padding(.top, 36)
}

private func resRow(_ glyph: String, _ title: String, _ tint: Color) -> some View {
    HStack(spacing: 12) { PhIcon(glyph, size: 20).foregroundStyle(.white)
                          Text(title).font(.app(16, weight: .semibold)).foregroundStyle(.white); Spacer() }
        .padding(.horizontal, 16).padding(.vertical, 14).background(tint, in: RoundedRectangle(cornerRadius: 14))
}
