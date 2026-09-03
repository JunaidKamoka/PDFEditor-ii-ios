//
//  WatchConnectivityManager.swift
//  Watch-side WatchConnectivity client. Receives the recent-files list from the
//  iPhone (application context) and sends quick-tool actions back to it.
//

import Foundation
import WatchConnectivity

@MainActor
final class WatchConnectivityManager: NSObject, ObservableObject {
    static let shared = WatchConnectivityManager()

    @Published var recents: [String] = []
    @Published var reachable = false

    // QR generation is delegated to the phone (watchOS has no CoreImage).
    @Published var qrImage: Data?
    @Published var qrGenerating = false

    private override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        s.delegate = self
        s.activate()
    }

    /// Sends a quick-tool action to the iPhone. When the phone is reachable the
    /// message arrives immediately; otherwise it's queued via `transferUserInfo`,
    /// which wakes the phone app in the background to receive it.
    func send(_ action: WatchAction, file: String? = nil) {
        var payload: [String: Any] = [WatchKey.action: action.rawValue]
        if let file { payload[WatchKey.file] = file }
        let s = WCSession.default
        guard s.activationState == .activated else { return }
        if s.isReachable {
            s.sendMessage(payload, replyHandler: nil) { _ in s.transferUserInfo(payload) }
        } else {
            s.transferUserInfo(payload)
        }
    }

    func requestRecents() { send(.requestRecents) }

    /// Asks the iPhone to render `text` to a QR PNG and publishes the result.
    /// Requires the phone reachable (it's a live request/reply).
    func requestQR(_ text: String) {
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else { qrImage = nil; return }
        qrGenerating = true
        s.sendMessage([WatchKey.action: WatchAction.makeQR.rawValue, WatchKey.text: text],
                      replyHandler: { reply in
            Task { @MainActor in
                self.qrGenerating = false
                self.qrImage = reply[WatchKey.qr] as? Data
            }
        }, errorHandler: { _ in
            Task { @MainActor in self.qrGenerating = false; self.qrImage = nil }
        })
    }

    private func apply(_ context: [String: Any]) {
        if let names = context[WatchKey.recents] as? [String] { recents = names }
    }
}

extension WatchConnectivityManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        let ctx = session.receivedApplicationContext
        let reachable = session.isReachable
        Task { @MainActor in
            self.reachable = reachable
            self.apply(ctx)
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        Task { @MainActor in self.apply(context) }
    }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in self.reachable = reachable }
    }
}
