// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Locks Decision D-82 architectural invariants across floating chrome,
/// zero-GeometryReader slot meters, lazy scrolling, and ShellView observation isolation.
final class D82ChromeAndScrollTests: XCTestCase {

    func testSlotMeterUsesLayoutInsteadOfGeometryReader() throws {
        let source = try RepoFiles.read("Sources/Dish/UI/Kit/SlotMeterView.swift")
        XCTAssertFalse(source.contains("GeometryReader"), "SlotMeterView must avoid GeometryReader inside scrolling lists (D-82)")
        XCTAssertTrue(source.contains("SlotBarLayout: Layout"))
    }

    func testHomeConnectionsAndLicensesPagesUseLazyScrollingContainers() throws {
        let home = try RepoFiles.read("Sources/Dish/UI/Pages/HomePage.swift")
        XCTAssertTrue(home.contains("LazyVStack("))
        XCTAssertFalse(home.contains(" VStack("), "HomePage scroll columns must use LazyVStack")

        let connections = try RepoFiles.read("Sources/Dish/UI/Pages/ConnectionsPage.swift")
        XCTAssertTrue(connections.contains("LazyVStack(alignment: .leading, spacing: DishSpace.cardGap)"))

        let licenses = try RepoFiles.read("Sources/Dish/UI/Pages/LicensesPage.swift")
        XCTAssertTrue(licenses.contains("LazyVStack("))
        let outerSelectionOnlyPerBlock = licenses.components(separatedBy: ".textSelection(.enabled)").count - 1
        XCTAssertGreaterThanOrEqual(outerSelectionOnlyPerBlock, 5, "apply textSelection per text block rather than the outer stack")
    }

    func testToastsWearFloatingSurfaceAndShadowAndShellIsolatesVolatileFacts() throws {
        let messages = try RepoFiles.read("Sources/Dish/UI/Kit/Messages.swift")
        XCTAssertTrue(messages.contains("DishTheme.surfaceFloating"))
        XCTAssertTrue(messages.contains("DishTheme.floatingShadow"))

        let shell = try RepoFiles.read("Sources/Dish/UI/Shell/ShellView.swift")
        XCTAssertTrue(shell.contains("connectionsStore.hasLiveSession"))
        XCTAssertTrue(shell.contains("connectionsStore.connectionsBadgeCount"))
        XCTAssertTrue(shell.contains("SessionAccessoryContent"))
    }

    func testInteractiveInlineSessionBarCarriesNoMicChip() throws {
        let bar = try RepoFiles.read("Sources/Dish/UI/Kit/SessionBar.swift")
        XCTAssertTrue(bar.contains("SessionControlsSheet"))
        XCTAssertFalse(bar.contains("inlineStatusPill"))
        XCTAssertFalse(bar.contains("DishSymbol.micMute"), "SessionBar keeps zero mic chip per D-66")
    }

    func testHomeAndControllersNeverReadLiveDiagnosticsAndControllerPageIsolatesTelemetry() throws {
        let home = try RepoFiles.read("Sources/Dish/UI/Pages/HomePage.swift")
        XCTAssertFalse(home.contains("diagnosticsFacts"), "HomePage must not observe 1 Hz diagnosticsFacts ticks")

        let controllers = try RepoFiles.read("Sources/Dish/UI/Pages/ControllersPage.swift")
        XCTAssertFalse(controllers.contains("diagnosticsFacts"), "ControllersPage must stay calm beside ControllerPage in iPad split view")

        let controllerPage = try RepoFiles.read("Sources/Dish/UI/Pages/ControllerPage.swift")
        let occurrences = controllerPage.components(separatedBy: "diagnosticsStore.diagnosticsFacts").count - 1
        XCTAssertEqual(
            occurrences,
            1,
            "Only ControllerLiveTelemetryObserver may read diagnosticsStore.diagnosticsFacts inside ControllerPage"
        )
        XCTAssertTrue(controllerPage.contains("ControllerLiveTelemetryObserver"))
    }

    func testOnlyTheBindingEditorIsVisibleAndLeaveGuardCoversSplitAndSameTab() throws {
        let editor = try RepoFiles.read("Sources/Dish/UI/Pages/EditBindingPage.swift")
        XCTAssertTrue(editor.contains("ForEach(live.playActions)"))
        XCTAssertTrue(editor.contains("actions.openPlay(item.screen)"))

        let controllerMappers = try RepoFiles.read("Sources/Dish/UI/Mappers/ControllerCardMappers.swift")
        XCTAssertFalse(controllerMappers.contains("openGamepad"), "D-88 hardware-only ControllerCard must not offer Open gamepad")
        XCTAssertTrue(controllerMappers.contains("words.openBinding"), "D-88 bound ControllerCard offers Open binding")

        let bindingCard = try RepoFiles.read("Sources/Dish/UI/Kit/BindingCardView.swift")
        XCTAssertEqual(bindingCard.components(separatedBy: "Button { open(state.editPage) }").count - 1, 2)
        XCTAssertFalse(bindingCard.contains("primaryButton"))
        XCTAssertFalse(bindingCard.contains("performFix"))
        XCTAssertTrue(bindingCard.contains("BindingGlyphStrip"))
        let rates = try RepoFiles.read("Sources/Dish/UI/Pages/BindingLiveRatesLabel.swift")
        XCTAssertTrue(rates.contains("ViewThatFits(in: .horizontal)"))
        XCTAssertTrue(rates.contains("VStack(alignment: .leading"))
        XCTAssertTrue(bindingCard.contains("dynamicTypeSize.isAccessibilitySize"))

        let machine = try RepoFiles.read("Sources/Dish/Navigation/NavigationMachine.swift")
        XCTAssertTrue(machine.contains("func shouldBlockNavigation("))

        let shell = try RepoFiles.read("Sources/Dish/UI/Shell/ShellView.swift")
        XCTAssertTrue(shell.contains("DirtyLeaveGuardModifier"))
    }

    func testD84ChipsUse6PtRadiusAndInlineBorderedButtonsDropCapsuleOverride() throws {
        let chip = try RepoFiles.read("Sources/Dish/UI/Kit/Chip.swift")
        XCTAssertTrue(chip.contains("DishSize.chipCorner"))
        XCTAssertFalse(chip.contains("Capsule()"), "non-interactive Chip badges must stay 6 pt continuous rounded rects (D-84.2)")

        for path in [
            "Sources/Dish/UI/Pages/MoonlightHostRow.swift",
            "Sources/Dish/UI/Pages/ControllerSections.swift",
            "Sources/Dish/UI/Sheets/PairSheet.swift",
            "Sources/Dish/UI/Setup/InputStep.swift",
            "Sources/Dish/UI/Setup/PickPCStep.swift"
        ] {
            let source = try RepoFiles.read(path)
            XCTAssertFalse(
                source.contains(".buttonBorderShape(.capsule)"),
                "\(path) must not force capsule borders on inline bordered buttons"
            )
        }
    }
}
