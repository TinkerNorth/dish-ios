// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppIntents
import CoreSpotlight

/// Connect to a PC: one of the paired PCs, which the app reaches for and
/// shows on its page.
public struct ConnectToPCIntent: AppIntent {
    public static let title: LocalizedStringResource = "Connect to a PC"
    public static let description = IntentDescription("Connects to one of your paired PCs.")
    public static let supportedModes: IntentModes = .foreground

    @Parameter(title: "PC")
    public var pc: PCEntity

    @Dependency private var router: IntentRouter

    public init() {}

    public init(pc: PCEntity) {
        self.pc = pc
    }

    public static var parameterSummary: some ParameterSummary {
        Summary("Connect to \(\.$pc)")
    }

    /// What the intent asks of the app.
    var event: NavigationEvent {
        .connectTo(id: pc.id)
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        router.post(event)
        return .result()
    }
}

/// A paired PC, surfaced to Siri, Shortcuts, and CoreSpotlight (`IndexedEntity`).
public struct PCEntity: AppEntity, IndexedEntity, Equatable, Sendable {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "PC"
    public static let defaultQuery = PCQuery()

    public let id: String
    public let name: String
    public let address: String

    public init(id: String, name: String, address: String = "") {
        self.id = id
        self.name = name
        self.address = address
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: address.isEmpty ? nil : "\(address)",
            image: .init(systemName: satelliteSymbol)
        )
    }

    public var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.displayName = name
        if !address.isEmpty {
            attributes.contentDescription = address
        }
        return attributes
    }
}

/// The paired PCs, searchable by name or address for Siri, Shortcuts, and Spotlight.
public struct PCQuery: EntityStringQuery {
    @Dependency private var router: IntentRouter

    public init() {}

    @MainActor
    public func entities(for identifiers: [PCEntity.ID]) async throws -> [PCEntity] {
        router.pcs.filter { identifiers.contains($0.id) }
    }

    @MainActor
    public func entities(matching string: String) async throws -> [PCEntity] {
        filterPCEntities(router.pcs, matching: string)
    }

    @MainActor
    public func suggestedEntities() async throws -> [PCEntity] {
        router.pcs
    }
}

/// Pure case- and diacritic-insensitive filter across PC name and address.
func filterPCEntities(_ pcs: [PCEntity], matching query: String) -> [PCEntity] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return pcs }
    return pcs.filter {
        $0.name.localizedStandardContains(trimmed) || $0.address.localizedStandardContains(trimmed)
    }
}
