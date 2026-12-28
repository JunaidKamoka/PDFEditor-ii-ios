//
//  WatchRootView.swift
//  The quick-tools list shown on the watch face.
//

import SwiftUI

struct WatchRootView: View {
    @EnvironmentObject var conn: WatchConnectivityManager
    @State private var toast: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { handoff(.scan, "Scan started on iPhone") } label: {
                        ToolRow(symbol: "doc.viewfinder", title: "Scan to PDF", tint: Color("AccentColor"))
                    }
                    NavigationLink { QRGeneratorView() } label: {
                        ToolRow(symbol: "qrcode", title: "QR / Barcode", tint: .indigo)
                    }
                    NavigationLink { RecentsView() } label: {
                        ToolRow(symbol: "clock", title: "Recent Files", tint: .orange)
                    }
                }
                Section {
                    Button { handoff(.merge, "Opening Merge on iPhone") } label: {
                        ToolRow(symbol: "arrow.triangle.merge", title: "Merge PDFs", tint: .blue)
                    }
                    Button { handoff(.compress, "Opening Compress on iPhone") } label: {
                        ToolRow(symbol: "arrow.down.right.and.arrow.up.left", title: "Compress", tint: .green)
                    }
                } header: {
                    Text("Send to iPhone")
                } footer: {
                    if !conn.reachable {
                        Text("iPhone not connected — actions are queued and run when it's nearby.")
                    }
                }
            }
            .navigationTitle("Quick Tools")
            .overlay(alignment: .bottom) { toastView }
        }
    }

    private func handoff(_ action: WatchAction, _ message: String) {
        conn.send(action)
        withAnimation { toast = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation { if toast == message { toast = nil } }
        }
    }

    @ViewBuilder private var toastView: some View {
        if let toast {
            Text(toast)
                .font(.system(size: 13, weight: .medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.black.opacity(0.7), in: Capsule())
                .padding(.bottom, 4)
                .transition(.opacity)
        }
    }
}

/// A single labelled row in the quick-tools list.
struct ToolRow: View {
    let symbol: String
    let title: String
    let tint: Color
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24)
            Text(title).font(.system(size: 15, weight: .medium))
        }
        .padding(.vertical, 2)
    }
}

/// Recent files synced from the iPhone; tapping one asks the phone to open it.
struct RecentsView: View {
    @EnvironmentObject var conn: WatchConnectivityManager
    @State private var opened: String?

    var body: some View {
        List {
            if conn.recents.isEmpty {
                Text("No recent files")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(conn.recents, id: \.self) { name in
                    Button {
                        conn.send(.openFile, file: name)
                        opened = name
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "doc.text").foregroundStyle(Color("AccentColor")).frame(width: 22)
                            Text(name).font(.system(size: 14)).lineLimit(2)
                            if opened == name { Spacer(); Image(systemName: "checkmark").foregroundStyle(.green) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Recents")
        .onAppear { conn.requestRecents() }
    }
}
