//
//  WatchBridge.swift
//  iPhone-side WatchConnectivity bridge. Pushes the recent-files list to the Watch
//  and routes the Watch's quick-tool actions into the running app via a handler
//  installed by RootView.
//

import Foundation
import UIKit
import WatchConnectivity
import CoreImage
import CoreImage.CIFilterBuiltins

@MainActor
final class WatchBridge: NSObject, ObservableObject {
    static let shared = WatchBridge()

    /// Installed by RootView — performs a Watch-initiated action against the shell.
    /// MainActor-isolated so it can touch `AppShell` / `LibraryModel` directly.
    var onAction: (@MainActor (WatchAction, String?) -> Void)?

    /// An action that arrived before a handler was attached (e.g. the phone app was
    /// launched into the background to receive it) — flushed once a handler exists.
    private var pending: (WatchAction, String?)?
    private var lastRecents: [String] = []
    private var activated = false

    private override init() { super.init() }

    func activate() {
        guard !activated, WCSession.isSupported() else { return }
        activated = true
        let s = WCSession.default
        s.delegate = self
        s.activate()
    }

    /// Attaches the routing handler and flushes any action that arrived earlier.
    func setHandler(_ handler: @escaping @MainActor (WatchAction, String?) -> Void) {
        onAction = handler
        if let (a, f) = pending { pending = nil; handler(a, f) }
    }

    /// Pushes the current recent-file names to the Watch. `updateApplicationContext`
    /// is latched by the system, so it reaches the Watch even when its app is asleep.
    func sendRecents(_ names: [String]) {
        lastRecents = names
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        guard s.activationState == .activated else { return }   // re-sent on activation
        try? s.updateApplicationContext([WatchKey.recents: Array(names.prefix(20))])
    }

    private func dispatch(_ info: [String: Any]) {
        guard let raw = info[WatchKey.action] as? String,
              let action = WatchAction(rawValue: raw) else { return }
        if action == .requestRecents { sendRecents(lastRecents); return }
        if action == .makeQR { return }   // handled in the reply-handler path
        let file = info[WatchKey.file] as? String
        if let onAction { onAction(action, file) } else { pending = (action, file) }
    }

    /// Renders `text` to a QR code PNG (watchOS has no CoreImage, so the phone does it).
    nonisolated static func qrPNG(from text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(trimmed.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg).pngData()
    }
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.sendRecents(self.lastRecents) }   // push once active
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor in self.dispatch(message) }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        if (message[WatchKey.action] as? String) == WatchAction.makeQR.rawValue {
            let data = WatchBridge.qrPNG(from: (message[WatchKey.text] as? String) ?? "")
            replyHandler(data.map { [WatchKey.qr: $0] } ?? [:])
            return
        }
        Task { @MainActor in self.dispatch(message) }
        replyHandler([:])
    }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        Task { @MainActor in self.dispatch(userInfo) }
    }
    // iOS-only delegate requirements (a phone can pair with multiple watches).
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
