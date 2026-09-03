//
//  SecurityView.swift
//  Protect a PDF with an AES-256 password (+ permissions) or remove a password.
//  The user types their OWN password into the app's secure field.
//

import SwiftUI

private let acrobatRed3 = Color(red: 0.85, green: 0.13, blue: 0.13)

enum SecurityMode { case protect, unlock }

struct SecurityView: View {
    let input: URL
    let mode: SecurityMode
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var confirm = ""
    @State private var allowPrinting = true
    @State private var allowCopying = true
    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?

    private let q = DispatchQueue(label: "pdf.security", qos: .userInitiated)

    private var canRun: Bool {
        mode == .protect ? (!password.isEmpty && password == confirm) : !password.isEmpty
    }

    var body: some View {
        NavStack {
            Group {
                if running { progressView }
                else if let output { resultView(output) }
                else { form }
            }
            .navigationTitle(mode == .protect ? "Protect PDF" : "Unlock PDF")
            .navigationBarTitleDisplayMode(.inline)
            .reviewOnSuccess(output != nil)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var form: some View {
        Form {
            Section {
                Label { Text(input.lastPathComponent).lineLimit(1) }
                icon: { PhIcon(PH.pdf, size: 18).foregroundStyle(acrobatRed3) }
            }
            if mode == .protect {
                Section("Set a password") {
                    SecureField("Password", text: $password).textContentType(.newPassword)
                    SecureField("Confirm password", text: $confirm).textContentType(.newPassword)
                    if !confirm.isEmpty && password != confirm {
                        Text("Passwords don't match").font(.caption).foregroundStyle(.red)
                    }
                }
                Section("Permissions") {
                    Toggle("Allow printing", isOn: $allowPrinting)
                    Toggle("Allow copying text", isOn: $allowCopying)
                    Text("Encrypted with AES-256. The password is required to open the file.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Section("Enter the PDF's password") {
                    SecureField("Password", text: $password).textContentType(.password)
                    Text("Removes the password so the PDF opens freely.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            Section {
                Button { run() } label: {
                    HStack(spacing: 8) {
                        PhIcon(mode == .protect ? PH.lock : PH.lockOpen, size: 17)
                        Text(mode == .protect ? "Protect" : "Unlock")
                    }
                    .frame(maxWidth: .infinity).font(.app(16, weight: .semibold))
                }
                .disabled(!canRun).listRowBackground(canRun ? acrobatRed3 : Color.gray).foregroundStyle(.white)
            }
        }
    }

    private var progressView: some View {
        VStack(spacing: 16) {
            ProgressView().scaleEffect(1.4)
            Text(mode == .protect ? "Encrypting…" : "Unlocking…").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                PhIcon(mode == .protect ? PH.sign : PH.pdf, size: 38).foregroundStyle(.green)
            }
            Text(mode == .protect ? "Protected!" : "Unlocked!").font(.app(22, weight: .bold))
            if mode == .protect {
                Text("Keep this password safe — it can't be recovered.")
                    .font(.app(13)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 30)
            }
            VStack(spacing: 12) {
                if mode == .unlock {
                    Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", acrobatRed3) }
                }
                Button { _ = library.importFile(from: url); dismiss() } label: { row(PH.folder, "Add to Library", .gray) }
                Button { shareURL = url } label: { row(PH.share, "Share / Save to Files", .blue) }
            }.padding(.horizontal)
            Spacer()
        }
        .padding(.top, 40)
    }

    private func row(_ glyph: String, _ title: String, _ tint: Color) -> some View {
        HStack(spacing: 12) {
            PhIcon(glyph, size: 20).foregroundStyle(.white)
            Text(title).font(.app(16, weight: .semibold)).foregroundStyle(.white)
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(tint, in: RoundedRectangle(cornerRadius: 14))
    }

    private func run() {
        running = true; errorText = nil
        let base = input.deletingPathExtension().lastPathComponent
        let tag = mode == .protect ? "protected" : "unlocked"
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(base)-\(tag)-\(UUID().uuidString.prefix(4)).pdf")
        let pw = password, ap = allowPrinting, ac = allowCopying
        let m = mode, src = input.path
        q.async {
            let ok: Bool
            if m == .protect {
                ok = MuDocument.protectPDF(atPath: src, toPath: out.path,
                                           userPassword: pw, ownerPassword: "",
                                           allowPrinting: ap, allowCopying: ac)
            } else {
                ok = MuDocument.unlockPDF(atPath: src, password: pw, toPath: out.path)
            }
            DispatchQueue.main.async {
                running = false
                if ok { output = out }
                else { errorText = m == .protect ? "Could not protect the file." : "Wrong password, or this PDF isn't locked." }
            }
        }
    }
}
