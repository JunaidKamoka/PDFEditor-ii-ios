//
//  PageOrganizerView.swift
//  Organize pages — a thumbnail grid you can drag to reorder, with per-page
//  rotate and delete, then save the rearranged document.
//

import SwiftUI
import UniformTypeIdentifiers

private let orgRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct OrgPage: Identifiable, Equatable {
    let id = UUID()
    let src: Int          // original 0-based page index
    var rotation: Int = 0 // 0/90/180/270
}

/// Lazily renders + caches page thumbnails off the main thread.
final class ThumbStore: ObservableObject {
    @Published var thumbs: [Int: UIImage] = [:]
    private var doc: MuDocument?
    private let q = DispatchQueue(label: "page.organizer.thumbs", qos: .userInitiated)
    private var requested = Set<Int>()

    func open(_ url: URL) { q.async { self.doc = MuDocument(path: url.path) } }

    func request(_ src: Int, width: CGFloat = 220) {
        if thumbs[src] != nil || requested.contains(src) { return }
        requested.insert(src)
        q.async {
            guard let doc = self.doc else { return }
            let size = doc.size(ofPage: src)
            let scale = size.width > 0 ? width / size.width : 0.3
            let img = doc.renderPage(src, scale: scale)
            DispatchQueue.main.async { if let img { self.thumbs[src] = img } }
        }
    }
}

struct PageOrganizerView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = ThumbStore()

    @State private var pages: [OrgPage] = []
    @State private var originalCount = 0
    @State private var dragging: OrgPage?

    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 14)]

    var body: some View {
        NavStack {
            Group {
                if running { progress }
                else if let output { resultView(output) }
                else { grid }
            }
            .navigationTitle("Organize Pages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { apply() } label: { HStack(spacing: 5) { PhIcon(PH.save, size: 15); Text("Save").font(.app(16, weight: .bold)) }.foregroundStyle(orgRed) }
                        .disabled(pages.isEmpty || running)
                }
            }
            .reviewOnSuccess(output != nil)
            .onAppear(perform: load)
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var grid: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(pages.count) of \(originalCount) page\(originalCount == 1 ? "" : "s")")
                    .font(.app(13)).foregroundStyle(.secondary)
                Spacer()
                Text("Drag to reorder").font(.app(12)).foregroundStyle(.tertiary)
            }.padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(pages) { page in
                        cell(page)
                            .onAppear { store.request(page.src) }
                            .onDrag { dragging = page; return NSItemProvider(object: page.id.uuidString as NSString) }
                            .onDrop(of: [.text], delegate: PageDrop(item: page, pages: $pages, dragging: $dragging))
                    }
                }
                .padding(16)
                .animation(.default, value: pages)
            }
        }
    }

    private func cell(_ page: OrgPage) -> some View {
        let idx = pages.firstIndex(of: page).map { $0 + 1 } ?? 0
        return VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.white)
                if let img = store.thumbs[page.src] {
                    Image(uiImage: img).resizable().scaledToFit()
                        .rotationEffect(.degrees(Double(page.rotation)))
                        .padding(6)
                } else { ProgressView() }
            }
            .frame(height: 132)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.systemGray4), lineWidth: 0.5))
            .overlay(alignment: .topLeading) {
                Button { rotate(page) } label: {
                    PhIcon(PH.redo, size: 13).foregroundStyle(.white).padding(6).background(.black.opacity(0.55), in: Circle())
                }.padding(4)
            }
            .overlay(alignment: .topTrailing) {
                Button { delete(page) } label: {
                    PhIcon(PH.trash, size: 13).foregroundStyle(.white).padding(6).background(.red.opacity(0.85), in: Circle())
                }.padding(4)
            }
            Text("\(idx)").font(.app(12, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Saving…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                     PhIcon(PH.grid, size: 34).foregroundStyle(.green) }
            Text("Pages organized!").font(.app(22, weight: .bold))
            VStack(spacing: 12) {
                Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", orgRed) }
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

    // MARK: actions

    private func load() {
        guard pages.isEmpty else { return }
        store.open(input)
        let n = ToolService.pageCount(input)
        originalCount = n
        pages = (0..<n).map { OrgPage(src: $0) }
    }

    private func rotate(_ page: OrgPage) {
        guard let i = pages.firstIndex(of: page) else { return }
        pages[i].rotation = (pages[i].rotation + 90) % 360
    }

    private func delete(_ page: OrgPage) {
        pages.removeAll { $0.id == page.id }
    }

    private func apply() {
        guard !pages.isEmpty else { return }
        running = true; errorText = nil
        ToolService.reorder(input, order: pages.map { $0.src }, rotations: pages.map { $0.rotation }) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }
}

/// Reorders `pages` as a dragged cell hovers over another.
private struct PageDrop: DropDelegate {
    let item: OrgPage
    @Binding var pages: [OrgPage]
    @Binding var dragging: OrgPage?

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging.id != item.id,
              let from = pages.firstIndex(of: dragging),
              let to = pages.firstIndex(of: item) else { return }
        withAnimation {
            pages.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}
