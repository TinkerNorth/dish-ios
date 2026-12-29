// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// The layering, as the compiler cannot state it: which frameworks each
/// module may import. SwiftPM enforces the module dependency graph; this
/// pins the system frameworks, so the pure core stays pure, the engine stays
/// free of UI, and the UI stays free of IO.
final class ImportBoundariesTests: XCTestCase {

    private struct Layer {
        let directory: String
        let allowed: Set<String>
    }

    private static let layers: [Layer] = [
        // CommonCrypto is Apple's C crypto, pure computation: the AES-ECB
        // block primitive the Moonlight pairing prescribes and CryptoKit lacks.
        Layer(directory: "Sources/DishCore", allowed: ["Foundation", "CryptoKit", "CommonCrypto", "CDishSimd"]),
        Layer(directory: "Sources/DishKernel", allowed: ["Foundation", "Observation"]),
        Layer(directory: "Sources/DishTokens", allowed: ["SwiftUI", "UIKit", "AppKit"]),
        Layer(
            directory: "Sources/DishEngine",
            allowed: [
                "Foundation",
                "Observation",
                "os",
                "Synchronization",
                "GameController",
                "CoreBluetooth",
                "CoreHaptics",
                "StoreKit",
                "CoreMotion",
                "Network",
                "Security",
                "CryptoKit",
                "Darwin",
                "VideoToolbox",
                "CoreMedia",
                "CoreVideo",
                "AudioToolbox",
                "AVFoundation",
                "MediaPlayer",
                "CDishSimd",
                "DishCore",
                "DishKernel"
            ]
        ),
        Layer(
            directory: "Sources/DishSharedUI",
            allowed: [
                "Foundation", "SwiftUI", "UIKit", "AVKit", "Metal", "QuartzCore", "CoreVideo", "CoreFoundation",
                "CoreGraphics", "ImageIO", "CryptoKit", "Darwin", "Synchronization", "CDishSimd",
                "DishCore", "DishEngine", "DishKernel", "DishTokens"
            ]
        ),
        Layer(
            directory: "Sources/Dish",
            allowed: [
                "Foundation", "Observation", "SwiftUI", "UIKit", "Metal", "QuartzCore", "CoreVideo",
                "AppIntents", "CoreSpotlight", "TipKit", "MessageUI",
                "DishSharedUI", "DishCore", "DishEngine", "DishKernel", "DishTokens"
            ]
        ),
        Layer(
            directory: "Sources/DishTV",
            allowed: [
                "Foundation", "Observation", "SwiftUI", "UIKit", "AVKit", "AVFoundation",
                "CoreMedia", "CoreVideo", "CoreImage", "CoreGraphics", "GameController", "TVServices",
                "DishSharedUI", "DishCore", "DishEngine", "DishKernel", "DishTokens"
            ]
        ),
        Layer(directory: "App/Sources", allowed: ["SwiftUI", "AppIntents", "Dish"]),
        Layer(directory: "AppTV/Sources", allowed: ["SwiftUI", "DishTV"]),
        Layer(directory: "AppTV/TopShelf", allowed: ["Foundation", "TVServices"])
    ]

