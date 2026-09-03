//
//  ExtractImagesView.swift
//  Extract Images — pull every embedded image out of a PDF, preview in a grid,
//  select some/all, then save to Photos or Files.
//

import SwiftUI

private let exRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct ExtractImagesView: View {
    let input: URL
    @Environment(\.dismiss) private var dismiss

    @State private var images: [UIImage] = []
    @State private var selected = Set<Int>()
    @State private var loading = true
    @State private var toast: String?

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        NavStack {
            Group {
                if loading { loadingView }
                else if images.isEmpty { empty }
                else { content }
            }
            .navigationTitle("Extract Images")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !images.isEmpty {
                        Button(selected.count == images.count ? "None" : "All") {
                            selected = selected.count == images.count ? [] : Set(images.indices)
                        }.font(.app(15))
                    }
                }
            }
            .onAppear(perform: load)
            .sheet(item: $shareSheet) { ShareSheet(items: $0.urls.map { $0 as Any }) }
            .overlay(alignment: .bottom) { if let toast { toastView(toast) } }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 14) { ProgressView().scaleEffect(1.3); Text("Scanning for images…").font(.app(14)).foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            PhIcon(PH.image, size: 44).foregroundStyle(.secondary)
            Text("No images found").font(.app(17, weight: .semibold))
            Text("This PDF has no embedded raster images.").font(.app(13)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(40)
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(images.count) image\(images.count == 1 ? "" : "s") · \(selected.count) selected")
                    .font(.app(13)).foregroundStyle(.secondary)
                Spacer()
            }.padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(images.indices, id: \.self) { i in cell(i) }
                }.padding(16)
            }
            Divider()
            actionBar
        }
    }

    private func cell(_ i: Int) -> some View {
        let on = selected.contains(i)
        return ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground))
            Image(uiImage: images[i]).resizable().scaledToFit().padding(4)
            ZStack {
                Circle().fill(on ? exRed : Color.black.opacity(0.25)).frame(width: 22, height: 22)
                if on { PhIcon(PH.save, size: 11).foregroundStyle(.white) }
            }.padding(6)
        }
        .frame(height: 116)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? exRed : Color(.systemGray4), lineWidth: on ? 2 : 0.5))
        .contentShape(Rectangle())
        .onTapGesture { if on { selected.remove(i) } else { selected.insert(i) } }
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            Button { saveToPhotos() } label: {
                barLabel(PH.image, "Save to Photos")
            }.disabled(selected.isEmpty).opacity(selected.isEmpty ? 0.5 : 1)
            Button { shareSelected() } label: {
                barLabel(PH.share, "Share / Files").foregroundStyle(.white)
            }.disabled(selected.isEmpty).opacity(selected.isEmpty ? 0.5 : 1)
                .background(selected.isEmpty ? Color.gray : .blue, in: RoundedRectangle(cornerRadius: 14))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func barLabel(_ glyph: String, _ title: String) -> some View {
        HStack(spacing: 8) { PhIcon(glyph, size: 18); Text(title).font(.app(15, weight: .semibold)) }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func toastView(_ text: String) -> some View {
        Text(text).font(.app(14, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(.black.opacity(0.8), in: Capsule()).padding(.bottom, 90)
    }

    // MARK: actions

    private func load() {
        guard loading else { return }
        ToolService.extractImages(input) { imgs in
            images = imgs; selected = Set(imgs.indices); loading = false
        }
    }

    private func saveToPhotos() {
        for i in selected { UIImageWriteToSavedPhotosAlbum(images[i], nil, nil, nil) }
        showToast("Saved \(selected.count) to Photos")
    }

    private func shareSelected() {
        let dir = FileManager.default.temporaryDirectory
        var urls: [URL] = []
        for i in selected.sorted() {
            guard let data = images[i].pngData() else { continue }
            let u = dir.appendingPathComponent("image-\(i + 1)-\(UUID().uuidString.prefix(4)).png")
            if (try? data.write(to: u)) != nil { urls.append(u) }
        }
        if !urls.isEmpty { shareSheet = ShareItems(urls: urls) }
    }

    private func showToast(_ t: String) {
        toast = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if toast == t { toast = nil } }
    }

    // share-sheet item wrapper (Identifiable)
    @State private var shareSheet: ShareItems?
    struct ShareItems: Identifiable { let id = UUID(); let urls: [URL] }
}
