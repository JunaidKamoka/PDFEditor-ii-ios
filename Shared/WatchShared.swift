//
//  WatchShared.swift
//  Shared between the iOS app and the watchOS companion — the contract for the
//  WatchConnectivity messages they exchange. Keep this dependency-free so it
//  compiles cleanly on both platforms.
//

import Foundation

/// A quick-tool action the Watch asks the iPhone to perform. The watch can't run
/// MuPDF, so the heavier tools are handed off to the phone; only `requestRecents`
/// flows the other way as a pull.
enum WatchAction: String {
    case scan        // start a document scan on the phone
    case merge       // open the Merge tool on the phone
    case compress    // open the Compress tool on the phone
    case openFile    // open a recent file (identified by name) on the phone
    case makeQR      // generate a QR image (watchOS lacks CoreImage) — phone replies with PNG
    case requestRecents
}

/// Keys used in the WatchConnectivity message / application-context dictionaries.
enum WatchKey {
    static let action  = "action"   // WatchAction.rawValue (String)
    static let file    = "file"     // file name (String) — for .openFile
    static let text    = "text"     // text to encode (String) — for .makeQR
    static let qr      = "qr"       // QR PNG bytes (Data) — reply to .makeQR
    static let recents = "recents"  // [String] recent file names (iPhone → Watch)
}
