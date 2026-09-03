//
//  SwipeBackGate.swift
//  Disables the navigation interactive "swipe from left edge to go back"
//  gesture while attached, so editing/drawing near the left edge of a page
//  doesn't accidentally pop back. Re-enables it when removed.
//
//  Usage:  someView.background(SwipeBackGate(disabled: true))
//

import SwiftUI
import UIKit

struct SwipeBackGate: UIViewRepresentable {
    var disabled: Bool

    func makeUIView(context: Context) -> UIView { GateView() }

    func updateUIView(_ uiView: UIView, context: Context) {
        (uiView as? GateView)?.apply(disabled: disabled)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        (uiView as? GateView)?.apply(disabled: false)   // restore on leave
    }

    final class GateView: UIView {
        private var pending = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply(disabled: pending)
        }

        func apply(disabled: Bool) {
            pending = disabled
            navController?.interactivePopGestureRecognizer?.isEnabled = !disabled
        }

        private var navController: UINavigationController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let nav = current as? UINavigationController { return nav }
                if let vc = current as? UIViewController { return vc.navigationController }
                responder = current.next
            }
            return nil
        }
    }
}
