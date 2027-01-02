// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// Which way a window stands.
enum WindowWay {
    case landscape
    case portrait

    func matches(_ frame: CGRect) -> Bool {
        switch self {
        case .landscape: frame.width > frame.height
        case .portrait: frame.height > frame.width
        }
    }
}

/// What the UI tests share on an iPhone and an iPad: the launch, a
/// remembered PC to launch with, an element by its label, a tab wherever the
/// device draws it, an iPad's sidebar, the walk that binds the on-screen
/// gamepad, Diagnostics, and the waits, which end on a state the app
/// reaches, never on a clock of their own.
@MainActor
enum ShellUI {

    /// How long a test gives the app to reach what it asked for: a page, a
    /// sheet, a scan's end. A wait ends the moment it is met, so a runner
    /// several times slower than a Mac costs nothing but its own time.
    static let patience: TimeInterval = 30

    /// How long a state nothing should change is watched: the app's own scan
    /// browses for a few seconds, so one that was not meant to run would
    /// have left its mark well within this.
    static let longerThanAScan: TimeInterval = 15

    /// The switches the Settings tests start from, at a fresh install's
    /// values on every launch: a run that fails between two flips leaves its
    /// switch in the simulator's defaults for the runs after it. The app
    /// reads each switch once, so a flip still holds for the rest of a launch.
    static let freshSwitches = ["-feature_rumble_enabled", "YES", "-steam_bluetooth_enabled", "NO"]

    /// The app with the welcome seen or not and the Local Network primer
    /// seen or not, set through the launch arguments, which `UserDefaults`
    /// reads first; both are pinned on every launch, since a test that scans
    /// marks the primer in the simulator's defaults for the launches after
    /// it. TipKit's hints stay hidden, so no popover covers what a test taps.
    static func launch(
        welcomeCompleted: Bool,
        localNetworkPrimed: Bool = false,
        extraArguments: [String] = [],
        environment: [String: String] = [:]
    ) -> XCUIApplication {
        let app = XCUIApplication()
        let onboarding = ["-onboarding_welcome_completed", welcomeCompleted ? "YES" : "NO"]
        let primer = ["-local_network_primed", localNetworkPrimed ? "YES" : "NO"]
        app.launchArguments = onboarding + primer + freshSwitches + ["-tips_hidden", "YES"] + extraArguments
        for (key, value) in environment {
            app.launchEnvironment[key] = value
        }
        app.launch()
        return app
    }

    /// A remembered paired satellite as the store keeps its rows (JSON under
    /// `wifi_list`), paired with `withARememberedPCEnvironment` so its key lives
    /// in the UI test harness without touching the simulator Keychain or network.
    static let rememberedName = "Test PC"
    static let remembered =
        #"[{"id":"mid:wave-g3","name":"Test PC","ip":"192.0.2.10","udpPort":9876,"pairPort":9443,"httpPort":9443,"machineId":"wave-g3"}]"#
    static let testPairingKey = String(repeating: "a1", count: 32)

    /// The launch arguments that list the remembered PC, so setup's pick
    /// step and the Connections tab offer it.
    static let withARememberedPC = ["-wifi_list", plistData(remembered)]

    /// Environment pairing `mid:wave-g3` in memory and suppressing offline auto-reconnect.
    static let withARememberedPCEnvironment: [String: String] = [
        "DISH_UI_TEST_PAIRING_KEYS": #"{"mid:wave-g3":"\#(testPairingKey)"}"#,
        "DISH_UI_TEST_SUPPRESS_AUTORECONNECT": "1"
    ]

    /// An old-style property list's data, which the argument domain reads:
    /// the bytes in hex between angle brackets.
    static func plistData(_ text: String) -> String {
        "<" + Data(text.utf8).map { String(format: "%02x", $0) }.joined() + ">"
    }

