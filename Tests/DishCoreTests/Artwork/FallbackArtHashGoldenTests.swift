// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Pins `DishFallbackArtHash` against all 12 canonical 64-bit ASCII-lowercase
/// FNV-1a golden vectors (`dish-design` errata §1.3) and monogram article stripping.
final class FallbackArtHashGoldenTests: XCTestCase {

    func testTwelveCanonicalFnv1a64VectorsAndBucketsMatchFleet() {
        let vectors: [(input: String, hash: UInt64, bucket: Int)] = [
            ("", 0xCBF2_9CE4_8422_2325, 5),
            ("gog:1207658924", 0x2A6E_E0DF_6C7A_2C00, 0),
            ("steam:1245620", 0xDA4A_749B_03C5_6EC1, 1),
            ("STEAM:1245620", 0xDA4A_749B_03C5_6EC1, 1),
            ("ubisoft:5059", 0xC0DB_1C8A_8394_62B2, 2),
            ("desktop", 0xE177_654E_8AEB_6B13, 3),
            ("steam:367520", 0x3616_0579_05AE_DAE4, 4),
            ("steam:1145360", 0xF17B_41CA_03D5_C1A5, 5),
            ("playnite:00000000-0000-0000-0000-000000000001", 0x9682_6A60_CBF7_B43E, 6),
            ("steam:1091500", 0xCC20_76BA_6F0B_F68F, 7),
            ("app:Über-Spiel", 0xE533_4499_1DC4_7318, 0),
            ("app:日本語ゲーム", 0x5264_90D0_A52B_1D5F, 7)
        ]
        for vector in vectors {
            XCTAssertEqual(
                DishFallbackArtHash.fnv1a64(vector.input),
                vector.hash,
                "FNV-1a 64-bit mismatch for \(vector.input)"
            )
            XCTAssertEqual(
                DishFallbackArtHash.paletteIndex(for: vector.input),
                vector.bucket,
                "Palette bucket mismatch for \(vector.input)"
            )
        }
    }

    func testThirtyFourCanonicalMonogramVectorsMatchFleet() {
        let vectors: [(title: String, expected: String)] = [
            ("The Witcher 3", "W3"),
            ("Half-Life 2", "H2"),
            ("A Plague Tale", "PT"),
            ("Cyberpunk", "CY"),
            ("Hades", "HA"),
            ("Portal", "PO"),
            ("The Matrix", "MA"),
            ("X", "X"),
            ("Cyberpunk 2077", "C2"),
            ("The", "TH"),
            ("An Untitled Game", "UG"),
            ("An Elder Scrolls Legend", "ES"),
            ("Hades II", "HI"),
            ("Balatro", "BA"),
            ("NieR:Automata", "NI"),
            ("Fate/stay night", "FN"),
            ("Half_Life", "HA"),
            ("Red Dead Redemption 2", "RD"),
            ("portal 2", "P2"),
            ("the witcher", "WI"),
            ("  Hades  ", "HA"),
            ("a b", "B"),
            ("", "?"),
            ("   ", "?"),
            ("Über", "ÜB"),
            ("日本語", "日本"),
            ("Final\u{00A0}Fantasy", "FF"),
            ("日本\u{3000}語", "日語"),
            ("Half\tLife", "HL"),
            ("e\u{0301}clair", "E\u{0301}C"),
            ("\u{1F600} Game", "\u{1F600}G"),
            ("ßeta", "SS"),
            ("inside", "IN"),
            ("über", "ÜB")
        ]
        XCTAssertEqual(vectors.count, 34)
        for vector in vectors {
            XCTAssertEqual(
                DishFallbackArtHash.monogram(for: vector.title),
                vector.expected,
                "Monogram mismatch for \(vector.title.debugDescription)"
            )
        }
    }
}
