// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Time on the main actor is a `Ticker` the composition root makes and hands
/// to its owner, so a test fires every cadence by hand. A file that keeps
/// time another way is recorded here with its reason, and no other file may.
final class TimekeepingTests: XCTestCase {
    private static let tickerFile = "Sources/DishEngine/Clock/ClockSource.swift"

    private static let tickerMakers: Set = [
        "Sources/DishEngine/AppContainer.swift",
        "Sources/DishEngine/AppContainerSeams.swift"
    ]

    private static let recordedSleepers = [
        "Sources/Dish/Navigation/NavigationStore.swift":
            "the toast's four seconds: the navigation store belongs to the scene, which the engine's seams do not reach",
        "Sources/DishEngine/Input/DesktopVirtualMouseDriver.swift":
            "the pointer's scan while a stick is held: a timer's fixed grid and tolerance would change the pointer's speed",
        "Sources/DishEngine/Input/GamepadInputProcessor.swift":
            "the hold-Start watchdog: a timer's tolerance would lengthen the hold a person feels",
        "Sources/DishEngine/Network/HostAutoProbe.swift":
            "a probe's time limit, raced in a task group off the main actor",
        "Sources/DishEngine/Network/WakeOnLan.swift":
            "the wake poll: a nonisolated function, handed its interval",
        "Sources/DishEngine/Network/WifiConnection+Slots.swift":
            "the connection's alive tick, handed its interval; the tick itself is called by hand in tests",
        "Sources/DishEngine/Util/Mailbox.swift":
            "a writer's 100 microsecond back-off on its own thread while a reader finishes"
    ]

    /// Timers of the data plane and of discovery, each on a dispatch queue of
    /// its own and never the main one.
    private static let recordedQueueClocks: Set = [
        "Sources/DishEngine/Input/SteamRadio.swift",
        "Sources/DishEngine/Moonlight/MoonlightConnection.swift",
        "Sources/DishEngine/Moonlight/MoonlightHttpTransport.swift",
        "Sources/DishEngine/Moonlight/MoonlightRtspClient.swift",
        "Sources/DishEngine/Moonlight/MoonlightUdp.swift",
        "Sources/DishEngine/Network/BonjourScan.swift",
        "Sources/DishEngine/Network/ContinuousBonjourCollector.swift",
        "Sources/DishEngine/Network/SatelliteClient+IO.swift",
        "Sources/DishEngine/Screen/ScreenAudioPlayer+Output.swift",
        "Sources/DishEngine/Screen/ScreenAudioPlayer.swift"
    ]

    private enum Keeping: CaseIterable {
        case makesTicker
        case declaresTicker
        case buildsTimer
        case waitsOnMainQueue
        case namesMainQueue
        case keepsAQueueClock
        case sleeps

        var pattern: String {
            switch self {
            case .makesTicker:
                #"\bTimerTicker\s*\("#
            case .declaresTicker:
                #"\b(?:class|struct|actor|enum|extension)\s+\w+\s*:[^{]*\bTicker\b"#
            case .buildsTimer:
                #"\bTimer\s*\(|\bTimer\s*\.\s*(?:scheduledTimer|publish)\b"#
            case .waitsOnMainQueue:
                #"DispatchQueue\s*\.\s*main\s*\.\s*asyncAfter|\bmakeTimerSource\s*\([^)]*\.main\b"#
                    + #"|\bafterDelay\s*:|\.schedule\s*\(\s*after\s*:"#
            case .namesMainQueue:
                #"DispatchQueue\s*\.\s*main\b|\bqueue\s*:\s*\.main\b"#
            case .keepsAQueueClock:
                #"\basyncAfter\s*\(|\bmakeTimerSource\s*\("#
            case .sleeps:
                #"\bTask\s*\.\s*sleep\b|\b(?:Continuous|Suspending)Clock\b|\.sleep\s*\(\s*(?:for|until|nanoseconds)\s*:"#
                    + #"|\bu?sleep\s*\(|\bnanosleep\s*\(|\bThread\s*\.\s*sleep\b"#
            }
        }
    }

    /// `file:line` of every place a source keeps time in each way.
    private struct Found {
        private var places: [Keeping: [String]] = [:]
        private var files: [Keeping: Set<String>] = [:]

        init(sources: [(path: String, text: String)]) throws {
            let rules = try Keeping.allCases.map { try ($0, NSRegularExpression(pattern: $0.pattern)) }
            for (path, text) in sources {
                let code = SwiftLexStripper.strip(text)
                let whole = NSRange(code.startIndex..., in: code)
                for (keeping, regex) in rules {
                    for match in regex.matches(in: code, range: whole) {
                        guard let start = Range(match.range, in: code)?.lowerBound else { continue }
                        let line = code[..<start].reduce(into: 1) { count, character in
                            if character == "\n" {
                                count += 1
                            }
                        }
                        places[keeping, default: []].append("\(path):\(line)")
                        files[keeping, default: []].insert(path)
                    }
                }
            }
        }

        func places(_ keeping: Keeping, outside allowed: Set<String> = []) -> [String] {
            (places[keeping] ?? []).filter { place in !allowed.contains { place.hasPrefix($0 + ":") } }
        }

        func places(_ keeping: Keeping, within files: Set<String>) -> [String] {
            (places[keeping] ?? []).filter { place in files.contains { place.hasPrefix($0 + ":") } }
        }

        func files(_ keeping: Keeping) -> Set<String> {
            files[keeping] ?? []
        }
    }

