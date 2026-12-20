// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import UIKit

/// The app delegate UIKit asks which ways the window may turn, and where
/// cold-launch Home Screen Quick Actions arrive before `DishScene` binds.
/// `DishScene` reads the device idiom once and gives this delegate its mask
/// immediately (`.allButUpsideDown` on iPhone, `.all` on iPad); before the
/// scene attaches, the window's trait idiom answers when available, defaulting
/// to `.allButUpsideDown` so iPhone never locks to portrait.
@MainActor
public final class OrientationLock: NSObject, UIApplicationDelegate {
    private var followedMask: UIInterfaceOrientationMask?
    private var pendingQuickAction: QuickAction?
    private var onQuickAction: (@MainActor (QuickAction) -> Void)?

    var mask: UIInterfaceOrientationMask {
        followedMask ?? .allButUpsideDown
    }

    override public init() {
        super.init()
    }

    convenience init(idiom: DeviceIdiom) {
        self.init()
        follow(screenOrientation(for: nil, idiom: idiom))
    }

    public func application(_: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if let followedMask {
            return followedMask
        }
        if let window {
            return initialInterfaceMask(for: deviceIdiom(window.traitCollection.userInterfaceIdiom))
        }
        return .allButUpsideDown
    }

    /// Returns a scene configuration attaching `DishSceneDelegate` for warm
    /// Home Screen Quick Actions, and captures any cold-launch shortcut item
    /// on this instance (zero mutable `static var`).
    public func application(
        _: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        _ = receiveShortcutItem(options.shortcutItem)
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = DishSceneDelegate.self
        return configuration
    }

    /// Answers with `orientation`'s mask from now on.
    func follow(_ orientation: ScreenOrientation) {
        followedMask = interfaceMask(orientation)
    }

    /// Binds the scene's quick-action handler and drains any cold-launch
    /// shortcut captured before the scene mounted.
    func bindQuickActionHandler(_ handler: @escaping @MainActor (QuickAction) -> Void) {
        onQuickAction = handler
        if let pending = pendingQuickAction {
            pendingQuickAction = nil
            handler(pending)
        }
    }

    /// Parses and forwards (or buffers) a Home Screen Quick Action item.
    @discardableResult
    func receiveShortcutItem(_ item: UIApplicationShortcutItem?) -> Bool {
        guard let item, let action = quickAction(from: item) else { return false }
        if let onQuickAction {
            onQuickAction(action)
        } else {
            pendingQuickAction = action
        }
        return true
    }
}

/// Window scene delegate returned from `OrientationLock.application(_:configurationForConnecting:options:)`
/// forwarding Home Screen Quick Actions via an injected closure with zero mutable `static var`.
@MainActor
public final class DishSceneDelegate: NSObject, UIWindowSceneDelegate {
    private let forwardsColdLaunch: Bool
    private let deliverShortcut: @MainActor (QuickAction) -> Bool

    override public convenience init() {
        self.init(forwardsColdLaunch: false) { action in
            NotificationCenter.default.post(
                name: .dishQuickAction,
                object: nil,
                userInfo: [QuickAction.userInfoKey: action]
            )
            return true
        }
    }

    init(forwardsColdLaunch: Bool = true, deliverShortcut: @escaping @MainActor (QuickAction) -> Bool) {
        self.forwardsColdLaunch = forwardsColdLaunch
        self.deliverShortcut = deliverShortcut
        super.init()
    }

    public func scene(
        _: UIScene,
        willConnectTo _: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard forwardsColdLaunch else { return }
        _ = handleShortcutItem(connectionOptions.shortcutItem)
    }

    public func windowScene(
        _: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(handleShortcutItem(shortcutItem))
    }

    @discardableResult
    func handleShortcutItem(_ item: UIApplicationShortcutItem?) -> Bool {
        guard let item, let action = quickAction(from: item) else { return false }
        return deliverShortcut(action)
    }
}

/// Parses a UIKit `UIApplicationShortcutItem` into a pure `QuickAction`.
func quickAction(from item: UIApplicationShortcutItem) -> QuickAction? {
    let pcId = item.userInfo?[QuickActionType.pcIdKey] as? String
    return quickAction(type: item.type, pcId: pcId)
}

/// The initial orientation mask for a device before `DishScene` runs.
func initialInterfaceMask(for idiom: DeviceIdiom) -> UIInterfaceOrientationMask {
    interfaceMask(screenOrientation(for: nil, idiom: idiom))
}

/// The window's mask for an orientation.
func interfaceMask(_ orientation: ScreenOrientation) -> UIInterfaceOrientationMask {
    switch orientation {
    case .portrait: .portrait
    case .landscape: .landscape
    case .allButUpsideDown: .allButUpsideDown
    case .any: .all
    }
}

/// The device as Dish lays out for it: an iPad, or an iPhone for every
/// other idiom UIKit names, none of which Dish runs on.
func deviceIdiom(_ idiom: UIUserInterfaceIdiom) -> DeviceIdiom {
    switch idiom {
    case .pad: .pad
    case .phone, .unspecified, .tv, .carPlay, .mac, .vision: .phone
    @unknown default: .phone
    }
}
