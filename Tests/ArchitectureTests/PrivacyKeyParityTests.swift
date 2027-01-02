// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Mechanically verifies that EVERY persisted `UserDefaults` / `@AppStorage` key
/// in `Sources/` (scalar `let`/`var`, computed properties, array/dictionary loops,
/// interpolated prefixes, helper functions, multiline calls, and direct literals)
/// is documented verbatim inside backticks (`` `key` ``) in `PRIVACY.md`,
/// failing closed on missing `PRIVACY.md` or unresolvable key expressions (`X-18`).
final class PrivacyKeyParityTests: XCTestCase {

    func testPrivacyMdExistsAndDocumentsEveryPersistedKeyInBackticks() throws {
        let privacyUrl = RepoFiles.url("PRIVACY.md")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: privacyUrl.path),
            "PRIVACY.md must exist at repository root (fail closed)"
        )
        let privacy = try RepoFiles.read("PRIVACY.md")
        let extraction = try PrivacyKeyScanner.extractFromRepository()
        XCTAssertGreaterThanOrEqual(extraction.keys.count, 45, "extractor must cover every UserDefaults store in Sources/")
        XCTAssertEqual(
            PrivacyKeyScanner.verify(extraction: extraction, privacyMarkdown: privacy),
            .ok,
            "Every persisted UserDefaults/@AppStorage key must resolve cleanly and appear in backticks in PRIVACY.md"
        )
    }

    func testParityGuardFailsClosedOnMissingPrivacyFileDirectLiteralsAndBareProse() throws {
        XCTAssertEqual(
            PrivacyKeyScanner.verify(
                extraction: .init(keys: ["wifi_list": ["A.swift"]], unresolved: []),
                privacyMarkdown: nil
            ),
            .missingPrivacyDocument
        )
        let directSource = """
        import Foundation
        func save(_ defaults: UserDefaults) {
            defaults.set(true, forKey: "undocumented_direct_literal")
            UserDefaults.standard.string(forKey: "another_direct_literal")
        }
        """
        let extracted = try PrivacyKeyScanner.extract(from: ["Direct.swift": directSource])
        XCTAssertEqual(Set(extracted.keys.keys), ["undocumented_direct_literal", "another_direct_literal"])
        XCTAssertEqual(
            PrivacyKeyScanner.verify(extraction: extracted, privacyMarkdown: "Mentions undocumented_direct_literal in bare prose."),
            .undocumented(["another_direct_literal", "undocumented_direct_literal"])
        )
    }

    func testParityGuardClosesMultilineForKeyAndAppStorageBypasses() throws {
        let multilineForKey = """
        import Foundation
        enum Keys { static let secret = "secret_multiline_forkey" }
        func write(_ defaults: UserDefaults) {
            defaults.set(1, forKey: Keys
                .secret)
        }
        """
        let r1 = try PrivacyKeyScanner.extract(from: ["M1.swift": multilineForKey])
        XCTAssertEqual(PrivacyKeyScanner.verify(extraction: r1, privacyMarkdown: "`other`"), .undocumented(["secret_multiline_forkey"]))

        let multilineAppStorage = """
        import SwiftUI
        enum Keys { static var secret = "secret_multiline_appstorage" }
        struct V: View {
            @AppStorage(
                Keys
                    .secret
            ) var flag = false
        }
        """
        let r2 = try PrivacyKeyScanner.extract(from: ["M2.swift": multilineAppStorage])
        XCTAssertEqual(
            PrivacyKeyScanner.verify(extraction: r2, privacyMarkdown: "`other`"),
            .undocumented(["secret_multiline_appstorage"])
        )
    }

    func testParityGuardClosesInterpolatedStaticVarAndArrayLoopBypasses() throws {
        let interpolated = """
        import Foundation
        func write(_ defaults: UserDefaults, id: String) {
            defaults.set(1, forKey: "secret_prefix:\\(id)")
        }
        """
        let r3 = try PrivacyKeyScanner.extract(from: ["I.swift": interpolated])
        XCTAssertEqual(PrivacyKeyScanner.verify(extraction: r3, privacyMarkdown: "`other`"), .undocumented(["secret_prefix:"]))
        XCTAssertEqual(PrivacyKeyScanner.verify(extraction: r3, privacyMarkdown: "`secret_prefix:<id>`"), .ok)

        let arrayLoop = """
        import Foundation
        struct S {
            static var single = "secret_var"
            static let all = ["secret_arr1", "secret_arr2"]
            func f(_ d: UserDefaults) {
                d.set(1, forKey: Self.single)
                for k in Self.all { d.set(1, forKey: k) }
            }
        }
        """
        let r4 = try PrivacyKeyScanner.extract(from: ["A.swift": arrayLoop])
        XCTAssertEqual(
            PrivacyKeyScanner.verify(extraction: r4, privacyMarkdown: "`other`"),
            .undocumented(["secret_arr1", "secret_arr2", "secret_var"])
        )
    }

    func testParityGuardClosesWrapperParameterComputedHelperAndUnresolvedBypasses() throws {
        let computedFn = """
        import Foundation
        struct S {
            static func k(_ id: String) -> String { "secret_fn:\\(id)" }
            func f(_ d: UserDefaults) { d.set(1, forKey: Self.k("1")) }
        }
        """
        let rFn = try PrivacyKeyScanner.extract(from: ["Fn.swift": computedFn])
        XCTAssertEqual(Set(rFn.keys.keys), ["secret_fn:"])
        XCTAssertEqual(PrivacyKeyScanner.verify(extraction: rFn, privacyMarkdown: "`1`"), .undocumented(["secret_fn:"]))

        let arbitraryWrapper = """
        import Foundation
        struct S {
            static let secret = "secret_param"
            func w(_ d: UserDefaults, name: String) { d.set(1, forKey: name) }
            func go(_ d: UserDefaults) { w(d, name: Self.secret) }
        }
        """
        let rWrap = try PrivacyKeyScanner.extract(from: ["W.swift": arbitraryWrapper])
        XCTAssertEqual(PrivacyKeyScanner.verify(extraction: rWrap, privacyMarkdown: "`other`"), .undocumented(["secret_param"]))

        let unresolvable = """
        import Foundation
        struct S {
            func w(_ d: UserDefaults, opaque: String) { d.set(1, forKey: opaque) }
        }
        """
        let rUnresolved = try PrivacyKeyScanner.extract(from: ["U.swift": unresolvable])
        guard case let .unresolved(sites) = PrivacyKeyScanner.verify(extraction: rUnresolved, privacyMarkdown: "`other`") else {
            return XCTFail("unresolvable UserDefaults key expression must fail closed as .unresolved")
        }
        XCTAssertFalse(sites.isEmpty)
    }
}