    private static let found = Result {
        try Found(sources: RepoFiles.swiftFiles(under: "Sources").map { try ($0, RepoFiles.read($0)) })
    }

    func testATickerIsMadeOnlyByTheRootAndItsSeams() throws {
        let found = try Self.found.get()
        XCTAssertEqual(
            found.places(.makesTicker, outside: Self.tickerMakers),
            [],
            "an owner is handed its ticker: a default of its own lets a caller forget it and run on a timer no test can fire"
        )
        XCTAssertEqual(found.files(.makesTicker), Self.tickerMakers, "the scan must read the root and the seams that make the tickers")
    }

    func testOnlyTheTickersFileBuildsATimerOrDeclaresATicker() throws {
        let found = try Self.found.get()
        XCTAssertEqual(found.places(.buildsTimer, outside: [Self.tickerFile]), [], "a main-actor timer is a Ticker")
        XCTAssertEqual(found.places(.declaresTicker, outside: [Self.tickerFile]), [], "TimerTicker is the one production ticker")
        XCTAssertEqual(found.files(.buildsTimer), [Self.tickerFile], "the scan must read the timer TimerTicker builds")
    }

    func testNothingWaitsOnTheMainQueue() throws {
        let found = try Self.found.get()
        XCTAssertEqual(found.places(.waitsOnMainQueue), [], "a delay on the main queue is a Ticker its owner is handed")
        XCTAssertEqual(
            found.places(.namesMainQueue, within: Self.recordedQueueClocks),
            [],
            "a file that keeps a queue's time never names the main queue, so none of its timers can land there"
        )
    }

    func testOnlyTheRecordedFilesKeepTimeOnAQueueOfTheirOwn() throws {
        let found = try Self.found.get()
        XCTAssertEqual(
            found.places(.keepsAQueueClock, outside: Self.recordedQueueClocks),
            [],
            "main-actor code takes a Ticker; a data-plane file that needs its queue's timer is recorded in this test"
        )
        XCTAssertEqual(
            Self.recordedQueueClocks.subtracting(found.files(.keepsAQueueClock)).sorted(),
            [],
            "remove a file that no longer keeps a queue's time from the record"
        )
    }

    func testOnlyTheRecordedFilesSleep() throws {
        let found = try Self.found.get()
        let recorded = Set(Self.recordedSleepers.keys)
        XCTAssertEqual(
            found.places(.sleeps, outside: recorded),
            [],
            "a wait is a tick of a Ticker the owner is handed (`wait(seconds:)` suspends a task for one)"
        )
        XCTAssertEqual(recorded.subtracting(found.files(.sleeps)).sorted(), [], "remove a file that no longer sleeps from the record")
        XCTAssertEqual(Self.recordedSleepers.filter(\.value.isEmpty).keys.sorted(), [], "a recorded sleeper says why no ticker fits")
    }

    func testEachWayOfKeepingTimeIsSeenInEverySpelling() throws {
        let spellings: [(Keeping, String)] = [
            (.makesTicker, "init(ticker: any Ticker = TimerTicker()) {}"),
            (.makesTicker, "let make: TickerFactory = { TimerTicker(mode: .common) }"),
            (.declaresTicker, "final class OwnTicker: Sendable, Ticker {"),
            (.buildsTimer, "timer = Timer(timeInterval: 1, repeats: true) { _ in }"),
            (.buildsTimer, "Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in }"),
            (.buildsTimer, "Timer.publish(every: 1, on: .main, in: .common)"),
            (.waitsOnMainQueue, "DispatchQueue.main.asyncAfter(deadline: .now() + 1) {}"),
            (.waitsOnMainQueue, "DispatchSource.makeTimerSource(queue: .main)"),
            (.waitsOnMainQueue, "DispatchSource.makeTimerSource(flags: [],\n queue: DispatchQueue.main)"),
            (.waitsOnMainQueue, "perform(#selector(hide), with: nil, afterDelay: 4)"),
            (.waitsOnMainQueue, "RunLoop.main.schedule(after: .init(Date()), tolerance: .zero, options: nil) {}"),
            (.namesMainQueue, "let queue = DispatchQueue.main"),
            (.namesMainQueue, "Clock(queue: .main)"),
            (.keepsAQueueClock, "queue.asyncAfter(deadline: .now() + 1) {}"),
            (.keepsAQueueClock, "DispatchSource.makeTimerSource(queue: queue)"),
            (.sleeps, "try? await Task.sleep(nanoseconds: 1)"),
            (.sleeps, "try await Task.sleep(for: .seconds(4))"),
            (.sleeps, "try await ContinuousClock().sleep(until: deadline)"),
            (.sleeps, "try await clock.sleep(for: .seconds(1))"),
            (.sleeps, "usleep(100)"),
            (.sleeps, "Thread.sleep(forTimeInterval: 1)")
        ]
        for (index, spelling) in spellings.enumerated() {
            let found = try Found(sources: [("Spelling\(index).swift", spelling.1)])
            XCTAssertFalse(found.places(spelling.0).isEmpty, "\(spelling.0) must see `\(spelling.1)`")
        }
        let quiet = """
        // Task.sleep, Timer( and asyncAfter( in a comment keep no time
        final class TimerTickerTests: XCTestCase {}
        let timer: (any DispatchSourceTimer)? = nil
        let text = "DispatchQueue.main.asyncAfter"
        ticker.start(every: 2) { [weak self] in self?.tick() }
        """
        let found = try Found(sources: [("Quiet.swift", quiet)])
        XCTAssertEqual(Keeping.allCases.flatMap { found.places($0) }, [], "a mention is not a timer")
    }
}
