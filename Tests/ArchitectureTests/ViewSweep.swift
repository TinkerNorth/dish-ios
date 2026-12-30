// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// What the view rules sweep, read from the tree: the views of both UI
/// libraries, every file that holds one of the six stores, and the members
/// the stores declare. `ViewPurityTests` and `StoreUsePurityTests` share it.
enum ViewSweep {

    static let storeTypes: Set = [
        "PlaySessionStore",
        "ConnectionsStore",
        "ControllersStore",
        "LibraryStore",
        "SettingsStore",
        "DiagnosticsStore"
    ]
    static let notViews = [
        "Sources/Dish/DishScene.swift",
        "Sources/Dish/Scene/",
        "Sources/Dish/UI/Shell/ShellEnvironment.swift"
    ]
    static let tvNotViews = [
        "Sources/DishTV/DishTVScene.swift",
        "Sources/DishTV/Navigation/",
        "Sources/DishTV/TopShelf/",
        "Sources/DishTV/Play/TVPlayInputHost.swift",
        "Sources/DishTV/Play/TVDisplayModeController.swift",
        "Sources/DishTV/Play/TVPlayInputPolicy.swift"
    ]
    static let components = [
        "Sources/Dish/UI/Kit/",
        "Sources/Dish/UI/Theme.swift",
        "Sources/DishTV/Kit/"
    ]
    static let booleanRules = #"&&|\|\|"#
    static let fallbackWords = #"\?\?|\.isEmpty\s*\?"#

    private static let libraries = [
        (directory: "Sources/Dish", excluded: notViews, mappers: "Sources/Dish/UI/Mappers/"),
        (directory: "Sources/DishTV", excluded: tvNotViews, mappers: "Sources/DishTV/Mappers/")
    ]

    // MARK: - Lines

    static func isCode(_ line: String) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
    }

    static func matches(_ regex: NSRegularExpression, _ line: String) -> Bool {
        regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    /// The text of capture group `group` for every match of `regex` in `text`.
    static func captures(_ regex: NSRegularExpression, group: Int, in text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: group), in: text).map { String(text[$0]) }
        }
    }

    // MARK: - Views

    static func declaresAView(_ source: String) -> Bool {
        source.range(of: #"(struct|extension)\s+\w+(<[^>]*>)?\s*:\s*([\w, ]*,\s*)?View\b"#, options: .regularExpression) != nil
    }

    private static func knownViewNames(under directory: String, excluding: [String]) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: #"\bstruct\s+(\w+)(?:<[^>]*>)?\s*:\s*([\w, ]*,\s*)?View\b"#)
        var names: Set<String> = []
        for file in RepoFiles.swiftFiles(under: directory) where !excluding.contains(where: { file.hasPrefix($0) }) {
            try names.formUnion(captures(regex, group: 1, in: RepoFiles.read(file)))
        }
        return names
    }

    private static func discoverViews(under directory: String, excluding: [String], mapperPrefix: String) throws -> [String] {
        let known = try knownViewNames(under: directory, excluding: excluding)
        let extensionRegex = try NSRegularExpression(pattern: #"\bextension\s+(\w+)\b"#)
        return try RepoFiles.swiftFiles(under: directory)
            .filter { file in !excluding.contains { file.hasPrefix($0) } }
            .filter { file in
                let source = try RepoFiles.read(file)
                if declaresAView(source) {
                    return true
                }
                guard !file.hasPrefix(mapperPrefix) else { return false }
                return captures(extensionRegex, group: 1, in: source).contains { known.contains($0) }
            }
    }

    static func viewFiles() throws -> [String] {
        try discoverViews(under: "Sources/Dish", excluding: notViews, mapperPrefix: "Sources/Dish/UI/Mappers/")
    }

    static func tvViewFiles() throws -> [String] {
        try discoverViews(under: "Sources/DishTV", excluding: tvNotViews, mapperPrefix: "Sources/DishTV/Mappers/")
    }

    static func allViewFiles() throws -> [String] {
        try viewFiles() + tvViewFiles()
    }

    /// The scene seams of both libraries: the files no view rule reads.
    static func sceneSeamFiles() -> [String] {
        libraries.flatMap { library in
            RepoFiles.swiftFiles(under: library.directory).filter { file in library.excluded.contains { file.hasPrefix($0) } }
        }
    }

    // MARK: - Stores

    /// The name each store goes by in `source`, whichever way it got there:
    /// injected (`@Environment(Store.self) var name`), stored or passed in
    /// (`name: Store`).
    static func storeBindings(in source: String) throws -> [String: String] {
        let stores = storeTypes.sorted().joined(separator: "|")
        let regex = try NSRegularExpression(
            pattern: #"@Environment\(\s*("# + stores + #")\.self\s*\)\s*(?:private\s+)?var\s+(\w+)|\b(\w+)\s*:\s*("# + stores + #")\b"#
        )
        var bindings: [String: String] = [:]
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            let groups = (1 ... 4).map { Range(match.range(at: $0), in: source).map { String(source[$0]) } }
            if let type = groups[0], let name = groups[1] {
                bindings[name] = type
            }
            if let name = groups[2], let type = groups[3] {
                bindings[name] = type
            }
        }
        return bindings
    }

    /// Every file of both libraries, outside the scene seams and the mappers,
    /// that holds a store: the views that inject one and the action routers
    /// that are handed one.
    static func storeHolderFiles() throws -> [String] {
        try libraries.flatMap { library in
            try RepoFiles.swiftFiles(under: library.directory)
                .filter { file in !library.excluded.contains { file.hasPrefix($0) } && !file.hasPrefix(library.mappers) }
                .filter { file in try !storeBindings(in: RepoFiles.read(file)).isEmpty }
        }
    }

    /// The facts and intents each store declares, by store type.
    static func storeMembers() throws -> [String: Set<String>] {
        let storeFiles = RepoFiles.swiftFiles(under: "Sources/DishEngine/UIState").filter { $0.hasSuffix("Store.swift") }
        let varRegex = try NSRegularExpression(
            pattern: #"^\s*(package\s+)?((private|internal)\(set\)\s+)?var\s+(\w+)"#,
            options: .anchorsMatchLines
        )
        let funcRegex = try NSRegularExpression(
            pattern: #"^\s*(@discardableResult\s+)?(package\s+)?func\s+(\w+)"#,
            options: .anchorsMatchLines
        )
        var result: [String: Set<String>] = [:]
        for file in storeFiles {
            let storeName = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
            let source = try RepoFiles.read(file)
            result[storeName] = Set(captures(varRegex, group: 4, in: source) + captures(funcRegex, group: 3, in: source))
        }
        return result
    }

    /// The distinct `<name>.<member>` a file reads through the stores it holds.
    static func storeMemberReads(in source: String) throws -> Set<String> {
        var reads: Set<String> = []
        let code = source.split(separator: "\n").map(String.init).filter(isCode).joined(separator: "\n")
        for name in try storeBindings(in: source).keys {
            let regex = try NSRegularExpression(pattern: #"\b"# + name + #"\.(\w+)"#)
            reads.formUnion(captures(regex, group: 1, in: code).map { "\(name).\($0)" })
        }
        return reads
    }
}
