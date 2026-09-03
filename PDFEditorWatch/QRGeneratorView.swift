//
//  QRGeneratorView.swift
//  QR generator. watchOS has no CoreImage, so the watch sends the text to the
//  paired iPhone, which renders the code and sends back a PNG.
//

import SwiftUI

struct QRGeneratorView: View {
    @EnvironmentObject var conn: WatchConnectivityManager
    @State private var text = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                preview
                TextField("Text or URL", text: $text)
                    .textContentType(.URL)
                    .onChange(of: text) { _ in conn.qrImage = nil }
                Button {
                    conn.requestQR(text)
                } label: {
                    Label("Generate", systemImage: "qrcode")
                }
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || !conn.reachable)

                if !conn.reachable {
                    Text("Open the app on your iPhone to generate a code.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .navigationTitle("QR Code")
    }

    @ViewBuilder private var preview: some View {
        if conn.qrGenerating {
            ProgressView().frame(maxWidth: .infinity).frame(height: 110)
        } else if let data = conn.qrImage, let img = UIImage(data: data) {
            Image(uiImage: img)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(height: 110)
                .padding(8)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
        } else {
            VStack(spacing: 6) {
                Image(systemName: "qrcode").font(.system(size: 34)).foregroundStyle(.secondary)
                Text("Enter text or a link").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 22)
        }
    }
}