    /// The only files of the UI library that may import UIKit: the theme's
    /// dynamic colours, the scene, the app delegate the scene turns the
    /// window through (UIKit asks a delegate for the orientations it allows),
    /// the window's touch watcher and screen dimmer the scene installs, the
    /// mail sheet the scene presents over the window, and the kit's finger
    /// surface (UIKit hands a view its touches the moment they land, several
    /// at once; a SwiftUI gesture waits on arbitration).
    private static let uikitFiles: Set = [
        "Sources/Dish/DishScene.swift", "Sources/Dish/Scene/Orientation.swift",
        "Sources/Dish/Scene/LowPowerScreen.swift", "Sources/Dish/Scene/DiagnosticsMailComposer.swift",
        "Sources/Dish/UI/Kit/Fingers.swift"
    ]
    /// The one file that may import MessageUI: the scene's mail seam, which
    /// presents the compose sheet the diagnostics bundle rides.
    private static let messageUIFile = "Sources/Dish/Scene/DiagnosticsMailComposer.swift"
    /// Where App Intents may be imported: the intents themselves (an intent
    /// is a navigation event), the scene that hands them their router, and
    /// the app target, which App Intents reads the App Shortcuts from.
    private static let appIntentsHomes = ["Sources/Dish/Intents/", "Sources/Dish/DishScene.swift", "App/Sources/"]
    /// Where CoreSpotlight may be imported: `IndexedEntity` definitions and
    /// the scene that syncs `CSSearchableIndex.default()`.
    private static let coreSpotlightHomes = ["Sources/Dish/Intents/", "Sources/Dish/DishScene.swift"]
    /// The only files that may import TipKit: the kit's hint, which draws a
    /// hint as TipKit's popover, and the scene's switch for TipKit itself.
    private static let tipKitFiles: Set = ["Sources/Dish/UI/Kit/HintTip.swift", "Sources/Dish/Scene/TipKitTips.swift"]
    private static let kit = "Sources/Dish/UI/Kit"
    /// The one kit file over UIKit: the touch surface the play controls read
    /// their fingers from.
    private static let fingerSurface = "Sources/Dish/UI/Kit/Fingers.swift"

    func testEveryLayerHasSources() {
        for layer in Self.layers {
            XCTAssertFalse(RepoFiles.swiftFiles(under: layer.directory).isEmpty, "no sources under \(layer.directory)")
        }
    }

    func testEachLayerImportsOnlyItsAllowedModules() throws {
        for layer in Self.layers {
            for file in RepoFiles.swiftFiles(under: layer.directory) {
                let imports = try RepoFiles.imports(of: RepoFiles.read(file))
                let forbidden = imports.filter { !layer.allowed.contains($0) }
                XCTAssertEqual(forbidden, [], "\(file) imports \(forbidden); \(layer.directory) allows \(layer.allowed.sorted())")
            }
        }
    }

    func testTheEngineNeverImportsAUIFramework() throws {
        for file in RepoFiles.swiftFiles(under: "Sources/DishEngine") {
            let imports = try RepoFiles.imports(of: RepoFiles.read(file))
            XCTAssertFalse(imports.contains("SwiftUI") || imports.contains("UIKit"), "\(file) reaches a UI framework")
        }
    }

    func testTheUILayerDoesNoIO() throws {
        let ioModules: Set = [
            "Network", "GameController", "CoreBluetooth", "CoreHaptics", "StoreKit", "CoreMotion", "Security", "CryptoKit", "Darwin",
            "IOKit"
        ]
        for file in RepoFiles.swiftFiles(under: "Sources/Dish") {
            let imports = try Set(RepoFiles.imports(of: RepoFiles.read(file)))
            XCTAssertTrue(imports.isDisjoint(with: ioModules), "\(file) imports an IO framework: \(imports.intersection(ioModules))")
        }
    }

    /// UIKit is the escape hatch of the scene, its orientation delegate, the
    /// theme's dynamic colours and the kit's finger surface.
    func testOnlyTheSceneTheThemeAndTheFingerSurfaceImportUIKit() throws {
        for file in RepoFiles.swiftFiles(under: "Sources/Dish") where !Self.uikitFiles.contains(file) {
            let imports = try RepoFiles.imports(of: RepoFiles.read(file))
            XCTAssertFalse(imports.contains("UIKit"), "\(file) imports UIKit; only the scene, the theme and the finger surface may")
        }
    }

    func testAppIntentsStaysWithTheIntentsTheSceneAndTheAppTarget() throws {
        let files = RepoFiles.swiftFiles(under: "Sources/Dish") + RepoFiles.swiftFiles(under: "App/Sources")
        for file in files where !Self.appIntentsHomes.contains(where: { file.hasPrefix($0) }) {
            let imports = try RepoFiles.imports(of: RepoFiles.read(file))
            XCTAssertFalse(imports.contains("AppIntents"), "\(file) imports AppIntents; an intent lives in Sources/Dish/Intents")
        }
    }

