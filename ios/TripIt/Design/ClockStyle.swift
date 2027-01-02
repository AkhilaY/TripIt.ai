import UIKit

/// A white clock and battery over the Edits cover. SwiftUI only changes them through a navigation bar, which that page
/// doesn't have, so the window's root controller is asked to answer for them while `light` is on.
@MainActor
enum ClockStyle {
    private static var light = false
    private static var installed = false

    static func set(light on: Bool) {
        guard on != light,
              let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
        if !installed {
            installed = true
            install(on: type(of: root))
        }
        light = on
        UIView.animate(withDuration: 0.2) { root.setNeedsStatusBarAppearanceUpdate() }
    }

    /// Both answers are the controller's own unless `light` is on.
    private static func install(on type: UIViewController.Type) {
        let style = #selector(getter: UIViewController.preferredStatusBarStyle)
        let child = #selector(getter: UIViewController.childForStatusBarStyle)
        guard let styleMethod = class_getInstanceMethod(type, style), let childMethod = class_getInstanceMethod(type, child) else { return }
        typealias Style = @convention(c) (UIViewController, Selector) -> UIStatusBarStyle
        typealias Child = @convention(c) (UIViewController, Selector) -> UIViewController?
        let ownStyle = unsafeBitCast(method_getImplementation(styleMethod), to: Style.self)
        let ownChild = unsafeBitCast(method_getImplementation(childMethod), to: Child.self)
        let newStyle: @convention(block) (UIViewController) -> UIStatusBarStyle = { light ? .lightContent : ownStyle($0, style) }
        let newChild: @convention(block) (UIViewController) -> UIViewController? = { light ? nil : ownChild($0, child) }
        class_replaceMethod(type, style, imp_implementationWithBlock(newStyle), method_getTypeEncoding(styleMethod))
        class_replaceMethod(type, child, imp_implementationWithBlock(newChild), method_getTypeEncoding(childMethod))
    }
}
