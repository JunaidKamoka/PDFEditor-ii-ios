//
//  PDFEditorWatchApp.swift
//  PDF Editor — Apple Watch companion. A small set of "quick tools": a standalone
//  QR generator, a glance at recent files, and one-tap handoffs that launch the
//  heavier tools (Scan / Merge / Compress) on the paired iPhone.
//

import SwiftUI

@main
struct PDFEditorWatchApp: App {
    @StateObject private var conn = WatchConnectivityManager.shared
    var body: some Scene {
        WindowGroup {
            WatchRootView().environmentObject(conn)
        }
    }
}
