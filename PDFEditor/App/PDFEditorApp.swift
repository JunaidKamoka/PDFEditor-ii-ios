//
//  PDFEditorApp.swift
//  A SwiftUI PDF editor backed by MuPDF (libmupdf, C/C++).
//

import SwiftUI

@main
struct PDFEditorApp: App {
    init() {
        AppTheme.install()                // Onest on nav/tab chrome
        AppVersionGate.shared.refresh()   // resolve App Store live-version gate early (onboarding rating)
    }
    @State private var showSplash = true
    @AppStorage("onboardingDoneV1") private var onboarded = false
    @AppStorage("appearance") private var appearanceRaw = AppAppearance.system.rawValue
    @State private var showOnboarding = false

    private var appScheme: ColorScheme? { (AppAppearance(rawValue: appearanceRaw) ?? .system).scheme }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            // `-tourDemo`: boot straight into the editor on the sample PDF so the
            // first-run spotlight walkthrough can be exercised without tapping
            // through onboarding (parallels the existing `-editBar` hook).
            if CommandLine.arguments.contains("-tourDemo"), let url = Self.tourDemoURL {
                NavStack { EditorView(documentURL: url) }
                    .appFontEnvironment(17)
                    .preferredColorScheme(.light)
            } else if let stage = Self.onboardStageArg {
                OnboardingView(initialStage: stage) { }   // `-onboard N`: jump to a stage for screenshots
                    .appFontEnvironment(17)
                    .preferredColorScheme(.light)
            } else {
                mainContent
            }
            #else
            mainContent
            #endif
        }
    }

    private var mainContent: some View {
        ZStack {
            RootView()
                .appFontEnvironment(17)        // Onest as the default UI font
                .preferredColorScheme(appScheme)   // Light / Dark / System from Settings
            if showSplash {
                SplashView {
                    withAnimation(.easeInOut(duration: 0.45)) { showSplash = false }
                    if onboarded {
                        // Launch paywall fires once the splash is fully gone.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { AppLaunch.shared.splashDone = true }
                    } else {
                        showOnboarding = true   // first launch → onboarding (no launch paywall yet)
                    }
                }
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView { showOnboarding = false; onboarded = true }
        }
    }

    #if DEBUG
    /// `-onboard N` stage index, if present.
    private static var onboardStageArg: Int? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "-onboard"), i + 1 < a.count else { return nil }
        return Int(a[i + 1])
    }

    /// Sample PDF copied to a writable temp URL, prepared once.
    private static let tourDemoURL: URL? = {
        guard let src = Bundle.main.url(forResource: "sample", withExtension: "pdf") else { return nil }
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("Tour Demo.pdf")
        try? FileManager.default.removeItem(at: dst)
        try? FileManager.default.copyItem(at: src, to: dst)
        return dst
    }()
    #endif
}