    /// Any element labelled `label`, whatever SwiftUI made of it.
    static func element(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Any element whose label starts with `label`: a row whose children are
    /// combined reads its name first.
    static func element(startingWith label: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }

    /// A tab's button: in the tab bar on an iPhone, and in the bar along the
    /// top on an iPad, which XCUITest does not see as a tab bar.
    static func tab(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    /// A tab as a row of an iPad's sidebar.
    static func sidebarTab(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.cells.matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    /// Opens an iPad's tabs into their sidebar from the bar along the top,
    /// unless iPadOS kept the sidebar open from an earlier launch.
    static func openTheSidebar(in app: XCUIApplication) {
        XCTAssertTrue(element("Add a binding", in: app).waitForExistence(timeout: patience))
        let alreadyOpen = sidebarTab("Controllers", in: app).exists
        guard !alreadyOpen else { return }
        let toggle = app.buttons.matching(NSPredicate(format: "label == %@", "Toggle sidebar")).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: patience))
        toggle.tap()
    }

    /// Settings › Diagnostics, which lists the app's facts, the Local
    /// Network's status among them: not asked yet until a scan has run.
    static func openDiagnostics(in app: XCUIApplication) {
        let settings = tab("Settings", in: app)
        XCTAssertTrue(settings.waitForExistence(timeout: patience))
        settings.tap()
        let diagnostics = scrolled(to: element("Diagnostics", in: app), in: app)
        XCTAssertTrue(diagnostics.waitForExistence(timeout: patience))
        diagnostics.tap()
        XCTAssertTrue(element("Local Network", in: app).waitForExistence(timeout: patience))
    }

    /// Bind the on-screen gamepad to the remembered PC through setup and
    /// return to the new binding card on Home.
    static func bindTheOnScreenGamepad(in app: XCUIApplication) {
        let add = element("Add a binding", in: app)
        XCTAssertTrue(add.waitForExistence(timeout: patience))
        add.tap()
        XCTAssertTrue(element("How do you want to play?", in: app).waitForExistence(timeout: patience))
        let onScreen = scrolled(to: app.staticTexts["On-screen gamepad"].firstMatch, in: app)
        onScreen.tap()
        if element("Let Dish find your PC", in: app).waitForExistence(timeout: 3),
           let primer = hittableButton("Continue", in: app)
        {
            primer.tap()
        }
        XCTAssertTrue(element("Pick your PC", in: app).waitForExistence(timeout: patience))
        let pc = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(rememberedName), Paired")).firstMatch
        XCTAssertTrue(pc.waitForExistence(timeout: patience), "the remembered PC is on the pick step")
        pc.tap()
        XCTAssertTrue(element("Binding · 3 of 3", in: app).waitForExistence(timeout: patience))
        guard let bind = hittableButton("Bind", in: app) else {
            return XCTFail("hittable Bind button not found on setup review step")
        }
        bind.tap()
        XCTAssertTrue(app.navigationBars["Set up Dish"].waitForNonExistence(timeout: patience), "Setup dismissed after Bind")
    }

    private static func hittableButton(_ label: String, in app: XCUIApplication) -> XCUIElement? {
        let predicate = NSPredicate(format: "label == %@", label)
        let matches = app.buttons.matching(predicate)
        _ = matches.firstMatch.waitForExistence(timeout: patience)
        return matches.allElementsBoundByIndex.last(where: \.isHittable) ?? matches.allElementsBoundByIndex.last
    }

    /// `element` once a few swipes have brought it on screen: a list draws
    /// only the rows it shows, and a pad the simulator sees pushes the ways
    /// in down the input step.
    static func scrolled(to element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        for _ in 0 ..< 4 {
            if element.exists, isReachable(element, in: app) {
                return element
            }
            app.swipeUp()
        }
        return element
    }

    /// Scrolls until `element` exists with a non-empty frame inside the safe
    /// vertical band of `app`'s window, without calling `isHittable` (which
    /// aborts on iOS 26 when a SwiftUI `List` `Toggle` reports an invalid
    /// activation point during tab or layout transitions).
    static func scrolledIntoViewport(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        _ = element.waitForExistence(timeout: 3)
        for _ in 0 ..< 6 {
            if element.exists {
                waitForNonEmptyFrame(element, timeout: 3)
                let frame = element.frame
                let windowFrame = app.windows.firstMatch.frame
                if !frame.isNull, !frame.isInfinite, frame.width > 1, frame.height > 1, !windowFrame.isEmpty {
                    let inset = min(110.0, windowFrame.height * 0.16)
                    let topBound = windowFrame.minY + inset
                    let bottomBound = windowFrame.maxY - inset
                    if frame.minY >= topBound, frame.maxY <= bottomBound {
                        return element
                    }
                    if frame.minY < topBound, frame.maxY <= bottomBound {
                        app.swipeDown()
                        continue
                    }
                }
            }
            app.swipeUp()
        }
        return element
    }

    /// Whether `element` has a non-empty frame visibly inside `app`'s window
    /// and is hittable. Guards `isHittable` against iOS 26 XCUITest failures
    /// when an element exists with an empty or off-screen frame mid-layout.
    private static func isReachable(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        if !hasVisibleFrame(element, in: app) {
            guard element.frame.isEmpty else { return false }
            let settled = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in hasVisibleFrame(element, in: app) },
                object: nil
            )
            guard XCTWaiter().wait(for: [settled], timeout: 2) == .completed else {
                return false
            }
        }
        return element.isHittable
    }

    private static func waitForNonEmptyFrame(_ element: XCUIElement, timeout: TimeInterval) {
        guard element.frame.isEmpty else { return }
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                let frame = element.frame
                return !frame.isNull && !frame.isInfinite && frame.width > 1 && frame.height > 1
            },
            object: nil
        )
        _ = XCTWaiter().wait(for: [settled], timeout: timeout)
    }

    static func hasVisibleFrame(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        let frame = element.frame
        guard !frame.isNull, !frame.isInfinite, frame.width > 1, frame.height > 1 else {
            return false
        }
        let windowFrame = app.windows.firstMatch.frame
        guard !windowFrame.isNull, !windowFrame.isEmpty else {
            return false
        }
        let visible = windowFrame.intersection(frame)
        return !visible.isNull && visible.width > 1 && visible.height >= min(frame.height * 0.5, 20)
    }

    /// Whether the window comes to stand `way` in time, as the system turns
    /// it with the device.
    static func window(of app: XCUIApplication, turns way: WindowWay) -> Bool {
        holds(NSPredicate { _, _ in way.matches(app.windows.firstMatch.frame) })
    }

    /// Whether `element` comes to read `value` in time; XCUITest reads a
    /// switch a beat after the tap moved it.
    static func settles(_ element: XCUIElement, to value: String) -> Bool {
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter().wait(for: [reached], timeout: patience) == .completed
    }

    /// Whether `element` is still there once `span` has passed: an inverted
    /// expectation, for a state nothing should change.
    static func stays(_ element: XCUIElement, for span: TimeInterval) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        gone.isInverted = true
        return XCTWaiter().wait(for: [gone], timeout: span) == .completed
    }

    /// Whether `predicate` comes to hold within the patience.
    private static func holds(_ predicate: NSPredicate) -> Bool {
        let held = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter().wait(for: [held], timeout: patience) == .completed
    }
}
