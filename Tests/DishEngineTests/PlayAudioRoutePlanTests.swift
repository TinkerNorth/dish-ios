// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import DishEngine

/// A picked sound route on each kind of host, every choice against every host.
final class PlayAudioRoutePlanTests: XCTestCase {

    private static let table: [PlayAudioHost: [PlayAudioRouteChoice: PlayAudioRoutePlan]] = [
        .moonlight: [
            .withScreen: PlayAudioRoutePlan(mutedHere: false, command: .none),
            .bringHere: PlayAudioRoutePlan(mutedHere: false, command: .none),
            .both: PlayAudioRoutePlan(mutedHere: false, command: .none),
            .pcOnly: PlayAudioRoutePlan(mutedHere: false, command: .none),
            .off: PlayAudioRoutePlan(mutedHere: true, command: .none)
        ],
        .satelliteStream: [
            .withScreen: PlayAudioRoutePlan(mutedHere: false, command: .patchStreamRoute(.withStream)),
            .bringHere: PlayAudioRoutePlan(mutedHere: false, command: .patchStreamRoute(.withStream)),
            .both: PlayAudioRoutePlan(mutedHere: false, command: .patchStreamRoute(.both)),
            .pcOnly: PlayAudioRoutePlan(mutedHere: nil, command: .patchStreamRoute(.pcOnly)),
            .off: PlayAudioRoutePlan(mutedHere: nil, command: .patchStreamRoute(.off))
        ],
        .satellite: [
            .withScreen: PlayAudioRoutePlan(mutedHere: false, command: .soundWithPicture),
            .bringHere: PlayAudioRoutePlan(mutedHere: false, command: .soundWithPicture),
            .both: PlayAudioRoutePlan(mutedHere: false, command: .soundWithPicture),
            .pcOnly: PlayAudioRoutePlan(mutedHere: nil, command: .soundOff),
            .off: PlayAudioRoutePlan(mutedHere: nil, command: .soundOff)
        ]
    ]

    func testEveryChoiceOnEveryHostIsCarriedOutAsTheTableSays() throws {
        for host in PlayAudioHost.allCases {
            for choice in PlayAudioRouteChoice.allCases {
                let expected = try XCTUnwrap(Self.table[host]?[choice], "the table leaves out \(choice) on \(host)")
                XCTAssertEqual(planPlayAudioRoute(choice, on: host), expected, "\(choice) on \(host)")
            }
        }
    }

    func testAMoonlightHostIsNeverAskedAnythingAndASoundSentAwayKeepsTheMuteItHad() {
        for choice in PlayAudioRouteChoice.allCases {
            XCTAssertEqual(planPlayAudioRoute(choice, on: .moonlight).command, .none)
        }
        for host in [PlayAudioHost.satellite, .satelliteStream] {
            XCTAssertNil(planPlayAudioRoute(.pcOnly, on: host).mutedHere)
            XCTAssertNil(planPlayAudioRoute(.off, on: host).mutedHere)
        }
    }
}