    func testCoreSpotlightStaysWithTheIntentsAndTheScene() throws {
        let files = RepoFiles.swiftFiles(under: "Sources") + RepoFiles.swiftFiles(under: "App/Sources")
        for file in files where !Self.coreSpotlightHomes.contains(where: { file.hasPrefix($0) }) {
            let imports = try RepoFiles.imports(of: RepoFiles.read(file))
            XCTAssertFalse(
                imports.contains("CoreSpotlight"),
                "\(file) imports CoreSpotlight; Spotlight indexing stays in Sources/Dish/Intents and DishScene.swift"
            )
        }
    }

    func testMessageUIStaysWithTheScenesMailSeam() throws {
        let files = RepoFiles.swiftFiles(under: "Sources") + RepoFiles.swiftFiles(under: "App/Sources")
        XCTAssertTrue(files.contains(Self.messageUIFile), "the mail seam is a scene file")
        for file in files where file != Self.messageUIFile {
            let imports = try RepoFiles.imports(of: RepoFiles.read(file))
            XCTAssertFalse(imports.contains("MessageUI"), "\(file) imports MessageUI; the mail sheet is the scene's")
        }
    }

    func testTipKitStaysWithTheKitsHintAndTheScenesSwitch() throws {
        for file in RepoFiles.swiftFiles(under: "Sources/Dish") where !Self.tipKitFiles.contains(file) {
            let imports = try RepoFiles.imports(of: RepoFiles.read(file))
            XCTAssertFalse(imports.contains("TipKit"), "\(file) imports TipKit; a page points a hint with .hint(_:)")
        }
    }

    /// A kit component takes values and closures, never the domain: it
    /// imports only SwiftUI and Foundation (and TipKit, for the hint; UIKit,
    /// for the finger surface) and observes no model, so it can be drawn
    /// from any page's state.
    func testAKitComponentReadsNoDomain() throws {
        let kit = RepoFiles.swiftFiles(under: Self.kit)
        XCTAssertFalse(kit.isEmpty, "the kit has components")
        XCTAssertTrue(kit.contains(Self.fingerSurface), "the finger surface is a kit file")
        let modelEnvironment = try NSRegularExpression(pattern: #"@Environment\(\s*\w+\.self"#)
        for file in kit {
            let source = try RepoFiles.read(file)
            let imports = RepoFiles.imports(of: source)
            let extra: [String] = if file == Self.fingerSurface {
                ["UIKit"]
            } else {
                []
            }
            let allowed = ["Foundation", "SwiftUI", "TipKit", "DishSharedUI"] + extra
            XCTAssertEqual(imports.filter { !allowed.contains($0) }, [], "\(file) reaches past values")
            let environment = modelEnvironment.firstMatch(in: source, range: NSRange(source.startIndex..., in: source))
            XCTAssertNil(environment, "\(file) reads a model from the environment")
            XCTAssertFalse(source.contains("@Bindable"), "\(file) binds to a model")
        }
    }

    /// `DishKernel` holds strictly dataflow & timing primitives (`StateSource`,
    /// `Repository`, `Clock`/`Ticker`). Pure input/viewport math belongs in `DishCore/Input/`.
    func testDishKernelContainsOnlyDataflowPrimitives() {
        let allowedFiles: Set = [
            "Sources/DishKernel/Repository.swift",
            "Sources/DishKernel/StateSource.swift",
            "Sources/DishKernel/Clock.swift",
            "Sources/DishKernel/Ticker.swift"
        ]
        let actual = RepoFiles.swiftFiles(under: "Sources/DishKernel")
        XCTAssertFalse(actual.isEmpty, "DishKernel must contain dataflow primitives")
        let unexpected = actual.filter { !allowedFiles.contains($0) }
        XCTAssertEqual(unexpected, [], "DishKernel must hold dataflow & timing primitives only; move domain math to DishCore")
    }
}
