import Darwin
import Foundation
import ServiceManagement

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw TestFailure(description: message)
    }
}

private func requireEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
    if actual != expected {
        throw TestFailure(description: "\(message): expected \(expected), got \(actual)")
    }
}

private func requireApprox(_ actual: Double, _ expected: Double, tolerance: Double = 0.000_001, _ message: String) throws {
    if abs(actual - expected) > tolerance {
        throw TestFailure(description: "\(message): expected \(expected), got \(actual)")
    }
}

private func requireDate(_ value: Date?, _ message: String) throws -> Date {
    guard let value else {
        throw TestFailure(description: message)
    }
    return value
}

private func waitUntil(timeout: TimeInterval, condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    return condition()
}

private func makeDate(daysAgo: Int) -> Date {
    Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
}

private func makeEntry(
    id: String,
    daysAgo: Int,
    sessionID: String,
    chatTitle: String,
    projectPath: String,
    model: String,
    tokens: UsageTokens
) -> UsageEntry {
    UsageEntry(
        id: id,
        timestamp: makeDate(daysAgo: daysAgo),
        sessionID: sessionID,
        chatTitle: chatTitle,
        projectPath: projectPath,
        model: model,
        tokens: tokens,
        sourceFile: "\(id).jsonl:1"
    )
}

private func isoString(daysAgo: Int, secondsOffset: TimeInterval = 0) -> String {
    let date = makeDate(daysAgo: daysAgo).addingTimeInterval(secondsOffset)
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

private func jsonLine(_ object: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(data: data, encoding: .utf8) ?? "{}"
}

private func writeJSONL(_ url: URL, _ objects: [[String: Any]]) throws {
    let lines = try objects.map(jsonLine).joined(separator: "\n") + "\n"
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try lines.write(to: url, atomically: true, encoding: .utf8)
}

private func appendJSONL(_ url: URL, _ object: [String: Any]) throws {
    let line = try jsonLine(object) + "\n"
    let handle = try FileHandle(forWritingTo: url)
    defer {
        try? handle.close()
    }
    handle.seekToEndOfFile()
    handle.write(Data(line.utf8))
}

private func tokenEvent(timestamp: String, info: [String: Any], limits: [String: Any]? = nil) -> [String: Any] {
    var payload: [String: Any] = [
        "type": "token_count",
        "info": info
    ]
    if let limits {
        payload["rate_limits"] = limits
    }
    return [
        "timestamp": timestamp,
        "type": "event_msg",
        "payload": payload
    ]
}

private func tokenUsage(input: Int, cached: Int, output: Int, reasoning: Int, total: Int) -> [String: Any] {
    [
        "input_tokens": input,
        "cached_input_tokens": cached,
        "output_tokens": output,
        "reasoning_output_tokens": reasoning,
        "total_tokens": total
    ]
}

private func makeTemporaryCodexHome() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("CodexUsageMonitorTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("archived_sessions"), withIntermediateDirectories: true)
    return root
}

private func makeTemporaryCacheURL() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("CodexUsageMonitorCacheTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root.appendingPathComponent("usage-cache.json")
}

private func buildCodexFixture() throws -> URL {
    let root = try makeTemporaryCodexHome()
    let sessionID = "019parser-test-session"
    let archiveID = "019parser-archive-session"
    let oldID = "019parser-old-session"
    try writeJSONL(root.appendingPathComponent("session_index.jsonl"), [
        ["id": sessionID, "thread_name": "Parser fixture"],
        ["id": archiveID, "thread_name": "Archived parser fixture"],
        ["id": oldID, "thread_name": "Old parser fixture"]
    ])

    try writeJSONL(root.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 1))-\(sessionID).jsonl"), [
        [
            "type": "session_meta",
            "session_id": sessionID,
            "cwd": "/tmp/Parser Project",
            "model": "gpt-5.5"
        ],
        tokenEvent(
            timestamp: isoString(daysAgo: 1, secondsOffset: 10),
            info: [
                "total_token_usage": tokenUsage(input: 1_000, cached: 200, output: 100, reasoning: 10, total: 1_100)
            ],
            limits: [
                "plan_type": "pro",
                "primary": [
                    "used_percent": 25.0,
                    "window_minutes": 300,
                    "resets_at": Int(Date().addingTimeInterval(3_600).timeIntervalSince1970)
                ],
                "secondary": [
                    "used_percent": 40.0,
                    "window_minutes": 10_080,
                    "resets_at": Int(Date().addingTimeInterval(86_400).timeIntervalSince1970)
                ],
                "rate_limit_reset_credits": [
                    "available": 2,
                    "items": [
                        [
                            "id": "reset-credit-1",
                            "label": "Reset Credit 1",
                            "expires_at": Int(Date().addingTimeInterval(7_200).timeIntervalSince1970)
                        ],
                        [
                            "id": "reset-credit-2",
                            "label": "Reset Credit 2",
                            "expires_at": Int(Date().addingTimeInterval(86_400).timeIntervalSince1970)
                        ]
                    ]
                ]
            ]
        ),
        [
            "type": "turn_context",
            "cwd": "/tmp/Parser Project",
            "model": "gpt-5.5"
        ],
        tokenEvent(
            timestamp: isoString(daysAgo: 1, secondsOffset: 20),
            info: [
                "total_token_usage": tokenUsage(input: 1_600, cached: 300, output: 180, reasoning: 20, total: 1_780)
            ]
        )
    ])

    try writeJSONL(root.appendingPathComponent("archived_sessions/rollout-\(currentDayString(daysAgo: 2))-\(archiveID).jsonl"), [
        [
            "type": "session_meta",
            "session_id": archiveID,
            "cwd": "/tmp/Archived Project",
            "model": "gpt-5.3-codex"
        ],
        tokenEvent(
            timestamp: isoString(daysAgo: 2),
            info: [
                "last_token_usage": tokenUsage(input: 300, cached: 100, output: 80, reasoning: 5, total: 380)
            ]
        )
    ])

    let oldSessionURL = root.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 20))-\(oldID).jsonl")
    try writeJSONL(oldSessionURL, [
        [
            "type": "session_meta",
            "session_id": oldID,
            "cwd": "/tmp/Old Parser Project",
            "model": "gpt-5.5"
        ],
        tokenEvent(
            timestamp: isoString(daysAgo: 20),
            info: [
                "last_token_usage": tokenUsage(input: 999, cached: 0, output: 1, reasoning: 0, total: 1_000)
            ]
        )
    ])
    try FileManager.default.setAttributes(
        [.modificationDate: makeDate(daysAgo: 20)],
        ofItemAtPath: oldSessionURL.path
    )

    return root
}

private func currentDayString(daysAgo: Int) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    return formatter.string(from: makeDate(daysAgo: daysAgo))
}

@MainActor
private func configuredStore() -> UsageStore {
    let store = UsageStore(preferences: isolatedPreferences())
    store.rates = [
        ModelRate(model: "gpt-5.5", inputPerMillion: 10.0, cachedInputPerMillion: 1.0, outputPerMillion: 20.0),
        ModelRate(model: "gpt-5.3-codex", inputPerMillion: 2.0, cachedInputPerMillion: 0.5, outputPerMillion: 8.0)
    ]
    store.entries = [
        makeEntry(
            id: "recent-1",
            daysAgo: 2,
            sessionID: "session-a",
            chatTitle: "Alpha, \"Chat\"",
            projectPath: "/tmp/Project One",
            model: "gpt-5.5",
            tokens: UsageTokens(input: 1_000, cachedInput: 400, output: 200, reasoningOutput: 50, total: 1_200)
        ),
        makeEntry(
            id: "recent-2",
            daysAgo: 1,
            sessionID: "session-a",
            chatTitle: "Alpha, \"Chat\"",
            projectPath: "/tmp/Project One",
            model: "gpt-5.3-codex",
            tokens: UsageTokens(input: 500, cachedInput: 100, output: 100, reasoningOutput: 20, total: 600)
        ),
        makeEntry(
            id: "old",
            daysAgo: 20,
            sessionID: "session-b",
            chatTitle: "Old chat",
            projectPath: "/tmp/Project Two",
            model: "gpt-5.5",
            tokens: UsageTokens(input: 0, cachedInput: 0, output: 0, reasoningOutput: 0, total: 1_000)
        )
    ]
    store.dateWindow = .sevenDays
    store.scopeMode = .all
    store.selectedScopeID = ""
    store.recompute()
    return store
}

private func isolatedPreferences() -> UserDefaults {
    let suite = "CodexUsageMonitorTests-\(UUID().uuidString)"
    let preferences = UserDefaults(suiteName: suite) ?? .standard
    preferences.removePersistentDomain(forName: suite)
    return preferences
}

@MainActor
private func testSevenDaySummaryAndCost() throws {
    let store = configuredStore()
    try requireEqual(store.summary.eventCount, 2, "7-day event count")
    try requireEqual(store.summary.sessionCount, 1, "7-day session count")
    try requireEqual(store.summary.tokens.total, 1_800, "7-day total tokens")
    try requireEqual(store.summary.tokens.cachedInput, 500, "cached input total")
    try requireEqual(store.summary.tokens.nonCachedInput, 1_000, "non-cached input total")
    try requireEqual(store.summary.tokens.reasoningOutput, 70, "reasoning total")
    try requireApprox(store.summary.cost, 0.01205, "7-day cost")
    try requireApprox(store.averageCostPerMillion, 6.694_444_444, "average cost per million")
    try requireApprox(store.thirtyDayCostPace, 0.051_642_857, "30-day cost pace")
    try requireEqual(store.projectRows.first?.label, "Project One", "project label")
    try requireEqual(store.projectRows.first?.tokens.total, 1_800, "project token total")
    try requireEqual(store.chatRows.first?.label, "Alpha, \"Chat\"", "chat label")
    try requireEqual(store.modelRows.count, 2, "model breakdown count")
    try requireEqual(store.dailyRows.count, 7, "daily trend covers seven calendar days")
    try requireEqual(store.dailyRows.filter { $0.tokens.total == 0 }.count, 5, "daily trend fills inactive days")
    try requireEqual(store.dailyRows.map { $0.tokens.total }.filter { $0 > 0 }.sorted(), [600, 1_200], "daily trend preserves active-day totals")
    try requireApprox(store.dailyRows.reduce(0) { $0 + $1.cost }, store.summary.cost, "daily trend cost matches summary")
    try requireEqual(store.costRows.map(\.id), ["input", "cached", "output"], "cost row order")
    try requireEqual(store.costRows[0].tokens, 1_000, "non-cached input cost tokens")
    try requireEqual(store.costRows[1].tokens, 500, "cached input cost tokens")
    try requireEqual(store.costRows[2].tokens, 300, "output cost tokens")
    try requireApprox(store.costRows[0].cost, 0.0068, "input cost component")
    try requireApprox(store.costRows[1].cost, 0.00045, "cached cost component")
    try requireApprox(store.costRows[2].cost, 0.0048, "output cost component")
    try requireApprox(store.costRows.reduce(0) { $0 + $1.cost }, store.summary.cost, "cost components sum to summary cost")
    try requireEqual(store.recentRows.count, 2, "recent activity row count")
    try requireEqual(store.recentRows.first?.title, "Alpha, \"Chat\"", "recent activity title")
    try requireEqual(store.recentRows.first?.detail, "Project One / gpt-5.3-codex", "recent activity detail")
    try requireEqual(store.recentRows.first?.tokens.total, 600, "recent activity tokens")
    try requireApprox(store.recentRows.first?.cost ?? -1, 0.00165, "recent activity cost")
}

@MainActor
private func testTodayWindowFiltersCurrentCalendarDay() throws {
    let preferences = isolatedPreferences()
    let store = UsageStore(preferences: preferences)
    store.rates = [
        ModelRate(model: "gpt-5.5", inputPerMillion: 10.0, cachedInputPerMillion: 1.0, outputPerMillion: 20.0)
    ]
    store.entries = [
        makeEntry(
            id: "today",
            daysAgo: 0,
            sessionID: "session-today",
            chatTitle: "Today chat",
            projectPath: "/tmp/Today Project",
            model: "gpt-5.5",
            tokens: UsageTokens(input: 1_000, cachedInput: 100, output: 200, reasoningOutput: 10, total: 1_200)
        ),
        makeEntry(
            id: "yesterday",
            daysAgo: 1,
            sessionID: "session-yesterday",
            chatTitle: "Yesterday chat",
            projectPath: "/tmp/Yesterday Project",
            model: "gpt-5.5",
            tokens: UsageTokens(input: 2_000, cachedInput: 0, output: 500, reasoningOutput: 20, total: 2_500)
        )
    ]
    store.dateWindow = .today
    store.recompute()

    try requireEqual(DateWindow.today.title, "Today", "today window title")
    try requireEqual(DateWindow.today.days, 1, "today scan-day coverage")
    try requireEqual(DateWindow.today.historyDays, 2, "today comparison history coverage")
    try requireEqual(store.summary.eventCount, 1, "today event count")
    try requireEqual(store.summary.tokens.total, 1_200, "today token total")
    try requireEqual(store.comparison.label, "yesterday", "today comparison label")
    try requireEqual(store.comparison.previousTokens, 2_500, "today previous token total")
    try requireEqual(store.comparison.tokenDelta, -1_300, "today token delta")
    try requireApprox(store.comparison.tokenDeltaPercent ?? 0, -0.52, "today token delta percent")
    try requireEqual(store.projectRows.first?.label, "Today Project", "today project label")
    try requireEqual(store.dailyRows.count, 1, "today daily trend row count")

    store.setDateWindow(.today)
    let reloaded = UsageStore(preferences: preferences)
    try requireEqual(reloaded.dateWindow, .today, "today window preference persists")
}

@MainActor
private func testThirtyDayTrendIncludesWholeSelectedWindow() throws {
    let store = UsageStore(preferences: isolatedPreferences())
    store.dateWindow = .thirtyDays
    store.entries = [0, 15, 29, 30].map { days in
        makeEntry(id: "day-\(days)", daysAgo: days, sessionID: "chat", chatTitle: "Trend",
                  projectPath: "/tmp/Trend", model: "gpt-6-astra",
                  tokens: UsageTokens(input: 100, cachedInput: 0, output: 10, reasoningOutput: 0, total: 110))
    }
    store.recompute()
    try requireEqual(store.dailyRows.count, 30, "30-day chart includes every selected calendar day")
    try requireEqual(store.dailyRows.first?.tokens.total, 110, "oldest selected day is visible")
    try requireEqual(store.dailyRows.filter { $0.tokens.total > 0 }.count, 3, "30-day chart includes usage older than two weeks")
    try requireEqual(store.dailyRows.reduce(0) { $0 + $1.tokens.total }, store.summary.tokens.total, "30-day chart token sum matches summary")
    try requireApprox(store.dailyRows.reduce(0) { $0 + $1.cost }, store.summary.cost, "30-day chart cost sum matches summary")
}

@MainActor
private func testRateLookupInvalidatesAfterEveryRateEdit() throws {
    let store = UsageStore(preferences: isolatedPreferences())
    store.dateWindow = .lifetime
    let alias = "openai/gpt-6-astra-2026-09-10"
    store.entries = [makeEntry(id: "rate-edit", daysAgo: 0, sessionID: "chat", chatTitle: "Rates",
                              projectPath: "/tmp/Rates", model: alias,
                              tokens: UsageTokens(input: 100, cachedInput: 20, output: 10, reasoningOutput: 0, total: 110))]
    store.rates = []
    store.recompute()
    try requireEqual(store.pricingCoverage.pricedTokens, 0, "missing rate starts unpriced")
    store.rates = [ModelRate(model: "gpt-6-astra", inputPerMillion: 10, cachedInputPerMillion: 1, outputPerMillion: 50)]
    store.recompute()
    try requireApprox(store.summary.cost, 0.00132, "adding a rate invalidates cached misses")
    store.rates[0].inputPerMillion = 20
    store.recompute()
    try requireApprox(store.summary.cost, 0.00212, "in-place edits invalidate resolved aliases")
    store.rates.append(ModelRate(model: alias, inputPerMillion: 1, cachedInputPerMillion: 1, outputPerMillion: 1))
    store.recompute()
    try requireApprox(store.summary.cost, 0.00011, "exact snapshot overrides canonical price")
    store.rates.removeLast()
    store.recompute()
    try requireApprox(store.summary.cost, 0.00212, "deleting an override restores canonical pricing")
    store.rates.removeAll()
    store.recompute()
    try requireApprox(store.summary.cost, 0, "removing all rates clears cached prices")
    try requireEqual(store.unpricedModelNames, [alias], "coverage agrees with rate removal")
    store.applyRates([])
    try requireApprox(store.summary.cost, 0.00132, "applying an empty catalog restores official defaults")
}

@MainActor
private func testRecentActivitySelectsNewestAndPreservesTies() throws {
    let store = UsageStore(preferences: isolatedPreferences())
    store.dateWindow = .lifetime
    let now = Date()
    store.entries = (0..<12).map { index in
        UsageEntry(id: "event-\(index)", timestamp: now.addingTimeInterval(index >= 7 ? 0 : -Double(index) * 3600),
                   sessionID: "chat", chatTitle: "Recent", projectPath: "/tmp/Recent", model: "gpt-6-astra",
                   tokens: UsageTokens(input: 100, cachedInput: 0, output: 10, reasoningOutput: 0, total: 110),
                   sourceFile: "synthetic.jsonl:\(index)")
    }
    store.recompute()
    try requireEqual(store.recentRows.map(\.id), ["event-0", "event-7", "event-8", "event-9", "event-10", "event-11"], "recent activity is chronological and stable for equal timestamps")
    try requireEqual(store.summary.eventCount, 12, "recent selection does not truncate summary")
    store.entries.removeAll()
    store.recompute()
    try require(store.recentRows.isEmpty, "empty history clears recent activity")
}

@MainActor
private func testUnfilteredBreakdownsMatchCompleteOptions() throws {
    let store = UsageStore(preferences: isolatedPreferences())
    store.dateWindow = .lifetime
    store.entries = (0..<12).reversed().map { index in
        makeEntry(id: "row-\(index)", daysAgo: 0, sessionID: "chat-\(index)", chatTitle: "Chat \(index)",
                  projectPath: "/tmp/Project \(index)", model: "model-\(index)",
                  tokens: UsageTokens(input: 100, cachedInput: 0, output: 0, reasoningOutput: 0, total: 100))
    }
    for mode in ScopeMode.allCases {
        store.scopeMode = mode
        store.selectedScopeID = ""
        store.recompute()
        try requireEqual(store.projectRows.map(\.id), Array(store.projectOptionRows.prefix(8)).map(\.id), "unfiltered project rows match options")
        try requireEqual(store.chatRows.map(\.id), Array(store.chatOptionRows.prefix(8)).map(\.id), "unfiltered chat rows match options")
        try requireEqual(store.modelRows.map(\.id), Array(store.modelOptionRows.prefix(8)).map(\.id), "unfiltered model rows match options")
        try requireEqual(store.projectRows.map(\.id), store.projectOptionRows.map(\.id).sorted().prefix(8).map { $0 }, "tied rows keep deterministic ordering")
    }
    store.scopeMode = .project
    store.selectedScopeID = "/tmp/Project 1"
    store.recompute()
    try requireEqual(store.projectRows.map(\.id), ["/tmp/Project 1"], "a selected scope still gets its own breakdown")
    try requireEqual(store.projectOptionRows.count, 12, "scope picker retains all options")
}

@MainActor
private func testLogDiscoveryKeepsBoundedNewestFiles() throws {
    let root = try makeTemporaryCodexHome()
    defer { try? FileManager.default.removeItem(at: root) }
    var files: [(url: URL, modifiedAt: Date)] = []
    for index in 0..<180 {
        let folder = index.isMultiple(of: 2) ? "sessions" : "archived_sessions"
        let url = root.appendingPathComponent("\(folder)/file-\(index).jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        let modifiedAt = Date(timeIntervalSince1970: Double(index / 3))
        try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: url.path)
        files.append((url, modifiedAt))
    }
    try FileManager.default.createDirectory(at: root.appendingPathComponent("sessions/not-a-file.jsonl"), withIntermediateDirectories: true)
    let expected = files.sorted { lhs, rhs in
        lhs.modifiedAt == rhs.modifiedAt ? lhs.url.path > rhs.url.path : lhs.modifiedAt > rhs.modifiedAt
    }.prefix(64).map { $0.url.resolvingSymlinksInPath().path }
    try requireEqual(SessionLogDiscovery.recentFiles(codexHome: root).map { $0.resolvingSymlinksInPath().path }, expected, "bounded discovery matches full-sort results, including timestamp ties")
    try require(SessionLogDiscovery.candidates(codexHome: root).count <= 68, "discovery leaves file descriptor headroom")
}

@MainActor
private func testLogWatcherRejectsObsoleteDiscoveryAndReopensReplacedFiles() throws {
    let root = try makeTemporaryCodexHome()
    defer { try? FileManager.default.removeItem(at: root) }
    let oldHome = root.appendingPathComponent("old")
    let newHome = root.appendingPathComponent("new")
    try FileManager.default.createDirectory(at: oldHome, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: newHome, withIntermediateDirectories: true)
    let oldFile = oldHome.appendingPathComponent("old.jsonl")
    let newFile = newHome.appendingPathComponent("new.jsonl")
    try Data().write(to: oldFile)
    try Data().write(to: newFile)
    let began = DispatchSemaphore(value: 0)
    let unblock = DispatchSemaphore(value: 0)
    let watcher = CodexLogWatcher { home in
        guard !Thread.isMainThread else { return [] }
        if home == oldHome.standardizedFileURL {
            began.signal()
            _ = unblock.wait(timeout: .now() + 5)
            return [oldFile]
        }
        return [newFile]
    }
    defer { watcher.stop(); unblock.signal() }
    watcher.start(codexHome: oldHome)
    try require(waitUntil(timeout: 2) { began.wait(timeout: .now()) == .success }, "discovery starts on a background queue")
    watcher.start(codexHome: newHome)
    unblock.signal()
    try require(waitUntil(timeout: 3) { watcher.watchedPaths == Set([newFile.path]) }, "obsolete discovery cannot reattach the old folder")
    try FileManager.default.removeItem(at: newFile)
    try require(waitUntil(timeout: 2) { watcher.watchedPaths.isEmpty }, "deleted file retires its old descriptor")
    try Data().write(to: newFile)
    watcher.start(codexHome: newHome)
    try require(waitUntil(timeout: 2) { watcher.watchedPaths == Set([newFile.path]) }, "replaced path can be watched again")
    var changes = 0
    watcher.onChange = { changes += 1 }
    try appendJSONL(newFile, ["test": "one"])
    try appendJSONL(newFile, ["test": "two"])
    try require(waitUntil(timeout: 3) { changes == 1 }, "file writes are debounced into a main-actor callback")
    watcher.stop()
    try require(watcher.watchedPaths.isEmpty, "stop closes every watch")
}

@MainActor
private func testCalendarWindowBoundaries() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Kuala_Lumpur") ?? .current
    let now = try requireDate(calendar.date(from: DateComponents(
        year: 2026,
        month: 7,
        day: 10,
        hour: 15,
        minute: 30
    )), "calendar fixture now")
    let today = try requireDate(calendar.date(from: DateComponents(year: 2026, month: 7, day: 10)), "calendar fixture today")
    let sevenDayStart = try requireDate(calendar.date(byAdding: .day, value: -6, to: today), "seven-day start fixture")
    let thirtyDayStart = try requireDate(calendar.date(byAdding: .day, value: -29, to: today), "thirty-day start fixture")

    try requireEqual(DateWindow.today.startDate(now: now, calendar: calendar), today, "today starts at local midnight")
    try requireEqual(DateWindow.sevenDays.startDate(now: now, calendar: calendar), sevenDayStart, "seven-day window includes seven calendar days")
    try requireEqual(DateWindow.thirtyDays.startDate(now: now, calendar: calendar), thirtyDayStart, "thirty-day window includes thirty calendar days")
    try require(DateWindow.lifetime.startDate(now: now, calendar: calendar) == nil, "lifetime has no start boundary")
}

@MainActor
private func testComparisonUsesSelectedScope() throws {
    let store = UsageStore(preferences: isolatedPreferences())
    store.rates = [
        ModelRate(model: "gpt-5.5", inputPerMillion: 10.0, cachedInputPerMillion: 1.0, outputPerMillion: 20.0)
    ]
    store.entries = [
        makeEntry(
            id: "current-a",
            daysAgo: 1,
            sessionID: "session-current-a",
            chatTitle: "Current A",
            projectPath: "/tmp/Project A",
            model: "gpt-5.5",
            tokens: UsageTokens(input: 1_000, cachedInput: 0, output: 0, reasoningOutput: 0, total: 1_000)
        ),
        makeEntry(
            id: "current-b",
            daysAgo: 1,
            sessionID: "session-current-b",
            chatTitle: "Current B",
            projectPath: "/tmp/Project B",
            model: "gpt-5.5",
            tokens: UsageTokens(input: 3_000, cachedInput: 0, output: 0, reasoningOutput: 0, total: 3_000)
        ),
        makeEntry(
            id: "previous-a",
            daysAgo: 10,
            sessionID: "session-previous-a",
            chatTitle: "Previous A",
            projectPath: "/tmp/Project A",
            model: "gpt-5.5",
            tokens: UsageTokens(input: 400, cachedInput: 0, output: 0, reasoningOutput: 0, total: 400)
        ),
        makeEntry(
            id: "previous-b",
            daysAgo: 10,
            sessionID: "session-previous-b",
            chatTitle: "Previous B",
            projectPath: "/tmp/Project B",
            model: "gpt-5.5",
            tokens: UsageTokens(input: 9_000, cachedInput: 0, output: 0, reasoningOutput: 0, total: 9_000)
        )
    ]
    store.dateWindow = .sevenDays
    store.scopeMode = .project
    store.selectedScopeID = "/tmp/Project A"
    store.recompute()

    try requireEqual(DateWindow.sevenDays.historyDays, 14, "7-day comparison history coverage")
    try requireEqual(DateWindow.thirtyDays.historyDays, 60, "30-day comparison history coverage")
    try requireEqual(store.summary.tokens.total, 1_000, "scoped current comparison tokens")
    try requireEqual(store.comparison.label, "previous 7d", "7-day comparison label")
    try requireEqual(store.comparison.previousTokens, 400, "scoped previous comparison tokens")
    try requireEqual(store.comparison.tokenDelta, 600, "scoped comparison token delta")
    try requireApprox(store.comparison.tokenDeltaPercent ?? 0, 1.5, "scoped comparison token delta percent")
}

@MainActor
private func testScopeFiltering() throws {
    let store = configuredStore()
    store.setScopeMode(.project)
    store.setSelectedScope("/tmp/Project One")
    try requireEqual(store.summary.eventCount, 2, "selected project event count")
    try requireEqual(store.summary.tokens.total, 1_800, "selected project tokens")

    store.setSelectedScope("/tmp/Missing")
    try requireEqual(store.summary.eventCount, 0, "missing project event count")
    try requireEqual(store.summary.tokens.total, 0, "missing project tokens")
    try requireEqual(store.recentRows.count, 0, "missing project recent activity rows")

    store.setScopeMode(.chat)
    store.setSelectedScope("session-a")
    try requireEqual(store.summary.eventCount, 2, "selected chat event count")

    store.setScopeMode(.model)
    store.setSelectedScope("gpt-5.3-codex")
    try requireEqual(store.summary.eventCount, 1, "selected model event count")
    try requireEqual(store.summary.tokens.total, 600, "selected model tokens")
    try requireApprox(store.summary.cost, 0.00165, "selected model cost")
}

@MainActor
private func testScopeOptionsIncludeAllProjectsChatsAndModels() throws {
    let store = UsageStore(preferences: isolatedPreferences())
    store.rates = [
        ModelRate(model: "gpt-5.5", inputPerMillion: 10.0, cachedInputPerMillion: 1.0, outputPerMillion: 20.0)
    ]
    store.entries = (1...10).map { index in
        makeEntry(
            id: "scope-option-\(index)",
            daysAgo: 1,
            sessionID: "session-\(index)",
            chatTitle: "Chat \(index)",
            projectPath: "/tmp/Project \(index)",
            model: "model-\(index)",
            tokens: UsageTokens(input: index * 100, cachedInput: 0, output: 10, reasoningOutput: 0, total: index * 100 + 10)
        )
    }
    store.dateWindow = .sevenDays
    store.scopeMode = .all
    store.selectedScopeID = ""
    store.recompute()

    try requireEqual(store.projectRows.count, 8, "display project breakdown stays capped")
    try requireEqual(store.chatRows.count, 8, "display chat breakdown stays capped")
    try requireEqual(store.modelRows.count, 8, "display model breakdown stays capped")
    try requireEqual(store.projectOptionRows.count, 10, "project filter options include all projects")
    try requireEqual(store.chatOptionRows.count, 10, "chat filter options include all chats")
    try requireEqual(store.modelOptionRows.count, 10, "model filter options include all models")
    try require(store.projectOptionRows.contains { $0.id == "/tmp/Project 1" }, "low-usage project is selectable")
    try require(store.chatOptionRows.contains { $0.id == "session-1" }, "low-usage chat is selectable")
    try require(store.modelOptionRows.contains { $0.id == "model-1" }, "low-usage model is selectable")

    store.setScopeMode(.project)
    store.setSelectedScope("/tmp/Project 1")
    try requireEqual(store.summary.eventCount, 1, "low-usage project filter event count")
    try requireEqual(store.summary.tokens.total, 110, "low-usage project filter tokens")

    store.setScopeMode(.model)
    store.setSelectedScope("model-1")
    try requireEqual(store.summary.eventCount, 1, "low-usage model filter event count")
    try requireEqual(store.summary.tokens.total, 110, "low-usage model filter tokens")
}

@MainActor
private func testCSVExportEscaping() throws {
    let store = configuredStore()
    let csv = store.csvString()
    let lines = csv.split(separator: "\n", omittingEmptySubsequences: false)
    try requireEqual(lines.count, 4, "CSV line count including trailing blank")
    try require(csv.hasPrefix("timestamp,project,chat,model,input_tokens"), "CSV header")
    try require(csv.contains("\"Alpha, \"\"Chat\"\"\""), "CSV escapes comma and quotes in chat title")
    try require(csv.contains("0.010400"), "CSV includes first row cost")
    try require(csv.contains("0.001650"), "CSV includes second row cost")
    try require(!csv.contains("Old chat"), "CSV respects current date window")
}

@MainActor
private func testLifetimeIncludesOlderRowsAndTotalOnlyCost() throws {
    let store = configuredStore()
    store.dateWindow = .lifetime
    store.scopeMode = .all
    store.selectedScopeID = ""
    store.recompute()

    try requireEqual(store.summary.eventCount, 3, "lifetime event count")
    try requireEqual(store.summary.sessionCount, 2, "lifetime session count")
    try requireEqual(store.summary.tokens.total, 2_800, "lifetime total tokens")
    try requireApprox(store.summary.cost, 0.02205, "lifetime cost includes total-only fallback")
    try require(store.costRows.contains { $0.id == "total" && $0.tokens == 1_000 }, "lifetime shows total-only cost component")
    try require(!store.comparison.isVisible, "lifetime comparison hidden")
}

@MainActor
private func testSummaryText() throws {
    let store = configuredStore()
    let summary = store.summaryText()
    try require(summary.contains("Codex Usage Monitor"), "summary title")
    try require(summary.contains("Window: 7 days"), "summary window")
    try require(summary.contains("Scope: All activity"), "summary scope")
    try require(summary.contains("Status: Ready"), "summary health status")
    try require(summary.contains("Tokens: 1.8K"), "summary token compact number")
    try require(summary.contains("Estimated cost: $0.01"), "summary cost")
    try require(summary.contains("Pricing coverage: 100% (1.8K of 1.8K logged tokens)"), "summary pricing coverage")
    try require(summary.contains("Average cost / 1M tokens: $6.69"), "summary average cost")
    try require(summary.contains("30-day cost pace: $0.05"), "summary cost pace")
    try require(summary.contains("Compared with previous 7d: +1.8K tokens"), "summary comparison")
    try require(summary.contains("Cost mix: Input $0.01, Cached $0.00, Output $0.00"), "summary cost mix")
    try require(summary.contains("Pricing limits: \(UsageStore.defaultRateLimitations)"), "summary pricing limitations")
}

@MainActor
private func testTouchBarSummaryText() throws {
    let store = configuredStore()
    try requireEqual(store.touchBarSummary, "7d 1.8K tokens $0.01", "touch bar seven-day summary")

    store.dateWindow = .lifetime
    store.recompute()
    try requireEqual(store.touchBarSummary, "Life 2.8K tokens $0.02", "touch bar lifetime summary")
}

@MainActor
private func testUsageHealthStatus() throws {
    let freshStore = UsageStore(preferences: isolatedPreferences())
    freshStore.recompute()
    try requireEqual(freshStore.healthStatus.title, "Waiting for first scan", "first-scan health title")
    try requireEqual(freshStore.healthStatus.action, .refresh, "first-scan health action")

    let wrongFolder = FileManager.default.temporaryDirectory.appendingPathComponent("CodexUsageMonitorWrongFolder-\(UUID().uuidString)")
    defer {
        try? FileManager.default.removeItem(at: wrongFolder)
    }
    try FileManager.default.createDirectory(at: wrongFolder, withIntermediateDirectories: true)
    let wrongFolderStore = UsageStore(codexHome: wrongFolder, preferences: isolatedPreferences())
    wrongFolderStore.loadFromDiskSynchronously()
    try requireEqual(wrongFolderStore.healthStatus.title, "Not a Codex log folder", "wrong-folder health title")
    try requireEqual(wrongFolderStore.healthStatus.level, .warning, "wrong-folder health level")
    try requireEqual(wrongFolderStore.healthStatus.action, .chooseLogs, "wrong-folder health action")

    let emptyCodexHome = try makeTemporaryCodexHome()
    defer {
        try? FileManager.default.removeItem(at: emptyCodexHome)
    }
    let emptyStore = UsageStore(codexHome: emptyCodexHome, preferences: isolatedPreferences())
    emptyStore.loadFromDiskSynchronously()
    try requireEqual(emptyStore.healthStatus.title, "No Codex logs found", "empty-log health title")
    try requireEqual(emptyStore.healthStatus.level, .warning, "empty-log health level")
    try requireEqual(emptyStore.healthStatus.action, .openLogs, "empty-log health action")

    let metadataOnlyHome = try makeTemporaryCodexHome()
    defer {
        try? FileManager.default.removeItem(at: metadataOnlyHome)
    }
    try writeJSONL(metadataOnlyHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 0))-019metadata-only.jsonl"), [
        [
            "type": "session_meta",
            "session_id": "019metadata-only",
            "cwd": "/tmp/Metadata Only",
            "model": "gpt-5.5"
        ]
    ])
    let metadataOnlyStore = UsageStore(codexHome: metadataOnlyHome, preferences: isolatedPreferences())
    metadataOnlyStore.loadFromDiskSynchronously()
    try requireEqual(metadataOnlyStore.healthStatus.title, "No token events loaded", "metadata-only health title")
    try requireEqual(metadataOnlyStore.healthStatus.action, .openLogs, "metadata-only health action")

    let filteredStore = configuredStore()
    filteredStore.setScopeMode(.project)
    filteredStore.setSelectedScope("/tmp/Missing")
    try requireEqual(filteredStore.healthStatus.title, "Filter has no matches", "empty-filter health title")
    try requireEqual(filteredStore.healthStatus.action, .clearFilter, "empty-filter health action")

    let unpricedStore = configuredStore()
    unpricedStore.entries.append(
        makeEntry(
            id: "health-unknown-model",
            daysAgo: 1,
            sessionID: "session-health",
            chatTitle: "Health unknown model",
            projectPath: "/tmp/Health",
            model: "gpt-future-health",
            tokens: UsageTokens(input: 900, cachedInput: 0, output: 100, reasoningOutput: 0, total: 1_000)
        )
    )
    unpricedStore.recompute()
    try requireEqual(unpricedStore.healthStatus.title, "Cost estimate incomplete", "unpriced health title")
    try requireEqual(unpricedStore.healthStatus.detail, "1 model needs rates. 64.2% of logged tokens are priced.", "unpriced health detail grammar")
    try requireEqual(unpricedStore.healthStatus.level, .warning, "unpriced health level")
    try requireEqual(unpricedStore.healthStatus.action, .addRates, "unpriced health action")
}

@MainActor
private func testPreferencesPersistFiltersAndRates() throws {
    let preferences = isolatedPreferences()
    let firstStore = UsageStore(preferences: preferences)
    firstStore.rates = [
        ModelRate(model: "custom-model", inputPerMillion: 3.0, cachedInputPerMillion: 0.3, outputPerMillion: 9.0)
    ]
    firstStore.setDateWindow(.thirtyDays)
    firstStore.setScopeMode(.project)
    firstStore.setSelectedScope("/tmp/Saved Project")
    firstStore.saveRates()

    let secondStore = UsageStore(preferences: preferences)
    try requireEqual(secondStore.dateWindow, .thirtyDays, "saved date window")
    try requireEqual(secondStore.scopeMode, .project, "saved scope mode")
    try requireEqual(secondStore.selectedScopeID, "/tmp/Saved Project", "saved selected scope")
    try requireEqual(secondStore.rates.first?.model, "custom-model", "saved rate model")
    try requireApprox(secondStore.rates.first?.inputPerMillion ?? -1, 3.0, "saved input rate")

    secondStore.setScopeMode(.model)
    secondStore.setSelectedScope("custom-model")
    let thirdStore = UsageStore(preferences: preferences)
    try requireEqual(thirdStore.scopeMode, .model, "model scope mode saved")
    try requireEqual(thirdStore.selectedScopeID, "custom-model", "model selected scope saved")

    thirdStore.setScopeMode(.all)
    let fourthStore = UsageStore(preferences: preferences)
    try requireEqual(fourthStore.scopeMode, .all, "scope mode reset saved")
    try requireEqual(fourthStore.selectedScopeID, "", "selected scope cleared")
}

@MainActor
private func testCodexHomePreferenceCanBeChangedAndReset() throws {
    let preferences = isolatedPreferences()
    let customHome = FileManager.default.temporaryDirectory
        .appendingPathComponent("CodexUsageMonitorCustomHome-\(UUID().uuidString)")
        .appendingPathComponent(".codex")
    defer {
        try? FileManager.default.removeItem(at: customHome.deletingLastPathComponent())
    }
    try FileManager.default.createDirectory(at: customHome.appendingPathComponent("sessions"), withIntermediateDirectories: true)

    let store = UsageStore(preferences: preferences)
    try require(store.usesDefaultCodexHome, "default codex home starts enabled")
    try requireEqual(store.codexHomeDisplayPath, "~/.codex", "default codex home display path")

    store.setCodexHome(customHome)
    try require(!store.usesDefaultCodexHome, "custom codex home enabled")
    try requireEqual(store.codexHomeURL.path, customHome.standardizedFileURL.path, "custom codex home path")
    try requireEqual(store.scanDiagnostics.codexHomePath, customHome.standardizedFileURL.path, "custom codex home diagnostics path")
    try require(store.codexHomeDisplayPath.contains(customHome.deletingLastPathComponent().lastPathComponent), "custom codex home display path")

    let reloaded = UsageStore(preferences: preferences)
    try requireEqual(reloaded.codexHomeURL.path, customHome.standardizedFileURL.path, "custom codex home persists")

    reloaded.resetCodexHome()
    try require(reloaded.usesDefaultCodexHome, "codex home reset to default")
    let afterReset = UsageStore(preferences: preferences)
    try require(afterReset.usesDefaultCodexHome, "reset codex home persists")
    try requireEqual(afterReset.codexHomeURL.path, UsageStore.defaultCodexHomeURL.path, "reset codex home path")
}

@MainActor
private func testUnpricedModelsCanBeAddedToRates() throws {
    let store = configuredStore()
    store.entries.append(
        makeEntry(
            id: "unknown-model",
            daysAgo: 1,
            sessionID: "session-c",
            chatTitle: "Unknown model chat",
            projectPath: "/tmp/Project Three",
            model: "gpt-future-codex-special",
            tokens: UsageTokens(input: 1_000, cachedInput: 0, output: 100, reasoningOutput: 0, total: 1_100)
        )
    )
    store.recompute()

    try requireEqual(store.unpricedModelNames, ["gpt-future-codex-special"], "unpriced model detection")
    try requireEqual(store.pricingCoverage.pricedTokens, 1_800, "unpriced coverage priced tokens")
    try requireEqual(store.pricingCoverage.observedTokens, 2_900, "unpriced coverage observed tokens")
    try requireEqual(store.pricingCoverage.percentText, "62%", "unpriced coverage percent")
    try require(store.touchBarSummary.contains("62% priced"), "Touch Bar marks incomplete pricing")
    try requireApprox(store.summary.cost, 0.01205, "unpriced model does not silently add cost")

    store.addMissingRateRows()
    try require(store.rates.contains { $0.model == "gpt-future-codex-special" }, "missing rate row added")
    try requireEqual(store.unpricedModelNames, ["gpt-future-codex-special"], "zero placeholder still needs rate")

    guard let index = store.rates.firstIndex(where: { $0.model == "gpt-future-codex-special" }) else {
        throw TestFailure(description: "missing added rate row")
    }
    store.rates[index].inputPerMillion = 4.0
    store.rates[index].cachedInputPerMillion = 0.4
    store.rates[index].outputPerMillion = 8.0
    store.saveRates()

    try requireEqual(store.unpricedModelNames, [], "priced model warning clears")
    try requireEqual(store.pricingCoverage.percentText, "100%", "priced model restores complete coverage")
    try requireApprox(store.summary.cost, 0.01685, "custom model rate contributes cost")

    let unknownStore = UsageStore(preferences: isolatedPreferences())
    unknownStore.entries = [
        makeEntry(
            id: "unknown-model-id",
            daysAgo: 1,
            sessionID: "unknown-model-id",
            chatTitle: "Missing model metadata",
            projectPath: "/tmp/Unknown",
            model: "",
            tokens: UsageTokens(input: 100, cachedInput: 0, output: 10, reasoningOutput: 0, total: 110)
        )
    ]
    unknownStore.recompute()
    try requireEqual(unknownStore.unpricedModelNames, ["unknown"], "missing model metadata has a stable rate name")
    unknownStore.addMissingRateRows()
    try require(unknownStore.rates.contains { $0.model == "unknown" }, "missing model metadata receives an editable rate row")
}

@MainActor
private func testPricingCoverageAndSnapshotAliases() throws {
    let store = UsageStore(preferences: isolatedPreferences())
    store.rates = [
        ModelRate(model: "gpt-5.5", inputPerMillion: 10.0, cachedInputPerMillion: 1.0, outputPerMillion: 20.0),
        ModelRate(model: "gpt-5.4-pro", inputPerMillion: 30.0, cachedInputPerMillion: 0, outputPerMillion: 180.0)
    ]
    store.entries = [
        makeEntry(
            id: "snapshot-base",
            daysAgo: 1,
            sessionID: "snapshot-base",
            chatTitle: "Base snapshot",
            projectPath: "/tmp/Pricing",
            model: "gpt-5.5-2026-04-23",
            tokens: UsageTokens(input: 1_000, cachedInput: 400, output: 200, reasoningOutput: 0, total: 1_200)
        ),
        makeEntry(
            id: "snapshot-provider",
            daysAgo: 1,
            sessionID: "snapshot-provider",
            chatTitle: "Provider snapshot",
            projectPath: "/tmp/Pricing",
            model: "openai/gpt-5.4-pro-2026-03-05",
            tokens: UsageTokens(input: 1_000, cachedInput: 0, output: 100, reasoningOutput: 0, total: 1_100)
        ),
        makeEntry(
            id: "similar-name",
            daysAgo: 1,
            sessionID: "similar-name",
            chatTitle: "Similar name",
            projectPath: "/tmp/Pricing",
            model: "gpt-5.5-prototype",
            tokens: UsageTokens(input: 1_000, cachedInput: 0, output: 0, reasoningOutput: 0, total: 1_000)
        ),
        makeEntry(
            id: "partial-pro",
            daysAgo: 1,
            sessionID: "partial-pro",
            chatTitle: "Partial Pro coverage",
            projectPath: "/tmp/Pricing",
            model: "openai/gpt-5.4-pro-2026-03-05",
            tokens: UsageTokens(input: 1_000, cachedInput: 400, output: 0, reasoningOutput: 0, total: 1_000)
        )
    ]
    store.dateWindow = .sevenDays
    store.recompute()

    try requireApprox(store.summary.cost, 0.0764, "snapshot aliases use canonical rates")
    try requireEqual(store.pricingCoverage.pricedTokens, 2_900, "partial rates count only priced components")
    try requireEqual(store.pricingCoverage.observedTokens, 4_300, "pricing coverage counts all observed components")
    try requireEqual(store.pricingCoverage.percentText, "67.4%", "pricing coverage percentage")
    try requireEqual(
        store.unpricedModelNames,
        ["gpt-5.5-prototype", "openai/gpt-5.4-pro-2026-03-05"],
        "safe aliases do not price semantic lookalikes and partial rows stay visible"
    )
    let rateCountBeforeAdding = store.rates.count
    store.addMissingRateRows()
    try requireEqual(store.rates.count, rateCountBeforeAdding + 1, "add rates creates only the truly missing row")
    try require(store.rates.contains { $0.model == "gpt-5.5-prototype" }, "lookalike model receives an editable row")
    try require(!store.rates.contains { $0.model == "openai/gpt-5.4-pro-2026-03-05" }, "partial snapshot does not shadow its canonical rate")

    store.entries = [
        makeEntry(
            id: "invalid-snapshot-date",
            daysAgo: 1,
            sessionID: "invalid-snapshot-date",
            chatTitle: "Invalid snapshot date",
            projectPath: "/tmp/Pricing",
            model: "gpt-5.5-2026-02-31",
            tokens: UsageTokens(input: 500, cachedInput: 0, output: 0, reasoningOutput: 0, total: 500)
        )
    ]
    store.recompute()
    try requireApprox(store.summary.cost, 0, "invalid snapshot dates do not inherit a rate")
    try requireEqual(store.unpricedModelNames, ["gpt-5.5-2026-02-31"], "invalid snapshot dates stay unpriced")
}

@MainActor
private func testCustomRateRowsCanBeEditedAndSanitized() throws {
    let preferences = isolatedPreferences()
    let store = UsageStore(preferences: preferences)
    store.rates = [
        ModelRate(model: "base-model", inputPerMillion: 1.0, cachedInputPerMillion: 0.1, outputPerMillion: 2.0)
    ]

    store.addCustomRateRow()
    try requireEqual(store.rates.count, 2, "custom rate row added")
    try requireEqual(store.rates.last?.model, "custom-model", "custom rate default name")

    store.rates[1].model = " custom-priced-model "
    store.rates[1].inputPerMillion = 4.0
    store.rates[1].cachedInputPerMillion = -1.0
    store.rates[1].outputPerMillion = 8.0
    store.rates.append(ModelRate(model: "custom-priced-model", inputPerMillion: 99.0, cachedInputPerMillion: 99.0, outputPerMillion: 99.0))
    store.rates.append(ModelRate(model: "   ", inputPerMillion: 99.0, cachedInputPerMillion: 99.0, outputPerMillion: 99.0))
    store.saveRates()

    try requireEqual(store.rates.count, 2, "saved rates drop duplicate and blank model rows")
    try requireEqual(store.rates[1].model, "custom-priced-model", "saved rate trims model name")
    try requireApprox(store.rates[1].cachedInputPerMillion, 0, "negative cached rate clamps")

    let reloaded = UsageStore(preferences: preferences)
    try requireEqual(reloaded.rates.count, 2, "sanitized rates persist")
    try requireEqual(reloaded.rates[1].model, "custom-priced-model", "custom model persists")

    reloaded.removeRate(at: 1)
    try requireEqual(reloaded.rates.count, 1, "custom rate row removed")
    reloaded.saveRates()
    let afterRemove = UsageStore(preferences: preferences)
    try requireEqual(afterRemove.rates.count, 1, "removed rate persists")

    afterRemove.removeRate(at: 12)
    try requireEqual(afterRemove.rates.count, 1, "invalid remove ignored")
}

@MainActor
private func testRateDraftsStayTransactionalUntilApplied() throws {
    let store = configuredStore()
    let originalRates = store.rates
    let originalCost = store.summary.cost

    var draft = store.ratesByAddingCustomRow(to: store.rates)
    draft[0].inputPerMillion = 20.0

    try requireEqual(store.rates, originalRates, "draft changes do not mutate live rates")
    try requireApprox(store.summary.cost, originalCost, "draft changes do not alter live estimates")
    try requireEqual(draft.count, originalRates.count + 1, "draft can add a custom rate row")
    try requireEqual(draft.last?.model, "custom-model", "draft custom row gets a stable name")

    store.applyRates(draft)

    try requireEqual(store.rates.count, originalRates.count + 1, "apply commits the draft")
    try requireApprox(store.rates[0].inputPerMillion, 20.0, "apply commits edited rate values")
    try require(store.summary.cost > originalCost, "apply recomputes the cost estimate")
}

@MainActor
private func testDefaultRateSourceAndReset() throws {
    try require(UsageStore.defaultRateSourceSummary.contains("OpenAI API Standard rates"), "default rate source profile")
    try require(UsageStore.defaultRateSourceSummary.contains("2026-12-14"), "default rate source date")
    try requireEqual(UsageStore.defaultRateSourceURL.absoluteString, "https://developers.openai.com/api/docs/pricing", "default rate source URL")
    try require(UsageStore.defaultRateLimitations.contains("cache writes"), "default rate limitations disclose missing cache writes")
    try require(UsageStore.defaultRateLimitations.contains("above 272K"), "default rate limitations disclose long-context multiplier")
    try require(UsageStore.defaultRateLimitations.contains("Total-only rows use the input rate"), "default rate limitations disclose total-only estimate basis")
    try requireEqual(UsageStore.defaultRates.first?.model, "gpt-6.3-astra", "latest default model is first")
    try requireApprox(UsageStore.defaultRates.first?.inputPerMillion ?? -1, 8.0, "GPT-6.3 input rate")
    try requireApprox(UsageStore.defaultRates.first?.cachedInputPerMillion ?? -1, 0.4, "GPT-6.3 cached rate")
    try requireApprox(UsageStore.defaultRates.first?.outputPerMillion ?? -1, 40.0, "GPT-6.3 output rate")
    try requireApprox(UsageStore.defaultRates.first { $0.model == "gpt-5.6-sol" }?.inputPerMillion ?? -1, 5.0, "GPT-5.6 Sol input rate")
    try requireApprox(UsageStore.defaultRates.first { $0.model == "gpt-5.6-terra" }?.outputPerMillion ?? -1, 12.0, "GPT-5.6 Terra output rate")
    try requireApprox(UsageStore.defaultRates.first { $0.model == "gpt-5.6-luna" }?.cachedInputPerMillion ?? -1, 0.02, "GPT-5.6 Luna cached rate")
    try requireApprox(UsageStore.defaultRates.first { $0.model == "gpt-5.5-pro" }?.cachedInputPerMillion ?? -1, 0, "Pro cached rate remains unconfigured")

    let preferences = isolatedPreferences()
    let store = UsageStore(preferences: preferences)
    store.rates = [
        ModelRate(model: "custom-only", inputPerMillion: 9.0, cachedInputPerMillion: 1.0, outputPerMillion: 18.0)
    ]
    store.saveRates()
    store.resetRates()
    try requireEqual(store.rates, UsageStore.defaultRates, "reset restores official default rates")

    let reloaded = UsageStore(preferences: preferences)
    try requireEqual(reloaded.rates, UsageStore.defaultRates, "reset default rates persist")
}

@MainActor
private func testDefaultRateCatalogMigration() throws {
    let preferences = isolatedPreferences()
    let legacyRates = [
        ModelRate(model: "gpt-5.6-sol", inputPerMillion: 0, cachedInputPerMillion: 0, outputPerMillion: 0),
        ModelRate(model: "gpt-5.5", inputPerMillion: 7.0, cachedInputPerMillion: 0.50, outputPerMillion: 30.0),
        ModelRate(model: "gpt-5.5-pro", inputPerMillion: 30.0, cachedInputPerMillion: 30.0, outputPerMillion: 180.0),
        ModelRate(model: "custom-model", inputPerMillion: 4.0, cachedInputPerMillion: 0.4, outputPerMillion: 8.0)
    ]
    preferences.set(try JSONEncoder().encode(legacyRates), forKey: "modelRates.v1")

    let migrated = UsageStore(preferences: preferences)
    try requireEqual(preferences.integer(forKey: "modelRateCatalogVersion.v1"), 6, "rate catalog migration version")
    try requireEqual(migrated.rates.count, UsageStore.defaultRates.count + 1, "migration merges missing defaults once")
    try requireEqual(migrated.rates.first?.model, "gpt-6.3-astra", "migration uses current catalog order")
    try requireEqual(migrated.rates.last?.model, "custom-model", "migration keeps custom rows after built-ins")
    try requireApprox(migrated.rates.first { $0.model == "gpt-5.5" }?.inputPerMillion ?? -1, 7.0, "migration preserves edited rows")
    try requireApprox(migrated.rates.first { $0.model == "gpt-5.5-pro" }?.cachedInputPerMillion ?? -1, 0, "migration corrects untouched legacy Pro row")
    try requireApprox(migrated.rates.first { $0.model == "gpt-5.6-sol" }?.inputPerMillion ?? -1, 5.0, "migration replaces GPT-5.6 placeholder")
    try require(migrated.rates.contains { $0.model == "gpt-6-astra" }, "migration adds GPT-6 Astra")
    try require(migrated.rates.contains { $0.model == "gpt-5.6-terra" }, "migration adds GPT-5.6 Terra")
    try require(migrated.rates.contains { $0.model == "gpt-5.6-luna" }, "migration adds GPT-5.6 Luna")
    try require(migrated.rates.contains { $0.model == "custom-model" }, "migration preserves custom rows")

    guard let lunaIndex = migrated.rates.firstIndex(where: { $0.model == "gpt-5.6-luna" }) else {
        throw TestFailure(description: "missing migrated GPT-5.6 Luna row")
    }
    migrated.removeRate(at: lunaIndex)
    migrated.saveRates()
    let reloaded = UsageStore(preferences: preferences)
    try require(!reloaded.rates.contains { $0.model == "gpt-5.6-luna" }, "saved removals stay authoritative after migration")

    let versionTwoPreferences = isolatedPreferences()
    var versionTwoRates = UsageStore.defaultRates.filter { $0.model != "gpt-5.6-luna" }
    versionTwoRates.insert(
        ModelRate(model: "custom-first", inputPerMillion: 3.0, cachedInputPerMillion: 0.3, outputPerMillion: 6.0),
        at: 0
    )
    versionTwoPreferences.set(try JSONEncoder().encode(versionTwoRates), forKey: "modelRates.v1")
    versionTwoPreferences.set(2, forKey: "modelRateCatalogVersion.v1")
    let reordered = UsageStore(preferences: versionTwoPreferences)
    try requireEqual(versionTwoPreferences.integer(forKey: "modelRateCatalogVersion.v1"), 6, "version two rates advance to current catalog")
    try requireEqual(reordered.rates.first?.model, "gpt-6.3-astra", "current catalog reorders built-in rows")
    try requireEqual(reordered.rates.last?.model, "custom-first", "version four preserves custom row ordering")
    try require(!reordered.rates.contains { $0.model == "gpt-5.6-luna" }, "version four does not resurrect removed rows")

    let versionThreePreferences = isolatedPreferences()
    let versionThreeRates = [
        ModelRate(model: "gpt-5.6-sol", inputPerMillion: 9.00, cachedInputPerMillion: 0.90, outputPerMillion: 45.00),
        ModelRate(model: "gpt-5.6-terra", inputPerMillion: 2.50, cachedInputPerMillion: 0.25, outputPerMillion: 15.00),
        ModelRate(model: "gpt-5.6-luna", inputPerMillion: 1.00, cachedInputPerMillion: 0.10, outputPerMillion: 6.00),
        ModelRate(model: "custom-model", inputPerMillion: 3.00, cachedInputPerMillion: 0.30, outputPerMillion: 6.00)
    ]
    versionThreePreferences.set(try JSONEncoder().encode(versionThreeRates), forKey: "modelRates.v1")
    versionThreePreferences.set(3, forKey: "modelRateCatalogVersion.v1")
    let repriced = UsageStore(preferences: versionThreePreferences)
    try requireEqual(repriced.rates.first?.model, "gpt-6.3-astra", "migration inserts latest model first")
    try requireApprox(repriced.rates.first { $0.model == "gpt-5.6-sol" }?.inputPerMillion ?? -1, 9.0, "version four preserves edited Sol rate")
    try requireApprox(repriced.rates.first { $0.model == "gpt-5.6-terra" }?.inputPerMillion ?? -1, 2.0, "version four refreshes untouched Terra rate")
    try requireApprox(repriced.rates.first { $0.model == "gpt-5.6-luna" }?.outputPerMillion ?? -1, 1.2, "version four refreshes untouched Luna rate")
    try requireEqual(repriced.rates.last?.model, "custom-model", "version four preserves custom rows")
}

@MainActor
private func testRefreshGuardPreventsDuplicateStartupScan() throws {
    let store = UsageStore(preferences: isolatedPreferences())
    try require(store.shouldRefreshOnAppear, "empty idle store should refresh on appear")
    try require(store.isLoadingSelectedWindow, "new store has no loaded window coverage")

    let now = Date(timeIntervalSince1970: 10_000)
    try require(UsageStore.shouldStartBackgroundRefresh(
        isRefreshing: false,
        lastRefreshStartedAt: nil,
        minimumInterval: 60,
        now: now
    ), "first background refresh is allowed")
    try require(!UsageStore.shouldStartBackgroundRefresh(
        isRefreshing: false,
        lastRefreshStartedAt: now.addingTimeInterval(-59),
        minimumInterval: 60,
        now: now
    ), "background refresh is throttled before one minute")
    try require(UsageStore.shouldStartBackgroundRefresh(
        isRefreshing: false,
        lastRefreshStartedAt: now.addingTimeInterval(-60),
        minimumInterval: 60,
        now: now
    ), "background refresh is allowed after one minute")
    try require(UsageStore.shouldApplyScanResult(requestedRevision: 4, currentRevision: 4), "current scan source result is applied")
    try require(!UsageStore.shouldApplyScanResult(requestedRevision: 4, currentRevision: 5), "stale scan source result is rejected")

    store.isRefreshing = true
    try require(!store.shouldRefreshOnAppear, "refreshing empty store should not start duplicate scan")
    try requireEqual(store.refreshInBackgroundIfIdle(), false, "background refresh drops changes while a scan is active")
    try requireEqual(store.refresh(), false, "active refresh should be queued instead of starting another scan")
    try require(store.isRefreshing, "queued refresh keeps current refresh active")
    store.clearParseCache()
    try requireEqual(store.loadMessage, "Wait for the current scan to finish", "cache clear waits for active scan")

    store.isRefreshing = false
    store.entries = [
        makeEntry(
            id: "loaded",
            daysAgo: 0,
            sessionID: "session-loaded",
            chatTitle: "Loaded chat",
            projectPath: "/tmp/Loaded",
            model: "gpt-5.5",
            tokens: UsageTokens(input: 1, cachedInput: 0, output: 1, reasoningOutput: 0, total: 2)
        )
    ]
    try require(!store.shouldRefreshOnAppear, "loaded idle store should not refresh on appear")
}

@MainActor
private func testChangingCodexHomeRejectsStaleScanResults() throws {
    let firstHome = try makeTemporaryCodexHome()
    let secondHome = try makeTemporaryCodexHome()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: firstHome)
        try? FileManager.default.removeItem(at: secondHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let firstSessionID = "019stale-source-session"
    let firstSessionFile = firstHome.appendingPathComponent(
        "sessions/rollout-\(currentDayString(daysAgo: 0))-\(firstSessionID).jsonl"
    )
    var firstRows: [[String: Any]] = [[
        "type": "session_meta",
        "session_id": firstSessionID,
        "cwd": "/tmp/Stale Source",
        "model": "gpt-5.5"
    ]]
    for index in 1...5_000 {
        firstRows.append(tokenEvent(
            timestamp: isoString(daysAgo: 0, secondsOffset: Double(index) / 1_000),
            info: [
                "total_token_usage": tokenUsage(
                    input: index * 10,
                    cached: index * 2,
                    output: index,
                    reasoning: 0,
                    total: index * 11
                )
            ]
        ))
    }
    try writeJSONL(firstSessionFile, firstRows)

    let secondSessionID = "019current-source-session"
    try writeJSONL(secondHome.appendingPathComponent("session_index.jsonl"), [
        ["id": secondSessionID, "thread_name": "Current source"]
    ])
    try writeJSONL(
        secondHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 0))-\(secondSessionID).jsonl"),
        [
            [
                "type": "session_meta",
                "session_id": secondSessionID,
                "cwd": "/tmp/Current Source",
                "model": "gpt-5.5"
            ],
            tokenEvent(
                timestamp: isoString(daysAgo: 0),
                info: [
                    "total_token_usage": tokenUsage(input: 200, cached: 20, output: 22, reasoning: 2, total: 222)
                ]
            )
        ]
    )

    let store = UsageStore(codexHome: firstHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    store.dateWindow = .sevenDays
    try require(store.refresh(), "first source scan starts")
    store.setCodexHome(secondHome)
    try requireEqual(store.refresh(), false, "second source scan queues while first scan is active")

    try require(waitUntil(timeout: 10) {
        !store.isRefreshing
            && store.scanDiagnostics.codexHomePath == secondHome.standardizedFileURL.path
            && store.summary.eventCount == 1
    }, "current source scan completes")
    try requireEqual(store.summary.tokens.total, 222, "stale source tokens never reach summary")
    try requireEqual(store.recentRows.first?.title, "Current source", "current source metadata reaches dashboard")
    try requireEqual(store.scanDiagnostics.scannedFileCount, 1, "diagnostics describe current source only")
}

@MainActor
private func testResetCreditDisplay() throws {
    let now = Date(timeIntervalSince1970: 1_000_000)
    try requireEqual(
        UsageStore.resetCreditDisplay(nil, now: now),
        ResetCreditDisplay(value: "No data", detail: "No local snapshot"),
        "nil reset-credit display"
    )
    try requireEqual(
        UsageStore.resetCreditDisplay(RateLimitSnapshot(seenAt: now, planType: "pro", primary: nil, secondary: nil, resetCreditsDescription: "No reset credits in latest local snapshot"), now: now),
        ResetCreditDisplay(value: "Unavailable", detail: "Not provided in local logs"),
        "no reset-credit display"
    )
    try requireEqual(
        UsageStore.resetCreditDisplay(RateLimitSnapshot(seenAt: now, planType: "pro", primary: nil, secondary: nil, resetCreditsDescription: "3 reset credits available"), now: now),
        ResetCreditDisplay(value: "3", detail: "3 reset credits available"),
        "numeric reset-credit display"
    )

    let partlyExpired = RateLimitSnapshot(
        seenAt: now,
        planType: "pro",
        primary: nil,
        secondary: nil,
        resetCreditsDescription: "2 reset credits with expiry",
        resetCredits: [
            ResetCredit(id: "expired", label: "Expired", expiresAt: now.addingTimeInterval(-1)),
            ResetCredit(id: "active", label: "Active", expiresAt: now.addingTimeInterval(3_600))
        ]
    )
    try requireEqual(
        UsageStore.resetCreditDisplay(partlyExpired, now: now),
        ResetCreditDisplay(value: "1", detail: "1 not expired in latest snapshot"),
        "expired reset credits are not counted as active"
    )

    var fullyExpired = partlyExpired
    fullyExpired.resetCredits[1].expiresAt = now.addingTimeInterval(-10)
    try requireEqual(
        UsageStore.resetCreditDisplay(fullyExpired, now: now),
        ResetCreditDisplay(value: "Expired", detail: "New Codex activity needed", isExpired: true),
        "fully expired reset-credit display"
    )

    try requireEqual(UsageStore.expiryText(nil, now: now), "Expiry unknown", "nil reset-credit expiry")
    try requireEqual(UsageStore.expiryText(now.addingTimeInterval(-1), now: now), "expired", "expired reset-credit expiry")
}

@MainActor
private func testCreditBalanceIsNotResetInventory() throws {
    let home = try makeTemporaryCodexHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let file = home.appendingPathComponent("sessions/reset-balance.jsonl")
    let creditObjects: [[String: Any]] = [
        ["has_credits": false, "unlimited": false, "balance": "0"],
        ["has_credits": true, "unlimited": false, "balance": "99", "available": 99]
    ]
    for object in creditObjects {
        try writeJSONL(file, [tokenEvent(timestamp: isoString(daysAgo: 0), info: [:], limits: ["credits": object])])
        let store = UsageStore(codexHome: home, preferences: isolatedPreferences())
        store.loadFromDiskSynchronously()
        try requireEqual(store.resetCreditDisplay().value, "Unavailable", "balance metadata cannot establish reset count")
        try requireEqual(store.latestLimits?.resetCredits.count, 0, "balance does not create reset records")
    }
    try writeJSONL(file, [tokenEvent(timestamp: isoString(daysAgo: 0), info: [:], limits: ["rateLimitResetCredits": ["availableCount": 0, "credits": []]])])
    let store = UsageStore(codexHome: home, preferences: isolatedPreferences())
    store.loadFromDiskSynchronously()
    try requireEqual(store.resetCreditDisplay().value, "0", "explicit reset inventory zero is not missing data")
}

private func testAccountResetInventorySchema() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let data = Data(#"{"rateLimitResetCredits":{"availableCount":3,"credits":[{"id":"one","status":"available","title":"Full reset","expiresAt":1800003600},{"id":"one","status":"available","expiresAt":1800003600},{"id":"used","status":"consumed"},{"id":"expired","status":"available","expiresAt":1700000000}]},"rateLimits":{"credits":{"balance":"0","hasCredits":false}}}"#.utf8)
    let inventory = try AccountResetInventory.decode(data, now: now)
    try requireEqual(inventory.availableCount, 3, "server count is authoritative even when detail rows are capped")
    try requireEqual(inventory.credits.count, 1, "filter duplicate, consumed, and already expired rows")
    try requireEqual(inventory.credits.first?.label, "Full reset", "server reset title")
    try requireEqual(inventory.remainingCount(now: now.addingTimeInterval(3_601)), 2, "known expiry reduces cached count without losing undisclosed credits")
    let countOnly = try AccountResetInventory.decode(Data(#"{"rateLimitResetCredits":{"availableCount":3,"credits":null}}"#.utf8), now: now)
    try requireEqual(countOnly.remainingCount(now: now), 3, "count-only responses supported")
    try requireEqual(countOnly.credits.count, 0, "null details do not become fake rows")
    let zero = try AccountResetInventory.decode(Data(#"{"rateLimitResetCredits":{"availableCount":0,"credits":[]}}"#.utf8), now: now)
    try requireEqual(zero.availableCount, 0, "explicit empty reset inventory")
    for invalid in [#"{"rateLimitResetCredits":null}"#, #"{"rateLimits":{"credits":{"balance":"0"}}}"#, #"{"rateLimitResetCredits":{"availableCount":-1}}"#, #"{"rateLimitResetCredits":{"availableCount":"3"}}"#] {
        do {
            _ = try AccountResetInventory.decode(Data(invalid.utf8), now: now)
            throw TestFailure(description: "missing or malformed reset inventory accepted")
        } catch is AccountResetError {}
    }
}

@MainActor
private func testAccountResetSyncAndOfflineState() throws {
    let preferences = isolatedPreferences()
    let store = UsageStore(preferences: preferences)
    let now = Date()
    let inventory = AccountResetInventory(availableCount: 3, credits: [ResetCredit(id: "one", label: "Full reset", expiresAt: now.addingTimeInterval(100))], fetchedAt: now)
    try require(!store.accountResetSyncEnabled, "account requests default off")
    store.refreshAccountResetsIfNeeded(force: true) { _ in throw TestFailure(description: "disabled client was called") }
    try require(!store.isUpdatingAccountResets, "disabled sync stays idle")
    store.setAccountResetSyncEnabled(true) { _ in inventory }
    try require(waitUntil(timeout: 5) { !store.isUpdatingAccountResets }, "reset sync completes")
    try requireEqual(store.resetCreditDisplay(now: now).value, "3", "account inventory count displayed")
    try requireEqual(store.displayedResetCredits(now: now).count, 1, "account expiry rows displayed")
    try requireEqual(store.resetCreditDisplay(now: now.addingTimeInterval(101)).value, "2", "expired cached credit excluded")
    try require(store.resetCreditDisplay(now: now.addingTimeInterval(901)).isExpired, "old snapshots marked stale")
    store.refreshAccountResetsIfNeeded(now: now.addingTimeInterval(60)) { _ in throw TestFailure(description: "throttle failed") }
    try require(!store.isUpdatingAccountResets, "automatic account requests throttled")
    store.refreshAccountResetsIfNeeded(force: true) { _ in throw AccountResetError.requestFailed }
    try require(waitUntil(timeout: 5) { !store.isUpdatingAccountResets }, "failed reset sync completes")
    try requireEqual(store.resetCreditDisplay(now: now).value, "3", "offline sync keeps last good count")
    try require(store.resetCreditDisplay(now: now).detail.hasPrefix("Saved /"), "failed sync is not presented as live")
    let reloaded = UsageStore(preferences: preferences)
    try require(reloaded.accountResetSyncEnabled, "opt-in setting persisted")
    try require(reloaded.accountResetInventory == nil, "account inventory not persisted with preferences")
    store.setAccountResetSyncEnabled(false)
    try require(store.accountResetInventory == nil, "disabling clears account data")
}

@MainActor
private func testResetSyncRejectsObsoleteResults() throws {
    let home = try makeTemporaryCodexHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let store = UsageStore(preferences: isolatedPreferences())
    let finished = DispatchSemaphore(value: 0)
    store.setAccountResetSyncEnabled(true) { _ in
        try await Task.sleep(nanoseconds: 50_000_000)
        finished.signal()
        return AccountResetInventory(availableCount: 9, credits: [], fetchedAt: Date())
    }
    store.setCodexHome(home)
    try require(waitUntil(timeout: 5) { finished.wait(timeout: .now()) == .success }, "obsolete request finished")
    _ = waitUntil(timeout: 0.1) { store.accountResetInventory != nil }
    try require(store.accountResetInventory == nil, "different Codex home cannot inherit old account reset inventory")
    store.setAccountResetSyncEnabled(false)
}

private func fakeResetCLI(_ directory: URL, script: String) throws -> URL {
    let url = directory.appendingPathComponent("fake codex")
    try ("#!/bin/sh\n" + script).write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return url
}

private func testResetCLIReadOnlyHandshake() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let cli = try fakeResetCLI(folder, script: #"""
    IFS= read -r first
    case "$first" in *'"initialize"'*) ;; *) exit 1 ;; esac
    printf '%s\n' '{"id":1,"result":{}}'
    IFS= read -r ready
    case "$ready" in *'"initialized"'*) ;; *) exit 1 ;; esac
    IFS= read -r request
    case "$request" in *'"account\/rateLimits\/read"'*|*'"account/rateLimits/read"'*) ;; *) exit 1 ;; esac
    printf '%s\n' '{"method":"account/rateLimits/updated","params":{}}'
    printf '%s\n' '{"id":2,"result":{"rateLimitResetCredits":{"availableCount":3,"credits":null}}}'
    """#)
    let result = try AccountResetClient.read(executable: cli, codexHome: folder, timeout: 3)
    try requireEqual(result.availableCount, 3, "JSON-RPC handshake obtains actual reset inventory")
}

private func testResetCLITimeoutAndCorruptOutput() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let timeoutCLI = try fakeResetCLI(folder, script: "while IFS= read -r line; do :; done\n")
    let start = Date()
    do {
        _ = try AccountResetClient.read(executable: timeoutCLI, codexHome: folder, timeout: 0.1)
        throw TestFailure(description: "nonresponsive CLI did not time out")
    } catch AccountResetError.timedOut {}
    try require(Date().timeIntervalSince(start) < 3, "timeout cleanup bounded")
    let corruptCLI = try fakeResetCLI(folder, script: "printf 'not-json\\n'\n")
    do {
        _ = try AccountResetClient.read(executable: corruptCLI, codexHome: folder, timeout: 1)
        throw TestFailure(description: "malformed CLI output accepted")
    } catch is AccountResetError {}
    let exitedCLI = try fakeResetCLI(folder, script: "exit 0\n")
    do {
        _ = try AccountResetClient.read(executable: exitedCLI, codexHome: folder, timeout: 1)
        throw TestFailure(description: "exited CLI accepted")
    } catch is AccountResetError {}
}

@MainActor
private func testWindowLimitExpiryDisplay() throws {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let active = WindowLimit(usedPercent: 38, windowMinutes: 300, resetsAt: now.addingTimeInterval(9_000))
    try requireEqual(
        UsageStore.windowLimitDisplay(active, snapshotSeenAt: now, now: now),
        WindowLimitDisplay(value: "62% left", detail: "2h 30m left", isExpired: false),
        "active window limit display"
    )

    let passed = WindowLimit(usedPercent: 38, windowMinutes: 300, resetsAt: now.addingTimeInterval(-1))
    try requireEqual(
        UsageStore.windowLimitDisplay(passed, snapshotSeenAt: now.addingTimeInterval(-3_600), now: now),
        WindowLimitDisplay(value: "Expired", detail: "New Codex activity needed", isExpired: true),
        "passed reset does not show a stale percentage"
    )

    let inferredExpired = WindowLimit(usedPercent: 75, windowMinutes: 300, resetsAt: nil)
    try requireEqual(
        UsageStore.windowLimitDisplay(inferredExpired, snapshotSeenAt: now.addingTimeInterval(-18_001), now: now),
        WindowLimitDisplay(value: "Expired", detail: "New Codex activity needed", isExpired: true),
        "window age expires a snapshot without a reset timestamp"
    )
    try requireEqual(
        UsageStore.windowLimitDisplay(inferredExpired, snapshotSeenAt: now, now: now),
        WindowLimitDisplay(value: "25% left", detail: "Reset time unknown", isExpired: false),
        "recent snapshot without reset timestamp"
    )

    let outOfRange = WindowLimit(usedPercent: -20, windowMinutes: 0, resetsAt: nil)
    try requireEqual(UsageStore.percentLeft(outOfRange), "100% left", "percentage left is clamped")
}

@MainActor
private func testRateLimitWindowClassification() throws {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let fiveHour = WindowLimit(usedPercent: 20, windowMinutes: 300, resetsAt: nil)
    let weekly = WindowLimit(usedPercent: 40, windowMinutes: 10_080, resetsAt: nil)

    try requireEqual(fiveHour.kind, .fiveHour, "five-hour window classification")
    try requireEqual(fiveHour.kind.title, "5-hour", "five-hour window title")
    try requireEqual(fiveHour.kind.symbol, "clock", "five-hour window symbol")
    try requireEqual(weekly.kind, .weekly, "weekly window classification")
    try requireEqual(weekly.kind.title, "Weekly", "weekly window title")
    try requireEqual(weekly.kind.symbol, "calendar", "weekly window symbol")
    try requireEqual(WindowLimit(usedPercent: 0, windowMinutes: 1_440, resetsAt: nil).kind.title, "Daily", "daily window title")
    try requireEqual(WindowLimit(usedPercent: 0, windowMinutes: 43_200, resetsAt: nil).kind.title, "30-day", "30-day window title")
    try requireEqual(WindowLimit(usedPercent: 0, windowMinutes: 720, resetsAt: nil).kind.title, "12-hour", "custom hour window title")
    try requireEqual(WindowLimit(usedPercent: 0, windowMinutes: 90, resetsAt: nil).kind.title, "90-minute", "custom minute window title")
    try requireEqual(WindowLimit(usedPercent: 0, windowMinutes: 0, resetsAt: nil).kind, .unknown, "invalid window classification")

    let weeklyOnly = RateLimitSnapshot(
        seenAt: now,
        planType: "prolite",
        primary: weekly,
        secondary: nil,
        resetCreditsDescription: "No reset credits in latest local snapshot"
    )
    try requireEqual(weeklyOnly.reportedWindows.map(\.windowMinutes), [10_080], "weekly-only snapshot preserves reported window")
    try requireEqual(weeklyOnly.reportedWindows.first?.kind.title, "Weekly", "weekly-only primary is not mislabeled")

    let reversed = RateLimitSnapshot(
        seenAt: now,
        planType: "prolite",
        primary: weekly,
        secondary: fiveHour,
        resetCreditsDescription: "No reset credits in latest local snapshot"
    )
    try requireEqual(reversed.reportedWindows.map(\.windowMinutes), [300, 10_080], "reported windows sort by duration")
    try requireEqual(reversed.reportedWindows.map { $0.kind.title }, ["5-hour", "Weekly"], "reordered payload keeps truthful labels")
}

private func testRateLimitSnapshotSelectionRejectsSyntheticSlidingZero() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let realReset = now.addingTimeInterval(6 * 86_400)
    let realSnapshot = RateLimitSnapshot(
        seenAt: now.addingTimeInterval(-3),
        planType: "prolite",
        primary: WindowLimit(usedPercent: 42, windowMinutes: 10_080, resetsAt: realReset),
        secondary: nil,
        resetCreditsDescription: "No reset credits in latest local snapshot"
    )
    let syntheticSnapshot = RateLimitSnapshot(
        seenAt: now,
        planType: "prolite",
        primary: WindowLimit(
            usedPercent: 0,
            windowMinutes: 10_080,
            resetsAt: now.addingTimeInterval(10_080 * 60)
        ),
        secondary: nil,
        resetCreditsDescription: "No reset credits in latest local snapshot"
    )
    let expiredSnapshot = RateLimitSnapshot(
        seenAt: now.addingTimeInterval(-60),
        planType: "prolite",
        primary: WindowLimit(usedPercent: 99, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(-1)),
        secondary: nil,
        resetCreditsDescription: "No reset credits in latest local snapshot"
    )

    let selected = UsageStore.preferredRateLimitSnapshot(
        [expiredSnapshot, realSnapshot, syntheticSnapshot],
        now: now
    )
    try requireEqual(selected?.primary?.usedPercent, 42, "real account snapshot beats newer sliding zero")
    try requireEqual(
        selected.map { Int((100 - ($0.primary?.usedPercent ?? 100)).rounded()) },
        58,
        "selected weekly value matches Codex"
    )

    let resetOnly = UsageStore.preferredRateLimitSnapshot(
        [expiredSnapshot, syntheticSnapshot],
        now: now
    )
    try requireEqual(resetOnly?.primary?.usedPercent, 0, "genuine reset remains visible without competing active evidence")
}

@MainActor
private func testAppSettingsPersistStartupPreference() throws {
    let preferences = isolatedPreferences()
    try requireEqual(AppSettings.loadShowWindowOnLaunch(preferences: preferences), true, "default startup window setting")

    let firstSettings = AppSettings(preferences: preferences, refreshLoginStatus: false)
    try requireEqual(firstSettings.showWindowOnLaunch, true, "initial startup window setting")
    try requireEqual(firstSettings.showWindowOnLaunchDetail, "Popover opens when the app starts", "initial startup detail")
    try requireEqual(firstSettings.trendMetric, .tokens, "default trend metric")

    firstSettings.setShowWindowOnLaunch(false)
    try requireEqual(AppSettings.loadShowWindowOnLaunch(preferences: preferences), false, "saved quiet startup setting")
    try requireEqual(firstSettings.showWindowOnLaunchDetail, "Starts quietly in the menu bar", "quiet startup detail")

    let secondSettings = AppSettings(preferences: preferences, refreshLoginStatus: false)
    try requireEqual(secondSettings.showWindowOnLaunch, false, "reloaded quiet startup setting")
    secondSettings.setTrendMetric(.cost)
    try requireEqual(AppSettings.loadTrendMetric(preferences: preferences), .cost, "saved cost trend metric")

    secondSettings.setShowWindowOnLaunch(true)
    let thirdSettings = AppSettings(preferences: preferences, refreshLoginStatus: false)
    try requireEqual(thirdSettings.showWindowOnLaunch, true, "reloaded visible startup setting")
    try requireEqual(thirdSettings.trendMetric, .cost, "reloaded cost trend metric")

    let summary = UsageSummary(
        tokens: UsageTokens(input: 100_000, cachedInput: 20_000, output: 23_456, reasoningOutput: 1_000, total: 123_456),
        cost: 12.34,
        sessionCount: 2,
        eventCount: 3
    )

    try requireEqual(thirdSettings.menuBarDisplayMode, .icon, "default compact menu bar display mode")
    try requireEqual(thirdSettings.menuBarTitle(summary: summary, pricingCoverage: .empty), "", "icon-only menu bar title")
    try requireEqual(thirdSettings.menuBarDisplayMode.detail, "Uses the least menu bar space", "compact menu bar detail")

    thirdSettings.setMenuBarDisplayMode(.tokens)
    try requireEqual(thirdSettings.menuBarTitle(summary: summary, pricingCoverage: .empty), "123.5K", "token menu bar title")
    thirdSettings.setMenuBarDisplayMode(.cost)
    try requireEqual(thirdSettings.menuBarTitle(summary: summary, pricingCoverage: .empty), "$12.34", "cost menu bar title")

    let fourthSettings = AppSettings(preferences: preferences, refreshLoginStatus: false)
    try requireEqual(fourthSettings.menuBarDisplayMode, .cost, "saved menu bar display mode")

    fourthSettings.setMenuBarDisplayMode(.tokensAndCost)
    try requireEqual(fourthSettings.menuBarTitle(summary: summary, pricingCoverage: .empty), "123.5K · $12.34", "token and cost menu bar title")
    let partialCoverage = PricingCoverage(pricedTokens: 75_000, observedTokens: 123_456)
    try requireEqual(fourthSettings.menuBarTitle(summary: summary, pricingCoverage: partialCoverage), "123.5K · ~$12.34", "menu bar marks incomplete cost")

    try requireEqual(fourthSettings.autoRefreshInterval, .oneMinute, "default auto-refresh interval")
    try requireApprox(fourthSettings.autoRefreshInterval.seconds ?? -1, 60, "default auto-refresh seconds")
    try requireEqual(fourthSettings.autoRefreshInterval.detail, "Watches logs and refreshes every minute", "default auto-refresh detail")

    fourthSettings.setAutoRefreshInterval(.off)
    try require(fourthSettings.autoRefreshInterval.seconds == nil, "off auto-refresh seconds")
    try requireEqual(AppSettings.loadAutoRefreshInterval(preferences: preferences), .off, "saved off auto-refresh interval")

    let fifthSettings = AppSettings(preferences: preferences, refreshLoginStatus: false)
    try requireEqual(fifthSettings.autoRefreshInterval, .off, "reloaded off auto-refresh interval")

    fifthSettings.setAutoRefreshInterval(.fiveMinutes)
    let sixthSettings = AppSettings(preferences: preferences, refreshLoginStatus: false)
    try requireEqual(sixthSettings.autoRefreshInterval, .fiveMinutes, "reloaded five-minute auto-refresh interval")
    try requireEqual(sixthSettings.autoRefreshInterval.menuTitle, "Every 5 Minutes", "five-minute auto-refresh menu title")

    try requireEqual(sixthSettings.budgetNotificationsEnabled, false, "default budget notifications")
    sixthSettings.setBudgetNotificationsEnabled(true)
    try requireEqual(AppSettings.loadBudgetNotificationsEnabled(preferences: preferences), true, "saved budget notifications")
    let seventhSettings = AppSettings(preferences: preferences, refreshLoginStatus: false)
    try requireEqual(seventhSettings.budgetNotificationsEnabled, true, "reloaded budget notifications")
    seventhSettings.setBudgetNotificationsEnabled(false)
    let eighthSettings = AppSettings(preferences: preferences, refreshLoginStatus: false)
    try requireEqual(eighthSettings.budgetNotificationsEnabled, false, "disabled budget notifications")
}

@MainActor
private func testBudgetSettingsAndStatus() throws {
    let preferences = isolatedPreferences()
    let settings = AppSettings(preferences: preferences, refreshLoginStatus: false)
    let summary = UsageSummary(
        tokens: UsageTokens(input: 1_400, cachedInput: 100, output: 500, reasoningOutput: 25, total: 2_000),
        cost: 3.25,
        sessionCount: 1,
        eventCount: 2
    )

    try require(!settings.hasBudgetLimits, "default budget limits off")
    try requireEqual(settings.tokenBudgetStatus(summary: summary).value, "Off", "default token budget status")
    try requireEqual(settings.costBudgetStatus(summary: summary).detail, "Not set", "default cost budget detail")
    try require(!settings.budgetAlert(summary: summary).isVisible, "default budget alert hidden")

    settings.setTokenBudgetLimit(4_000)
    settings.setCostBudgetLimit(6.50)
    try require(settings.hasBudgetLimits, "budget limits enabled")

    let tokenStatus = settings.tokenBudgetStatus(summary: summary)
    try requireEqual(tokenStatus.value, "50%", "token budget percent")
    try requireEqual(tokenStatus.detail, "2.0K of 4.0K tokens", "token budget detail")
    try requireApprox(tokenStatus.fraction, 0.5, "token budget fraction")
    try require(!tokenStatus.isExceeded, "token budget not exceeded")

    let costStatus = settings.costBudgetStatus(summary: summary)
    try requireEqual(costStatus.value, "50%", "cost budget percent")
    try requireEqual(costStatus.detail, "$3.25 of $6.50", "cost budget detail")
    try requireApprox(costStatus.fraction, 0.5, "cost budget fraction")
    try require(!costStatus.isExceeded, "cost budget not exceeded")
    try require(!settings.budgetAlert(summary: summary).isVisible, "half-used budgets do not alert")

    let reloaded = AppSettings(preferences: preferences, refreshLoginStatus: false)
    try requireEqual(reloaded.tokenBudgetLimit, 4_000, "saved token budget")
    try requireApprox(reloaded.costBudgetLimit, 6.50, "saved cost budget")

    let alertSettings = AppSettings(preferences: isolatedPreferences(), refreshLoginStatus: false)
    alertSettings.setTokenBudgetLimit(2_500)
    let warningAlert = alertSettings.budgetAlert(summary: summary)
    try requireEqual(warningAlert.level, .warning, "budget warning level")
    try requireEqual(warningAlert.marker, "!", "budget warning marker")
    try requireEqual(warningAlert.title, "Budget near limit", "budget warning title")
    try requireEqual(warningAlert.detail, "Token budget 80% - 2.0K of 2.5K tokens", "budget warning detail")
    try requireEqual(alertSettings.menuBarTitle(summary: summary, pricingCoverage: .empty), "", "icon-only mode stays compact during a warning")
    alertSettings.setMenuBarDisplayMode(.tokens)
    try requireEqual(alertSettings.menuBarTitle(summary: summary, pricingCoverage: .empty), "2.0K !", "warning marker in token menu bar title")

    alertSettings.setTokenBudgetLimit(1_000)
    let exceededAlert = alertSettings.budgetAlert(summary: summary)
    try requireEqual(exceededAlert.level, .exceeded, "budget exceeded level")
    try requireEqual(exceededAlert.marker, "!!", "budget exceeded marker")
    try requireEqual(exceededAlert.detail, "Token budget 200% - 2.0K of 1.0K tokens", "budget exceeded detail")
    try requireEqual(alertSettings.menuBarTitle(summary: summary, pricingCoverage: .empty), "2.0K !!", "exceeded marker in menu bar title")

    reloaded.setTokenBudgetLimit(1_000)
    reloaded.setCostBudgetLimit(1.0)
    try requireEqual(reloaded.tokenBudgetStatus(summary: summary).value, "200%", "over token budget percent")
    try requireEqual(reloaded.tokenBudgetStatus(summary: summary).fraction, 1.0, "over token budget fraction clamps")
    try require(reloaded.tokenBudgetStatus(summary: summary).isExceeded, "token budget exceeded")
    try require(reloaded.costBudgetStatus(summary: summary).isExceeded, "cost budget exceeded")

    reloaded.setTokenBudgetLimit(-1)
    reloaded.setCostBudgetLimit(-1)
    try requireEqual(reloaded.tokenBudgetLimit, 0, "negative token budget clamps")
    try requireApprox(reloaded.costBudgetLimit, 0, "negative cost budget clamps")
}

@MainActor
private func testSettingsConfigurationImportExport() throws {
    let sourcePreferences = isolatedPreferences()
    let sourceCodexHome = try makeTemporaryCodexHome()
    let sourceStore = UsageStore(codexHome: sourceCodexHome, preferences: sourcePreferences, cacheURL: try makeTemporaryCacheURL())
    sourceStore.dateWindow = .today
    sourceStore.scopeMode = .model
    sourceStore.selectedScopeID = "gpt-custom"
    sourceStore.rates = [
        ModelRate(model: "gpt-custom", inputPerMillion: 9.0, cachedInputPerMillion: 0.9, outputPerMillion: 18.0),
        ModelRate(model: "gpt-5.4-mini", inputPerMillion: 0.75, cachedInputPerMillion: 0.075, outputPerMillion: 4.50)
    ]
    sourceStore.saveRates()

    let sourceSettings = AppSettings(preferences: sourcePreferences, refreshLoginStatus: false)
    sourceSettings.setShowWindowOnLaunch(false)
    sourceSettings.setMenuBarDisplayMode(.tokensAndCost)
    sourceSettings.setTrendMetric(.cost)
    sourceSettings.setAutoRefreshInterval(.fifteenMinutes)
    sourceSettings.setBudgetNotificationsEnabled(true)
    sourceSettings.setTokenBudgetLimit(12_345)
    sourceSettings.setCostBudgetLimit(67.89)

    let exportedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let configuration = sourceSettings.exportConfiguration(store: sourceStore, exportedAt: exportedAt)
    try requireEqual(configuration.schemaVersion, AppConfiguration.currentSchemaVersion, "settings export schema")
    try requireEqual(configuration.codexHomePath, sourceCodexHome.standardizedFileURL.path, "settings export codex home")
    try requireEqual(configuration.dateWindow, DateWindow.today.rawValue, "settings export window")
    try requireEqual(configuration.scopeMode, ScopeMode.model.rawValue, "settings export scope")
    try requireEqual(configuration.trendMetric, TrendMetric.cost.rawValue, "settings export trend metric")
    try requireEqual(configuration.budgetNotificationsEnabled, true, "settings export budget notifications")
    try requireEqual(configuration.modelRates.count, 2, "settings export rates")

    let data = try AppConfiguration.encode(configuration)
    let decoded = try AppConfiguration.decode(from: data)
    try requireEqual(decoded, configuration, "settings JSON round trip")

    let targetPreferences = isolatedPreferences()
    let targetStore = UsageStore(preferences: targetPreferences, cacheURL: try makeTemporaryCacheURL())
    let targetSettings = AppSettings(preferences: targetPreferences, refreshLoginStatus: false)
    try targetSettings.applyConfiguration(decoded, to: targetStore, refreshAfterImport: false)

    try requireEqual(targetSettings.showWindowOnLaunch, false, "import startup setting")
    try requireEqual(targetSettings.menuBarDisplayMode, .tokensAndCost, "import menu bar display")
    try requireEqual(targetSettings.trendMetric, .cost, "import trend metric")
    try requireEqual(targetSettings.autoRefreshInterval, .fifteenMinutes, "import auto refresh")
    try requireEqual(targetSettings.budgetNotificationsEnabled, true, "import budget notifications")
    try requireEqual(targetSettings.tokenBudgetLimit, 12_345, "import token budget")
    try requireApprox(targetSettings.costBudgetLimit, 67.89, "import cost budget")
    try requireEqual(targetStore.codexHomeURL.path, sourceCodexHome.standardizedFileURL.path, "import codex home")
    try requireEqual(targetStore.dateWindow, .today, "import date window")
    try requireEqual(targetStore.scopeMode, .model, "import scope mode")
    try requireEqual(targetStore.selectedScopeID, "gpt-custom", "import selected scope")
    try requireEqual(targetStore.rates.first?.model, "gpt-custom", "import first rate model")
    try requireApprox(targetStore.rates.first?.inputPerMillion ?? -1, 9.0, "import first rate input")

    let reloadedSettings = AppSettings(preferences: targetPreferences, refreshLoginStatus: false)
    let reloadedStore = UsageStore(preferences: targetPreferences, cacheURL: try makeTemporaryCacheURL())
    try requireEqual(reloadedSettings.menuBarDisplayMode, .tokensAndCost, "persisted imported display mode")
    try requireEqual(reloadedSettings.trendMetric, .cost, "persisted imported trend metric")
    try requireEqual(reloadedSettings.autoRefreshInterval, .fifteenMinutes, "persisted imported auto refresh")
    try requireEqual(reloadedSettings.budgetNotificationsEnabled, true, "persisted imported budget notifications")
    try requireEqual(reloadedSettings.tokenBudgetLimit, 12_345, "persisted imported token budget")
    try requireApprox(reloadedSettings.costBudgetLimit, 67.89, "persisted imported cost budget")
    try requireEqual(reloadedStore.codexHomeURL.path, sourceCodexHome.standardizedFileURL.path, "persisted imported codex home")
    try requireEqual(reloadedStore.dateWindow, .today, "persisted imported date window")
    try requireEqual(reloadedStore.scopeMode, .model, "persisted imported scope mode")
    try requireEqual(reloadedStore.selectedScopeID, "gpt-custom", "persisted imported selected scope")
    try requireEqual(reloadedStore.rates.first?.model, "gpt-custom", "persisted imported rates")

    var unsupported = configuration
    unsupported.schemaVersion = 999
    do {
        _ = try AppConfiguration.decode(from: try AppConfiguration.encode(unsupported))
        throw TestFailure(description: "unsupported settings schema should fail")
    } catch AppConfigurationError.unsupportedVersion(let version) {
        try requireEqual(version, 999, "unsupported schema version")
    }

    var invalidMode = configuration
    invalidMode.menuBarDisplayMode = "Huge Neon Menu Bar"
    do {
        try targetSettings.applyConfiguration(invalidMode, to: targetStore, refreshAfterImport: false)
        throw TestFailure(description: "invalid settings value should fail")
    } catch AppConfigurationError.invalidValue(let field, let value) {
        try requireEqual(field, "menu bar display mode", "invalid settings field")
        try requireEqual(value, "Huge Neon Menu Bar", "invalid settings value")
    }

    var invalidTrend = configuration
    invalidTrend.trendMetric = "Confetti"
    do {
        try targetSettings.applyConfiguration(invalidTrend, to: targetStore, refreshAfterImport: false)
        throw TestFailure(description: "invalid trend metric should fail")
    } catch AppConfigurationError.invalidValue(let field, let value) {
        try requireEqual(field, "trend metric", "invalid trend metric field")
        try requireEqual(value, "Confetti", "invalid trend metric value")
    }

    var legacyConfiguration = configuration
    legacyConfiguration.trendMetric = nil
    let legacyDecoded = try AppConfiguration.decode(from: AppConfiguration.encode(legacyConfiguration))
    try targetSettings.applyConfiguration(legacyDecoded, to: targetStore, refreshAfterImport: false)
    try requireEqual(targetSettings.trendMetric, .tokens, "legacy settings default trend metric")
}

@MainActor
private func testStatusMenuSnapshotLines() throws {
    let store = configuredStore()
    let settings = AppSettings(preferences: isolatedPreferences(), refreshLoginStatus: false)
    settings.setTokenBudgetLimit(3_600)
    settings.setCostBudgetLimit(1.0)

    let lines = settings.statusMenuSnapshotLines(
        summary: store.summary,
        pricingCoverage: store.pricingCoverage,
        windowTitle: store.dateWindow.title,
        scopeDescription: store.activeScopeDescription,
        healthStatus: store.healthStatus
    )

    try requireEqual(lines[0], "Filter: 7 days / All activity", "status menu filter line")
    try require(lines.contains("Tokens: 1.8K"), "status menu token line")
    try require(lines.contains("Estimated cost: $0.01"), "status menu cost line")
    try require(lines.contains("Pricing coverage: 100%"), "status menu pricing coverage line")
    try require(lines.contains("Events: 2 / Chats: 1"), "status menu count line")
    try require(lines.contains("Token budget: 50% - 1.8K of 3.6K tokens"), "status menu token budget line")
    try require(lines.contains("Estimated cost budget: 1% - $0.01 of $1.00"), "status menu cost budget line")
    try requireEqual(lines.last, "Status: Ready", "status menu health line")

    settings.setTokenBudgetLimit(1_000)
    let alertLines = settings.statusMenuSnapshotLines(
        summary: store.summary,
        pricingCoverage: store.pricingCoverage,
        windowTitle: store.dateWindow.title,
        scopeDescription: store.activeScopeDescription,
        healthStatus: store.healthStatus
    )
    try require(alertLines.contains("Budget alert: Budget exceeded - Token budget 180% - 1.8K of 1.0K tokens"), "status menu budget alert line")
    try requireEqual(alertLines.last, "Status: Ready", "status menu health line stays last")
}

@MainActor
private func testDiagnosticReportIncludesSupportContext() throws {
    let store = configuredStore()
    let privateProjectName = store.projectOptionRows[0].label
    store.scopeMode = .project
    store.selectedScopeID = store.projectOptionRows[0].id
    store.recompute()
    store.scanDiagnostics = UsageScanDiagnostics(
        codexHomePath: "/tmp/.codex",
        loadedWindowTitle: "7 days",
        scannedFileCount: 3,
        cachedFileCount: 2,
        cacheSizeBytes: 2_048,
        eventCount: store.summary.eventCount,
        latestEventAt: makeDate(daysAgo: 1),
        latestLimitAt: makeDate(daysAgo: 0),
        completedAt: makeDate(daysAgo: 0)
    )

    let settings = AppSettings(preferences: isolatedPreferences(), refreshLoginStatus: false)
    settings.setTokenBudgetLimit(3_600)
    settings.setCostBudgetLimit(1.0)

    let report = settings.diagnosticReport(
        store: store,
        appVersion: "1.2.3",
        build: "45",
        generatedAt: Date(timeIntervalSince1970: 0)
    )

    try require(report.contains("Codex Usage Monitor Diagnostics"), "diagnostic report title")
    try require(report.contains("Version: 1.2.3 (45)"), "diagnostic report version")
    try require(report.contains("[Summary]"), "diagnostic report summary section")
    try require(report.contains("Scope: Project filter"), "diagnostic report redacts selected scope label")
    try require(!report.contains(privateProjectName), "diagnostic report omits private project name")
    try require(report.contains("[Health]"), "diagnostic report health section")
    try require(report.contains("Ready"), "diagnostic report health status")
    try require(report.contains("[Display]"), "diagnostic report display section")
    try require(report.contains("Menu bar: Icon Only"), "diagnostic report menu bar mode")
    try require(report.contains("Popover on launch: On"), "diagnostic report popover startup setting")
    try require(report.contains("Auto refresh: 1 min"), "diagnostic report refresh interval")
    try require(report.contains("Token: 50% - 1.8K of 3.6K tokens"), "diagnostic report token budget")
    try require(report.contains("Cost: 1% - $0.01 of $1.00"), "diagnostic report cost budget")
    try require(report.contains("Alert: None"), "diagnostic report budget alert")
    try require(report.contains("Notifications: Off"), "diagnostic report budget notifications")
    try require(report.contains("Trend metric: Tokens"), "diagnostic report trend metric")
    try require(report.contains("Codex home: <custom>/.codex"), "diagnostic report redacts custom codex home")
    try require(!report.contains("/tmp/.codex"), "diagnostic report omits full custom path")
    try require(report.contains("Files scanned: 3"), "diagnostic report file count")
    try require(report.contains("Files from cache: 2"), "diagnostic report cache count")
    try require(report.contains("Cache size: 2 KB"), "diagnostic report cache size")
    try require(report.contains("Parse issues: 0"), "diagnostic report parse issue count")
    try require(report.contains("Latest parse issue: None"), "diagnostic report latest parse issue")
    try require(report.contains("Configured rates: 2"), "diagnostic report configured rates")
    try require(report.contains("Default source: \(UsageStore.defaultRateSourceSummary)"), "diagnostic report rate source")
    try require(report.contains("Pricing URL: \(UsageStore.defaultRateSourceURL.absoluteString)"), "diagnostic report rate URL")
    try require(report.contains("Pricing coverage: 100% (1.8K of 1.8K logged tokens)"), "diagnostic report pricing coverage")
    try require(report.contains("Unpriced models: None"), "diagnostic report unpriced models")
    try require(report.contains("Limitations: \(UsageStore.defaultRateLimitations)"), "diagnostic report pricing limitations")
    try require(report.contains("Reads selected local Codex log folder only."), "diagnostic report local source detail")
    try require(report.contains("Auth files: not read"), "diagnostic report privacy detail")
    try require(report.contains(store.diagnosticSummary), "diagnostic report machine summary")
}

@MainActor
private func testParseCacheReusesAndInvalidatesFiles() throws {
    let codexHome = try buildCodexFixture()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: codexHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let firstStore = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    firstStore.dateWindow = .sevenDays
    firstStore.loadFromDiskSynchronously()
    try requireEqual(firstStore.summary.eventCount, 3, "first parse-cache scan event count")
    try requireEqual(firstStore.scanDiagnostics.cachedFileCount, 0, "first parse-cache scan has no cache hits")
    try require(firstStore.scanDiagnostics.cacheSizeBytes > 0, "first parse-cache scan records cache size")
    try require(FileManager.default.fileExists(atPath: cacheURL.path), "parse cache file created")

    let secondStore = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    secondStore.dateWindow = .sevenDays
    secondStore.loadFromDiskSynchronously()
    try requireEqual(secondStore.summary.eventCount, 3, "second parse-cache scan event count")
    try requireEqual(secondStore.scanDiagnostics.cachedFileCount, 2, "second parse-cache scan reuses both files")
    try require(secondStore.scanDiagnostics.cacheSizeBytes > 0, "second parse-cache scan records cache size")

    try writeJSONL(codexHome.appendingPathComponent("session_index.jsonl"), [
        ["id": "019parser-test-session", "thread_name": "Renamed parser fixture"],
        ["id": "019parser-archive-session", "thread_name": "Renamed archived fixture"],
        ["id": "019parser-old-session", "thread_name": "Renamed old fixture"]
    ])
    let renamedStore = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    renamedStore.dateWindow = .sevenDays
    renamedStore.loadFromDiskSynchronously()
    try requireEqual(renamedStore.scanDiagnostics.cachedFileCount, 2, "session index changes do not invalidate parsed token files")
    try requireEqual(
        renamedStore.entries.first { $0.sessionID == "019parser-test-session" }?.chatTitle,
        "Renamed parser fixture",
        "session index changes refresh cached chat titles"
    )

    let sessionFile = codexHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 1))-019parser-test-session.jsonl")
    let archivedFile = codexHome.appendingPathComponent("archived_sessions/rollout-\(currentDayString(daysAgo: 2))-019parser-archive-session.jsonl")
    try appendJSONL(
        sessionFile,
        tokenEvent(
            timestamp: isoString(daysAgo: 1, secondsOffset: 30),
            info: [
                "total_token_usage": tokenUsage(input: 1_800, cached: 400, output: 200, reasoning: 25, total: 2_000)
            ]
        )
    )

    let invalidatedStore = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    invalidatedStore.dateWindow = .sevenDays
    invalidatedStore.loadFromDiskSynchronously()
    try requireEqual(invalidatedStore.summary.eventCount, 4, "changed file is reparsed after cache invalidation")
    try requireEqual(invalidatedStore.summary.tokens.total, 2_380, "changed file contributes new token delta")
    try requireEqual(invalidatedStore.scanDiagnostics.cachedFileCount, 1, "unchanged file still comes from cache")

    try FileManager.default.removeItem(at: archivedFile)
    let prunedStore = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    prunedStore.dateWindow = .sevenDays
    prunedStore.loadFromDiskSynchronously()
    try requireEqual(prunedStore.scanDiagnostics.scannedFileCount, 1, "deleted session file no longer scanned")
    try requireEqual(prunedStore.scanDiagnostics.cachedFileCount, 1, "remaining file still comes from cache after prune")
    let prunedCache = try String(contentsOf: cacheURL, encoding: .utf8)
    try require(!prunedCache.contains("019parser-archive-session"), "deleted session file pruned from cache")

    prunedStore.clearParseCache()
    try requireEqual(prunedStore.scanDiagnostics.cachedFileCount, 0, "clear cache resets cache hit count")
    try requireEqual(prunedStore.scanDiagnostics.cacheSizeBytes, 0, "clear cache resets cache size")
    try requireEqual(prunedStore.loadMessage, "Cleared local parse caches", "clear cache status message")
    try require(!FileManager.default.fileExists(atPath: cacheURL.path), "clear cache removes cache file")
}

@MainActor
private func testParseDiagnosticsReportMalformedTokenLines() throws {
    let codexHome = try makeTemporaryCodexHome()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: codexHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let sessionID = "019parser-malformed-session"
    try writeJSONL(codexHome.appendingPathComponent("session_index.jsonl"), [
        ["id": sessionID, "thread_name": "Malformed parser fixture"]
    ])

    let sessionFile = codexHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 1))-\(sessionID).jsonl")
    let malformedTokenLine = "{\"timestamp\":\"\(isoString(daysAgo: 1))\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"total_tokens\":100}"
    let validLines = try [
        jsonLine([
            "type": "session_meta",
            "session_id": sessionID,
            "cwd": "/tmp/Malformed Parser Project",
            "model": "gpt-5.5"
        ]),
        malformedTokenLine,
        jsonLine(tokenEvent(
            timestamp: isoString(daysAgo: 1, secondsOffset: 10),
            info: [
                "total_token_usage": tokenUsage(input: 400, cached: 100, output: 40, reasoning: 5, total: 440)
            ]
        ))
    ]
    try FileManager.default.createDirectory(at: sessionFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try (validLines.joined(separator: "\n") + "\n").write(to: sessionFile, atomically: true, encoding: .utf8)

    let store = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    store.dateWindow = .sevenDays
    store.loadFromDiskSynchronously()

    try requireEqual(store.summary.eventCount, 1, "malformed parser keeps valid token event")
    try requireEqual(store.summary.tokens.total, 440, "malformed parser valid token total")
    try requireEqual(store.scanDiagnostics.parseIssueCount, 1, "malformed parser parse issue count")
    try require(store.scanDiagnostics.latestParseIssue?.contains("invalid token JSON") == true, "malformed parser latest issue text")
    try requireEqual(store.healthStatus.title, "Some log lines were skipped", "malformed parser health title")
    try requireEqual(store.healthStatus.level, .warning, "malformed parser health level")
    try require(store.diagnosticSummary.contains("parseIssues=1"), "malformed parser diagnostic summary")

    let report = AppSettings(preferences: isolatedPreferences(), refreshLoginStatus: false).diagnosticReport(store: store)
    try require(report.contains("Parse issues: 1"), "malformed parser diagnostic report parse count")
    try require(report.contains("Latest parse issue:"), "malformed parser diagnostic report latest issue")

    let cachedStore = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    cachedStore.dateWindow = .sevenDays
    cachedStore.loadFromDiskSynchronously()
    try requireEqual(cachedStore.scanDiagnostics.cachedFileCount, 1, "malformed parser cached file count")
    try requireEqual(cachedStore.scanDiagnostics.parseIssueCount, 1, "malformed parser cached parse issue count")
    try requireEqual(cachedStore.healthStatus.title, "Some log lines were skipped", "malformed parser cached health title")
}

@MainActor
private func testParserHandlesCounterResetsAndFallbackRepeats() throws {
    let codexHome = try makeTemporaryCodexHome()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: codexHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let sessionID = "019parser-reset-session"
    try writeJSONL(codexHome.appendingPathComponent("session_index.jsonl"), [
        ["id": sessionID, "thread_name": "Counter reset fixture"]
    ])

    let fallbackA = tokenUsage(input: 30, cached: 0, output: 10, reasoning: 0, total: 40)
    let fallbackB = tokenUsage(input: 20, cached: 0, output: 5, reasoning: 0, total: 25)
    let sessionFile = codexHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 1))-\(sessionID).jsonl")
    try writeJSONL(sessionFile, [
        [
            "type": "session_meta",
            "session_id": sessionID,
            "cwd": "/tmp/Counter Reset Project",
            "model": "gpt-5.6-luna"
        ],
        tokenEvent(timestamp: isoString(daysAgo: 1), info: [
            "total_token_usage": tokenUsage(input: 80, cached: 0, output: 20, reasoning: 0, total: 100)
        ]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 1), info: [
            "total_token_usage": tokenUsage(input: 10, cached: 0, output: 10, reasoning: 0, total: 20)
        ]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 2), info: [
            "total_token_usage": tokenUsage(input: 30, cached: 0, output: 20, reasoning: 0, total: 50)
        ]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 3), info: ["last_token_usage": fallbackA]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 4), info: ["last_token_usage": fallbackA]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 5), info: ["last_token_usage": fallbackB]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 6), info: ["last_token_usage": fallbackA])
    ])

    let store = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    store.dateWindow = .sevenDays
    store.loadFromDiskSynchronously()

    try requireEqual(store.summary.eventCount, 7, "counter reset and per-turn event count")
    try requireEqual(store.summary.tokens.input, 220, "counter reset and per-turn input total")
    try requireEqual(store.summary.tokens.output, 75, "counter reset and per-turn output total")
    try requireEqual(store.summary.tokens.total, 295, "counter reset and per-turn total")
}

@MainActor
private func testParserPrefersPerTurnUsageAndResolvesAutoReviewModel() throws {
    let codexHome = try makeTemporaryCodexHome()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: codexHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let sessionID = "019parser-last-usage-session"
    let sessionFile = codexHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 1))-\(sessionID).jsonl")
    try writeJSONL(sessionFile, [
        [
            "type": "session_meta",
            "session_id": sessionID,
            "cwd": "/tmp/Per Turn Project",
            "model": "codex-auto-review"
        ],
        tokenEvent(timestamp: isoString(daysAgo: 1), info: [
            "last_token_usage": tokenUsage(input: 100, cached: 80, output: 20, reasoning: 5, total: 120),
            "total_token_usage": tokenUsage(input: 1_000, cached: 900, output: 100, reasoning: 40, total: 1_100)
        ]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 1), info: [
            "last_token_usage": tokenUsage(input: 60, cached: 50, output: 10, reasoning: 3, total: 70),
            "total_token_usage": tokenUsage(input: 1_600, cached: 1_400, output: 180, reasoning: 60, total: 1_780)
        ]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 2), info: [
            "last_token_usage": tokenUsage(input: 0, cached: 0, output: 0, reasoning: 0, total: 123)
        ]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 3), info: [
            "last_token_usage": tokenUsage(input: 0, cached: 0, output: 0, reasoning: 0, total: 0),
            "total_token_usage": tokenUsage(input: 2_000, cached: 1_800, output: 200, reasoning: 80, total: 2_200)
        ])
    ])

    let store = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    store.dateWindow = .sevenDays
    store.loadFromDiskSynchronously()

    try requireEqual(store.summary.tokens.input, 160, "per-turn input is preferred over cumulative totals")
    try requireEqual(store.summary.tokens.cachedInput, 130, "per-turn cached input")
    try requireEqual(store.summary.tokens.nonCachedInput, 30, "per-turn non-cached input")
    try requireEqual(store.summary.tokens.output, 30, "per-turn output")
    try requireEqual(store.summary.tokens.total, 190, "per-turn total")
    try requireEqual(store.summary.eventCount, 2, "empty and total-only per-turn rows are ignored")
    try requireEqual(store.modelRows.map(\.label), ["gpt-5.5"], "auto-review model fallback")
}

@MainActor
private func testParserSkipsThreadSpawnAndForkReplayHistory() throws {
    let codexHome = try makeTemporaryCodexHome()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: codexHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let parentID = "019parser-replay-parent"
    let parentUsageA = tokenUsage(input: 1_000, cached: 900, output: 200, reasoning: 50, total: 1_200)
    let parentUsageB = tokenUsage(input: 500, cached: 450, output: 100, reasoning: 25, total: 600)
    let parentFile = codexHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 1))-\(parentID).jsonl")
    try writeJSONL(parentFile, [
        ["type": "session_meta", "session_id": parentID, "cwd": "/tmp/Replay Project", "model": "gpt-5.5"],
        tokenEvent(timestamp: isoString(daysAgo: 1), info: [
            "last_token_usage": parentUsageA,
            "total_token_usage": parentUsageA
        ]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 1), info: [
            "last_token_usage": parentUsageB,
            "total_token_usage": tokenUsage(input: 1_500, cached: 1_350, output: 300, reasoning: 75, total: 1_800)
        ])
    ])

    let threadID = "019parser-thread-spawn"
    let threadTimestamp = isoString(daysAgo: 1, secondsOffset: 10)
    let threadFile = codexHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 1))-\(threadID).jsonl")
    try writeJSONL(threadFile, [
        [
            "timestamp": threadTimestamp,
            "type": "session_meta",
            "session_id": threadID,
            "model": "gpt-5.5",
            "source": ["subagent": ["thread_spawn": ["parent_thread_id": parentID]]]
        ],
        tokenEvent(timestamp: threadTimestamp, info: [
            "last_token_usage": parentUsageA,
            "total_token_usage": parentUsageA
        ]),
        tokenEvent(timestamp: threadTimestamp, info: [
            "last_token_usage": parentUsageB,
            "total_token_usage": tokenUsage(input: 1_500, cached: 1_350, output: 300, reasoning: 75, total: 1_800)
        ]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 11), info: [
            "last_token_usage": tokenUsage(input: 100, cached: 90, output: 20, reasoning: 5, total: 120),
            "total_token_usage": tokenUsage(input: 100, cached: 90, output: 20, reasoning: 5, total: 120)
        ])
    ])

    let forkID = "019parser-fork"
    let forkTimestamp = isoString(daysAgo: 1, secondsOffset: 20)
    let forkFile = codexHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 1))-\(forkID).jsonl")
    try writeJSONL(forkFile, [
        [
            "timestamp": forkTimestamp,
            "type": "session_meta",
            "session_id": forkID,
            "model": "gpt-5.5",
            "forked_from_id": parentID
        ],
        tokenEvent(timestamp: forkTimestamp, info: [
            "last_token_usage": parentUsageA,
            "total_token_usage": parentUsageA
        ]),
        tokenEvent(timestamp: forkTimestamp, info: [
            "last_token_usage": parentUsageB,
            "total_token_usage": tokenUsage(input: 1_500, cached: 1_350, output: 300, reasoning: 75, total: 1_800)
        ]),
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 21), info: [
            "last_token_usage": tokenUsage(input: 200, cached: 180, output: 40, reasoning: 10, total: 240),
            "total_token_usage": tokenUsage(input: 200, cached: 180, output: 40, reasoning: 10, total: 240)
        ])
    ])

    let store = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    store.dateWindow = .sevenDays
    store.loadFromDiskSynchronously()

    try requireEqual(store.summary.eventCount, 4, "parent and real branch events only")
    try requireEqual(store.summary.tokens.input, 1_800, "replayed branch input is excluded")
    try requireEqual(store.summary.tokens.cachedInput, 1_620, "replayed branch cache is excluded")
    try requireEqual(store.summary.tokens.output, 360, "replayed branch output is excluded")
    try requireEqual(store.summary.tokens.total, 2_160, "replayed branch total is excluded")
}

@MainActor
private func testParserDeduplicatesCopiedEventsAcrossSessionFiles() throws {
    let codexHome = try makeTemporaryCodexHome()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: codexHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let sharedTimestamp = isoString(daysAgo: 1)
    let sharedUsage = tokenUsage(input: 300, cached: 250, output: 50, reasoning: 10, total: 350)
    for sessionID in ["019parser-copy-a", "019parser-copy-b"] {
        let file = codexHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 1))-\(sessionID).jsonl")
        var lines: [[String: Any]] = [
            ["type": "session_meta", "session_id": sessionID, "model": "gpt-5.5"],
            tokenEvent(timestamp: sharedTimestamp, info: ["last_token_usage": sharedUsage])
        ]
        if sessionID.hasSuffix("b") {
            lines.append(tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 1), info: [
                "last_token_usage": tokenUsage(input: 100, cached: 80, output: 20, reasoning: 5, total: 120)
            ]))
        }
        try writeJSONL(file, lines)
    }

    let store = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    store.dateWindow = .sevenDays
    store.loadFromDiskSynchronously()

    try requireEqual(store.summary.eventCount, 2, "copied event appears once")
    try requireEqual(store.summary.tokens.input, 400, "copied input is deduplicated")
    try requireEqual(store.summary.tokens.output, 70, "unique event is retained")
    try requireEqual(store.summary.tokens.total, 470, "copied total is deduplicated")
}

@MainActor
private func testParserPrefersActiveCopyOverArchivedRelativePath() throws {
    let codexHome = try makeTemporaryCodexHome()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: codexHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let relativePath = "2026/07/15/shared-session.jsonl"
    try writeJSONL(codexHome.appendingPathComponent("sessions/\(relativePath)"), [
        ["type": "session_meta", "session_id": "active", "model": "gpt-5.5"],
        tokenEvent(timestamp: isoString(daysAgo: 1), info: [
            "last_token_usage": tokenUsage(input: 100, cached: 80, output: 20, reasoning: 5, total: 120)
        ])
    ])
    try writeJSONL(codexHome.appendingPathComponent("archived_sessions/\(relativePath)"), [
        ["type": "session_meta", "session_id": "archived", "model": "gpt-5.5"],
        tokenEvent(timestamp: isoString(daysAgo: 1, secondsOffset: 1), info: [
            "last_token_usage": tokenUsage(input: 900, cached: 700, output: 100, reasoning: 20, total: 1_000)
        ])
    ])

    let store = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    store.dateWindow = .sevenDays
    store.loadFromDiskSynchronously()

    try requireEqual(store.summary.eventCount, 1, "active copy wins over archived duplicate path")
    try requireEqual(store.summary.tokens.input, 100, "archived duplicate path is ignored")
    try requireEqual(store.summary.tokens.total, 120, "active duplicate-path total")
}

@MainActor
private func testParserBoundsOversizedRelevantLines() throws {
    let codexHome = try makeTemporaryCodexHome()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: codexHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let sessionID = "019parser-oversized-session"
    try writeJSONL(codexHome.appendingPathComponent("session_index.jsonl"), [
        ["id": sessionID, "thread_name": "Oversized line fixture"]
    ])

    let sessionMeta = try jsonLine([
        "type": "session_meta",
        "session_id": sessionID,
        "cwd": "/tmp/Oversized Line Project",
        "model": "gpt-5.5"
    ])
    let oversizedTokenLine = "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"padding\":\"" + String(repeating: "x", count: 8 * 1024 * 1024) + "\"}}"
    let validTokenLine = try jsonLine(tokenEvent(
        timestamp: isoString(daysAgo: 1),
        info: [
            "total_token_usage": tokenUsage(input: 400, cached: 100, output: 40, reasoning: 5, total: 440)
        ]
    ))

    let sessionFile = codexHome.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 1))-\(sessionID).jsonl")
    try FileManager.default.createDirectory(at: sessionFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    let pendingCompaction = try jsonLine([
        "type": "token_usage_record", "timestamp": isoString(daysAgo: 1),
        "payload": ["response_id": "large-compaction", "usage": tokenUsage(input: 180, cached: 0, output: 20, reasoning: 0, total: 200)]
    ])
    let padding = String(repeating: "x", count: 9 * 1024 * 1024)
    let largeCompaction = "{\"timestamp\":\"\(isoString(daysAgo: 1))\",\"ordinal\":123,\"type\":\"compacted\",\"payload\":{\"compaction_response_id\":\"large-compaction\",\"history\":\"\(padding)\"}}"
    let unrelatedResponse = "{\"type\":\"response_item\",\"payload\":{\"nested\":\"token_usage_record\",\"text\":\"\(padding)\"}}"
    try "\(sessionMeta)\n\(oversizedTokenLine)\n\(validTokenLine)\n\(pendingCompaction)\n\(largeCompaction)\n\(unrelatedResponse)\n".write(to: sessionFile, atomically: true, encoding: .utf8)

    let store = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    store.dateWindow = .sevenDays
    store.loadFromDiskSynchronously()

    try requireEqual(store.summary.eventCount, 2, "oversized parser keeps valid events and compaction markers")
    try requireEqual(store.summary.tokens.total, 640, "oversized parser includes large compaction marker usage")
    try requireEqual(store.scanDiagnostics.parseIssueCount, 1, "oversized parser issue count")
    try require(store.scanDiagnostics.latestParseIssue?.contains("8 MB safety limit") == true, "oversized parser issue detail")
}

@MainActor
private func testCodexJSONLParsing() throws {
    let codexHome = try buildCodexFixture()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: codexHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let store = UsageStore(codexHome: codexHome, cacheURL: cacheURL)
    store.rates = [
        ModelRate(model: "gpt-5.5", inputPerMillion: 10.0, cachedInputPerMillion: 1.0, outputPerMillion: 20.0),
        ModelRate(model: "gpt-5.3-codex", inputPerMillion: 2.0, cachedInputPerMillion: 0.5, outputPerMillion: 8.0)
    ]
    store.dateWindow = .sevenDays
    store.loadFromDiskSynchronously()

    try requireEqual(store.summary.eventCount, 3, "parser event count")
    try requireEqual(store.summary.sessionCount, 2, "parser session count")
    try requireEqual(store.summary.tokens.total, 2_160, "parser total token count")
    try requireEqual(store.summary.tokens.input, 1_900, "parser input token count")
    try requireEqual(store.summary.tokens.cachedInput, 400, "parser cached token count")
    try requireEqual(store.summary.tokens.output, 260, "parser output token count")
    try requireEqual(store.summary.tokens.reasoningOutput, 25, "parser reasoning token count")
    try requireApprox(store.summary.cost, 0.017_99, "parser estimated cost")
    try requireEqual(store.loadMessage, "Loaded 3 token events", "parser load message")
    try requireEqual(store.scanDiagnostics.codexHomePath, codexHome.path, "scan diagnostic codex home path")
    try requireEqual(store.scanDiagnostics.loadedWindowTitle, "14 days", "scan diagnostic loaded window")
    try requireEqual(store.scanDiagnostics.scannedFileCount, 2, "scan diagnostic scanned file count")
    try requireEqual(store.scanDiagnostics.cachedFileCount, 0, "scan diagnostic cached file count")
    try require(store.scanDiagnostics.cacheSizeBytes > 0, "scan diagnostic cache size")
    try requireEqual(store.scanDiagnostics.eventCount, 3, "scan diagnostic event count")
    try require(store.scanDiagnostics.latestEventAt != nil, "scan diagnostic latest event date")
    try require(store.scanDiagnostics.latestLimitAt != nil, "scan diagnostic latest limits date")
    try require(store.scanDiagnostics.completedAt != nil, "scan diagnostic completion date")
    try requireEqual(store.formattedDiagnosticDate(nil), "No data", "nil diagnostic date")
    try require(store.diagnosticSummary.contains("files=2"), "diagnostic summary file count")
    try require(store.diagnosticSummary.contains("cachedFiles=0"), "diagnostic summary cached file count")
    try require(store.diagnosticSummary.contains("cacheBytes="), "diagnostic summary cache size")
    try require(store.diagnosticSummary.contains("parseIssues=0"), "diagnostic summary parse issue count")
    try requireEqual(store.projectRows.count, 2, "parser project row count")
    try require(store.chatRows.contains { $0.label == "Parser fixture" }, "parser session index title")
    try require(store.chatRows.contains { $0.label == "Archived parser fixture" }, "parser archived title")
    try requireEqual(store.latestLimits?.planType, "pro", "parser rate limit plan")
    try requireEqual(store.latestLimits?.resetCreditsDescription, "2 reset credits available", "parser reset credits")
    try requireEqual(store.latestLimits?.resetCredits.count, 2, "parser reset-credit expiry count")
    try requireEqual(store.latestLimits?.resetCredits.first?.label, "Reset Credit 1", "parser reset-credit label")
    try require(store.latestLimits?.resetCredits.first?.expiresAt != nil, "parser reset-credit expiry date")

    let csv = store.csvString()
    try require(csv.contains("Parser fixture"), "parser CSV chat title")
    try require(csv.contains("Archived parser fixture"), "parser CSV archived title")
    try require(!csv.contains("Old parser fixture"), "parser excludes old file from 7-day scan")
}

@MainActor
private func testLongRunningSessionIncludesRecentEvents() throws {
    let codexHome = try makeTemporaryCodexHome()
    let cacheURL = try makeTemporaryCacheURL()
    defer {
        try? FileManager.default.removeItem(at: codexHome)
        try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent())
    }

    let sessionID = "019long-running-session"
    try writeJSONL(codexHome.appendingPathComponent("session_index.jsonl"), [
        ["id": sessionID, "thread_name": "Long-running fixture"]
    ])

    let sessionFile = codexHome.appendingPathComponent(
        "sessions/rollout-\(currentDayString(daysAgo: 45))-\(sessionID).jsonl"
    )
    try writeJSONL(sessionFile, [
        [
            "type": "session_meta",
            "session_id": sessionID,
            "cwd": "/tmp/Long Running Project",
            "model": "gpt-5.5"
        ],
        tokenEvent(
            timestamp: isoString(daysAgo: 45),
            info: [
                "total_token_usage": tokenUsage(input: 900, cached: 100, output: 100, reasoning: 10, total: 1_000)
            ]
        ),
        tokenEvent(
            timestamp: isoString(daysAgo: 1),
            info: [
                "total_token_usage": tokenUsage(input: 1_400, cached: 200, output: 200, reasoning: 20, total: 1_600)
            ]
        )
    ])

    let store = UsageStore(codexHome: codexHome, preferences: isolatedPreferences(), cacheURL: cacheURL)
    store.dateWindow = .sevenDays
    store.loadFromDiskSynchronously()

    try requireEqual(store.scanDiagnostics.scannedFileCount, 1, "long-running session file scanned")
    try requireEqual(store.scanDiagnostics.eventCount, 1, "long-running session clips old events")
    try requireEqual(store.summary.eventCount, 1, "long-running session recent event count")
    try requireEqual(store.summary.sessionCount, 1, "long-running session count")
    try requireEqual(store.summary.tokens.total, 600, "long-running session recent token delta")
    try requireEqual(store.summary.tokens.input, 500, "long-running session recent input delta")
    try requireEqual(store.summary.tokens.cachedInput, 100, "long-running session recent cached delta")
    try requireEqual(store.summary.tokens.output, 100, "long-running session recent output delta")
    try require(!store.isLoadingSelectedWindow, "loaded seven-day window has coverage")

    store.dateWindow = .thirtyDays
    try require(store.isLoadingSelectedWindow, "wider window waits for additional coverage")
}

@MainActor
private func testExtremeNumericLogValuesAreContained() throws {
    let root = try makeTemporaryCodexHome()
    defer { try? FileManager.default.removeItem(at: root) }
    let sessionID = "019extreme-numeric-session"
    try writeJSONL(root.appendingPathComponent("session_index.jsonl"), [
        ["id": sessionID, "thread_name": "Extreme numeric fixture"]
    ])
    try writeJSONL(root.appendingPathComponent("sessions/rollout-\(currentDayString(daysAgo: 0))-\(sessionID).jsonl"), [
        [
            "type": "session_meta",
            "session_id": sessionID,
            "cwd": "/tmp/Numeric Fixture",
            "model": "gpt-5.5"
        ],
        tokenEvent(
            timestamp: isoString(daysAgo: 0),
            info: [
                "total_token_usage": [
                    "input_tokens": 1e100,
                    "cached_input_tokens": -50,
                    "output_tokens": "NaN",
                    "reasoning_output_tokens": -10,
                    "total_tokens": 42
                ]
            ],
            limits: [
                "plan_type": "pro",
                "primary": [
                    "used_percent": "Infinity",
                    "window_minutes": 1e100,
                    "resets_at": 1e100
                ]
            ]
        )
    ])

    let store = UsageStore(codexHome: root, preferences: isolatedPreferences(), cacheURL: try makeTemporaryCacheURL())
    store.dateWindow = .lifetime
    store.loadFromDiskSynchronously()

    try requireEqual(store.summary.tokens, .zero, "extreme and total-only token fields are discarded")
    try require(store.latestLimits?.primary == nil, "invalid limit window is ignored instead of showing 100% left")
}

@MainActor
private func testPrivacyManifestDeclaresRequiredReasonAPIs() throws {
    let url = URL(fileURLWithPath: "Resources/PrivacyInfo.xcprivacy")
    let data = try Data(contentsOf: url)
    guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
        throw TestFailure(description: "privacy manifest is not a dictionary")
    }

    try requireEqual(plist["NSPrivacyTracking"] as? Bool, false, "privacy manifest tracking disabled")
    try requireEqual((plist["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0, "privacy manifest collected data empty")

    guard let accessedTypes = plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]],
          let userDefaults = accessedTypes.first(where: { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults" }),
          let reasons = userDefaults["NSPrivacyAccessedAPITypeReasons"] as? [String] else {
        throw TestFailure(description: "privacy manifest missing UserDefaults required-reason API entry")
    }
    try require(reasons.contains("CA92.1"), "privacy manifest UserDefaults reason")
}

private let pricingDocumentFixture = """
# Pricing
Prices per 1M tokens.
### Standard pricing data

| Model | Short context input | Short context cached input | Short context cache writes | Short context output | Long context input | Long context cached input | Long context cache writes | Long context output |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| gpt-6.1-sol | $2.00 | $0.10 | $2.50 | $10.00 | $4.00 | $0.20 | $5.00 | $15.00 |
| gpt-5.5-pro (<272K context length) | $30.00 | - | - | $180.00 | $60.00 | - | - | $270.00 |

### Batch pricing data
| gpt-6.1-sol | $1.00 | $0.05 | $1.25 | $5.00 | $2.00 | $0.10 | $2.50 | $7.50 |
"""

// Zstandard v1.5.7 fixture: one synthetic 2020-01-01 request, 120 tokens.
private let compressedUsageFixture = Data(base64Encoded: "KLUv/WTuAC0HAPLOLCBgSasDCKrxizeUpsWQ2Ul2+XNHEFCH+q3gVJboiCVwAoYYY8xjUb39g6TktbeslPnJo5v9SYHEVFlq/WQa6NzA1zRR3KRmtezBaz/v1+xKTxO2E3apnyrouUEmykSHUWBkYWSRRx5Hh041P2GI8b0UYZkBgNValX4IggN0fVhYP0cCkKJhcvRF2bqfq2v9GuacKWWULpgyKwPdrqOz9gQ6U7sgFPy5anXpbWNWPrpCRD8REQD0YFJwc4aHNw6oTtnkjJ6y4vR8c2kf1IpvI2mZRZk8rsw7vK7TCMuJEmBtoaB5+Rg1")!

@MainActor
private func testCompressedLogsAndDuplicateFormats() throws {
    let root = try makeTemporaryCodexHome()
    let cache = root.appendingPathComponent("parse-cache.json")
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = root.appendingPathComponent("sessions/fixture.jsonl.zst")
    try compressedUsageFixture.write(to: archive)
    let store = UsageStore(codexHome: root, preferences: isolatedPreferences(), cacheURL: cache)
    store.dateWindow = .lifetime
    store.loadFromDiskSynchronously()
    try requireEqual(store.summary.tokens.total, 120, "compressed historical usage is loaded")
    try requireEqual(store.summary.sessionCount, 1, "compressed thread identity")
    try requireEqual(store.entries.first?.sessionID, "compressed-thread", "thread ID preferred to runtime session")
    try requireEqual(store.entries.first?.projectPath, "/tmp/Synthetic Project", "structured metadata project")
    try requireEqual(store.scanDiagnostics.parseIssueCount, 0, "valid compressed stream")
    store.loadFromDiskSynchronously()
    try requireEqual(store.scanDiagnostics.cachedFileCount, 1, "compressed parse cached")
    let input = try SessionLogInput(url: archive)
    var plain = Data()
    while let chunk = try input.read(upToCount: 7) { plain.append(chunk) }
    try plain.write(to: root.appendingPathComponent("sessions/fixture.jsonl"))
    try compressedUsageFixture.write(to: root.appendingPathComponent("archived_sessions/fixture.jsonl.zst"))
    store.loadFromDiskSynchronously()
    try requireEqual(store.scanDiagnostics.scannedFileCount, 1, "plain and compressed active/archive copies scanned once")
    try requireEqual(store.summary.tokens.total, 120, "compression never doubles usage")
    try require(SessionLogDiscovery.recentFiles(codexHome: root).contains { $0.lastPathComponent.hasSuffix(".jsonl.zst") }, "compressed log watching")
}

@MainActor
private func testCompressedStreamErrorsAndConcatenatedFrames() throws {
    let root = try makeTemporaryCodexHome()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = root.appendingPathComponent("sessions/fixture.jsonl.zst")
    try (compressedUsageFixture + compressedUsageFixture).write(to: archive)
    let reader = try SessionLogInput(url: archive)
    var decoded = Data()
    while let chunk = try reader.read(upToCount: 13) { decoded.append(chunk) }
    try requireEqual(decoded.count, 2 * 494, "concatenated frames fully decoded in bounded chunks")
    for bad in [Data("not a zstd stream".utf8), Data(compressedUsageFixture.dropLast(9))] {
        try bad.write(to: archive)
        let store = UsageStore(codexHome: root, preferences: isolatedPreferences(), cacheURL: root.appendingPathComponent(UUID().uuidString))
        store.dateWindow = .lifetime
        store.loadFromDiskSynchronously()
        try require(store.scanDiagnostics.parseIssueCount > 0, "corrupt/truncated compression is reported, not silently ignored")
    }
}

@MainActor
private func testThreadIdentityWithSharedRuntimeAndSpacedJSON() throws {
    let root = try makeTemporaryCodexHome()
    defer { try? FileManager.default.removeItem(at: root) }
    for number in 1...2 {
        let metadata = "{ \"type\" : \"session_meta\", \"payload\" : { \"id\" : \"thread-\(number)\", \"session_id\" : \"shared-runtime\", \"model\" : \"gpt-5.5\", \"instructions\": \"" + String(repeating: "x", count: 12_000) + "\" } }"
        let usage = "{ \"timestamp\" : \"2020-01-0\(number)T12:00:00Z\", \"type\" : \"event_msg\", \"payload\" : { \"type\" : \"token_count\", \"info\" : { \"last_token_usage\" : { \"input_tokens\" : 100, \"output_tokens\" : 20, \"total_tokens\" : 120 } } } }"
        try (metadata + "\n" + usage + "\n").write(to: root.appendingPathComponent("sessions/\(number).jsonl"), atomically: true, encoding: .utf8)
    }
    let store = UsageStore(codexHome: root, preferences: isolatedPreferences(), cacheURL: root.appendingPathComponent("cache"))
    store.dateWindow = .lifetime
    store.loadFromDiskSynchronously()
    try requireEqual(store.summary.sessionCount, 2, "shared runtime does not merge distinct chats")
    try requireEqual(store.summary.tokens.total, 240, "JSON whitespace does not lose usage")
}

@MainActor
private func testRepeatedCumulativeSnapshotsDoNotRepeatRequest() throws {
    let root = try makeTemporaryCodexHome()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = tokenUsage(input: 100, cached: 80, output: 20, reasoning: 5, total: 120)
    let reset = tokenUsage(input: 50, cached: 40, output: 10, reasoning: 3, total: 60)
    try writeJSONL(root.appendingPathComponent("sessions/repeated.jsonl"), [
        ["type": "session_meta", "session_id": "thread", "model": "gpt-5.5"],
        tokenEvent(timestamp: isoString(daysAgo: 0), info: ["last_token_usage": first, "total_token_usage": first]),
        tokenEvent(timestamp: isoString(daysAgo: 0, secondsOffset: 1), info: ["last_token_usage": first, "total_token_usage": first]),
        tokenEvent(timestamp: isoString(daysAgo: 0, secondsOffset: 2), info: ["last_token_usage": reset, "total_token_usage": reset]),
        tokenEvent(timestamp: isoString(daysAgo: 0, secondsOffset: 3), info: ["last_token_usage": reset, "total_token_usage": reset])
    ])
    let store = UsageStore(codexHome: root, preferences: isolatedPreferences(), cacheURL: root.appendingPathComponent("cache"))
    store.loadFromDiskSynchronously()
    try requireEqual(store.summary.eventCount, 2, "status-only cumulative repeats excluded")
    try requireEqual(store.summary.tokens.total, 180, "counter resets still count new requests")
}

@MainActor
private func testCompactionRecordsWithoutDoubleCountingSnapshots() throws {
    let root = try makeTemporaryCodexHome()
    defer { try? FileManager.default.removeItem(at: root) }
    let usage = tokenUsage(input: 100, cached: 80, output: 20, reasoning: 5, total: 120)
    let sameInstant = isoString(daysAgo: 0, secondsOffset: 3)
    func request(_ id: String, _ offset: Double) -> [String: Any] {
        ["type": "token_usage_record", "timestamp": offset == 3 ? sameInstant : isoString(daysAgo: 0, secondsOffset: offset), "payload": ["response_id": id, "usage": usage, "model": "gpt-5.5"]]
    }
    func marker(_ id: String) -> [String: Any] { ["type": "compacted", "payload": ["compaction_response_id": id]] }
    try writeJSONL(root.appendingPathComponent("sessions/compactions.jsonl"), [
        ["type": "session_meta", "session_id": "thread", "model": "gpt-5.5"],
        request("normal", 0),
        tokenEvent(timestamp: isoString(daysAgo: 0, secondsOffset: 1), info: ["last_token_usage": usage, "total_token_usage": usage]),
        marker("normal"),
        request("remote-compaction", 2), marker("remote-compaction"), marker("remote-compaction"),
        marker("out-of-order"), request("out-of-order", 3), request("out-of-order", 4),
        request("same-instant", 3), marker("same-instant"),
        request("unmatched-normal-record", 5)
    ])
    let store = UsageStore(codexHome: root, preferences: isolatedPreferences(), cacheURL: root.appendingPathComponent("cache"))
    store.loadFromDiskSynchronously()
    try requireEqual(store.summary.eventCount, 4, "distinct response IDs count even with identical timestamps and usage")
    try requireEqual(store.summary.tokens.total, 480, "new records do not double mirrored snapshots")
    store.loadFromDiskSynchronously()
    try requireEqual(store.summary.tokens.total, 480, "response identities survive cached scans")
}

@MainActor
private func testLifetimeTrendIncludesAllAvailableHistory() throws {
    let store = configuredStore()
    store.dateWindow = .lifetime
    store.entries.append(makeEntry(id: "old", daysAgo: 200, sessionID: "old", chatTitle: "Old", projectPath: "/tmp/test", model: "gpt-5.5", tokens: UsageTokens(input: 100, cachedInput: 0, output: 20, reasoningOutput: 0, total: 120)))
    store.recompute()
    try require(store.dailyRows.count > 190, "lifetime includes history older than fourteen days")
    try requireEqual(store.dailyRows.reduce(0) { $0 + $1.tokens.total }, store.summary.tokens.total, "entire lifetime appears in chart")
    try requireApprox(store.dailyRows.reduce(0) { $0 + $1.cost }, store.summary.cost, "lifetime chart cost reconciles")
    try require(store.historyCaption.hasPrefix("Local:"), "history range labeled as local coverage")
    store.entries.append(makeEntry(id: "older", daysAgo: 800, sessionID: "older", chatTitle: "Older", projectPath: "/tmp/test", model: "gpt-5.5", tokens: UsageTokens(input: 100, cachedInput: 0, output: 20, reasoningOutput: 0, total: 120)))
    store.recompute()
    try require(store.dailyRows.count < 30, "multi-year history uses monthly buckets")
    try requireEqual(store.dailyRows.reduce(0) { $0 + $1.tokens.total }, store.summary.tokens.total, "monthly buckets retain all historical usage")
}

@MainActor
private func testAstraRequestAndLongContext() throws {
    let root = try makeTemporaryCodexHome()
    defer { try? FileManager.default.removeItem(at: root) }
    let usage = tokenUsage(input: 300_000, cached: 200_000, output: 1_000, reasoning: 500, total: 301_000)
    let timestamp = isoString(daysAgo: 0, secondsOffset: 0)
    let model = "openai/gpt-6.3-astra-2026-12-14"
    try writeJSONL(root.appendingPathComponent("sessions/astra.jsonl"), [
        ["type": "session_meta", "session_id": "thread", "model": "gpt-5.5"],
        ["type": "token_usage_record", "timestamp": timestamp,
         "payload": ["response_id": "unique", "model": model, "usage": usage, "thread_token_usage": usage]],
        tokenEvent(timestamp: timestamp, info: ["last_token_usage": usage, "total_token_usage": usage]),
        tokenEvent(timestamp: timestamp, info: ["last_token_usage": usage, "total_token_usage": usage])
    ])
    let store = UsageStore(codexHome: root, preferences: isolatedPreferences(), cacheURL: root.appendingPathComponent("cache"))
    store.dateWindow = .today
    for _ in 0..<2 {
        store.loadFromDiskSynchronously()
        try requireEqual(store.summary.tokens.total, 301_000, "request, snapshot and status counted once")
        try requireEqual(store.modelRows.first?.label, model, "actual request model wins over stale context")
        try requireApprox(store.summary.cost, 1.82, "long rate includes cached subset, excludes duplicate reasoning")
        try requireEqual(store.hourlyRows.reduce(0) { $0 + $1.tokens.total }, 301_000, "hourly totals reconcile")
        try requireApprox(store.hourlyRows.reduce(0) { $0 + $1.cost }, 1.82, "hourly cost reconciles")
    }
    store.setScopeMode(.model, id: model)
    try requireEqual(store.summary.eventCount, 1, "direct model selection")
    var row = makeEntry(id: "edge", daysAgo: 0, sessionID: "s", chatTitle: "Test", projectPath: "/tmp/test",
                        model: model, tokens: UsageTokens(input: 272_000, cachedInput: 0, output: 0, reasoningOutput: 0, total: 272_000))
    row.isSingleRequest = true
    store.entries = [row]
    store.recompute()
    try requireApprox(store.summary.cost, 2.176, "boundary uses short price")
    var custom = UsageStore.defaultRates[0]
    custom.inputPerMillion = 9
    store.loadFromDiskSynchronously()
    store.applyRates([custom])
    try requireApprox(store.summary.cost, 1.02, "manual overrides remain flat")
}

@MainActor
private func testAstraMigration() throws {
    let preferences = isolatedPreferences()
    let custom = ModelRate(model: "gpt-6.2-sol", inputPerMillion: 99, cachedInputPerMillion: 1, outputPerMillion: 8)
    let oldSol = ModelRate(model: "gpt-5.6-sol", inputPerMillion: 4, cachedInputPerMillion: 0.4, outputPerMillion: 20)
    preferences.set(try JSONEncoder().encode([oldSol, custom]), forKey: "modelRates.v1")
    preferences.set(5, forKey: "modelRateCatalogVersion.v1")
    let store = UsageStore(preferences: preferences)
    try requireEqual(store.rates.first?.model, "gpt-6.3-astra", "upgrades include Astra offline")
    try require(store.rates.contains(custom), "preserve user price")
    try require(!store.rates.contains { $0.model == "gpt-5.5" }, "previously removed models stay removed")
    try requireApprox(store.rates.first { $0.model == oldSol.model }?.inputPerMillion ?? 0, 5, "replace untouched Sol rate")
    try requireEqual(UsageStore(preferences: preferences).rates, store.rates, "upgrade is idempotent")
}

@MainActor
private func testPricingDocumentParser() throws {
    let modern = """
Prices per 1M tokens.
### Standard pricing data
| Model | Short context input | Short context output | Short context cached input | Short context 30m write | Short context 12h write | Long context input | Long context output | Long context cached input | Long context 30m write | Long context 12h write |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| gpt-6.3-astra | $8.00 | $40.00 | $0.40 | $10.00 | $20.00 | $16.00 | $60.00 | $0.80 | $20.00 | $40.00 |

| Model | Input | Output | Cached input |
| --- | --- | --- | --- |
| gpt-other | $1 | $2 | $3 |
"""
    let parsed = try PricingCatalog.parse(modern)
    try requireEqual(parsed.rates.first, UsageStore.defaultRates.first, "split cache write columns ignored")
    try requireEqual(parsed.longContextRates?.first, UsageStore.defaultLongContextRates.first, "reordered long columns")
    try require((try? PricingCatalog.parse(modern.replacingOccurrences(of: "30m write", with: "input"))) == nil, "ambiguous column names rejected")
    let catalog = try PricingCatalog.parse(pricingDocumentFixture)
    try requireEqual(catalog.rates.count, 2, "only standard rows parsed")
    try requireApprox(catalog.rates[0].inputPerMillion, 2, "standard not batch or long-context input")
    try requireApprox(catalog.rates[0].cachedInputPerMillion, 0.1, "cached not cache-write rate")
    try requireApprox(catalog.rates[0].outputPerMillion, 10, "correct output column")
    try requireEqual(catalog.rates[1].model, "gpt-5.5-pro", "document context qualifier normalized")
    try requireApprox(catalog.rates[1].cachedInputPerMillion, 0, "unavailable cached rate not guessed")
    for invalid in [
        "<html>Not a pricing document</html>",
        pricingDocumentFixture.replacingOccurrences(of: "### Standard pricing data", with: "### Fast pricing data"),
        pricingDocumentFixture.replacingOccurrences(of: "Short context output", with: "Output / minute"),
        pricingDocumentFixture.replacingOccurrences(of: "$2.00", with: "$-2.00"),
        pricingDocumentFixture.replacingOccurrences(of: "$0.10", with: "$nan"),
        pricingDocumentFixture.replacingOccurrences(of: "$10.00", with: "$10 / 1K tokens"),
        pricingDocumentFixture.replacingOccurrences(of: "gpt-5.5-pro (<272K context length)", with: "gpt-6.1-sol")
    ] {
        try require((try? PricingCatalog.parse(invalid)) == nil, "malformed or different-unit catalog rejected")
    }
}

@MainActor
private func testAutomaticPricingMerge() throws {
    let preferences = isolatedPreferences()
    let store = UsageStore(preferences: preferences)
    let newRate = ModelRate(model: "gpt-test-new", inputPerMillion: 3, cachedInputPerMillion: 0.3, outputPerMillion: 15)
    var draft = store.rates.filter { $0.model != "gpt-6-luna" }
    let solIndex = draft.firstIndex { $0.model == "gpt-6.1-sol" }!
    draft[solIndex].inputPerMillion = 99
    store.applyRates(draft)
    let updatedAstra = ModelRate(model: "gpt-6-astra", inputPerMillion: 9, cachedInputPerMillion: 0.9, outputPerMillion: 45)
    let catalog = PricingCatalog(rates: UsageStore.defaultRates.filter { $0.model != "gpt-6-astra" } + [updatedAstra, newRate], checkedAt: Date())
    store.applyPricingCatalog(catalog)
    try requireApprox(store.rates.first { $0.model == "gpt-6.1-sol" }!.inputPerMillion, 99, "manual override retained")
    try requireApprox(store.rates.first { $0.model == "gpt-6-astra" }!.inputPerMillion, 9, "untouched official row updated")
    try require(!store.rates.contains { $0.model == "gpt-6-luna" }, "deleted row remains deleted")
    try requireEqual(store.rates.last, newRate, "new models added automatically")
    let reloaded = UsageStore(preferences: preferences)
    try requireEqual(reloaded.rates, store.rates, "downloaded rates persist")
    try requireEqual(reloaded.officialRates, store.officialRates, "downloaded catalog persists")
    reloaded.entries = [makeEntry(id: "new-price", daysAgo: 0, sessionID: "test", chatTitle: "Test", projectPath: "/tmp/test", model: "openai/gpt-test-new-2026-10-14", tokens: UsageTokens(input: 1_000_000, cachedInput: 0, output: 0, reasoningOutput: 0, total: 1_000_000))]
    reloaded.recompute()
    try requireApprox(reloaded.summary.cost, 3, "downloaded model dated aliases priced")
    var zeroDraft = reloaded.rates
    let newIndex = zeroDraft.firstIndex { $0.model == newRate.model }!
    zeroDraft[newIndex] = ModelRate(model: newRate.model, inputPerMillion: 0, cachedInputPerMillion: 0, outputPerMillion: 0)
    reloaded.applyRates(zeroDraft)
    reloaded.applyPricingCatalog(catalog)
    try requireApprox(reloaded.summary.cost, 0, "explicit manual zero override retained")
}

@MainActor
private func testPricingRefreshScheduling() throws {
    let preferences = isolatedPreferences()
    let store = UsageStore(preferences: preferences)
    let catalog = try PricingCatalog.parse(pricingDocumentFixture)
    try require(!store.isUpdatingPricing, "initialization never launches a network check")
    let now = Date()
    var requests = 0
    store.refreshPricingIfNeeded(now: now) { requests += 1; return catalog }
    store.refreshPricingIfNeeded(now: now) { requests += 1; return catalog }
    try require(waitUntil(timeout: 5) { !store.isUpdatingPricing }, "pricing refresh completes")
    try requireEqual(requests, 1, "in-flight requests coalesced")
    store.refreshPricingIfNeeded(now: now.addingTimeInterval(86_399)) { requests += 1; return catalog }
    try requireEqual(requests, 1, "automatic check throttled for one day")
    let oldRates = store.rates
    store.refreshPricingIfNeeded(now: now.addingTimeInterval(86_400)) { requests += 1; throw PricingCatalogError.invalidResponse }
    try require(waitUntil(timeout: 5) { !store.isUpdatingPricing }, "failed pricing request completes")
    try requireEqual(requests, 2, "automatic daily retry")
    try requireEqual(store.rates, oldRates, "offline retains previous rates")
    try require(store.pricingUpdateMessage.contains("saved rates retained"), "failure status visible")
    store.automaticPricingUpdates = false
    store.refreshPricingIfNeeded(now: now.addingTimeInterval(172_800)) { requests += 1; return catalog }
    try requireEqual(requests, 2, "disabled automatic fetch skipped")
    store.refreshPricingIfNeeded(force: true) { requests += 1; return catalog }
    try require(waitUntil(timeout: 5) { !store.isUpdatingPricing }, "manual check completes")
    try requireEqual(requests, 3, "manual check works while automatic updates off")
    let reloaded = UsageStore(preferences: preferences)
    try require(!reloaded.automaticPricingUpdates, "automatic pricing preference persists")
    reloaded.refreshPricingIfNeeded { requests += 1; return catalog }
    try requireEqual(requests, 3, "initializing store never initiates network")
}

@MainActor
private func testGPT61MigrationAndEstimate() throws {
    let preferences = isolatedPreferences()
    var oldRates = UsageStore.defaultRates.filter { !["gpt-6.1-sol", "gpt-6-sol", "gpt-6-luna"].contains($0.model) }
    oldRates.append(ModelRate(model: "gpt-6.1-sol", inputPerMillion: 0, cachedInputPerMillion: 0, outputPerMillion: 0))
    preferences.set(try JSONEncoder().encode(oldRates), forKey: "modelRates.v1")
    preferences.set(4, forKey: "modelRateCatalogVersion.v1")
    let store = UsageStore(preferences: preferences)
    store.entries = [makeEntry(id: "sol61", daysAgo: 0, sessionID: "test", chatTitle: "Test", projectPath: "/tmp/test", model: "gpt-6.1-sol", tokens: UsageTokens(input: 2_000_000, cachedInput: 1_000_000, output: 1_000_000, reasoningOutput: 500_000, total: 3_000_000))]
    store.recompute()
    try requireApprox(store.summary.cost, 12.1, "GPT-6.1 caches and reasoning priced without double counting")
    try requireEqual(store.pricingCoverage.percentText, "100%", "GPT-6.1 priced completely")
}

@MainActor
private func testLoginItemRegistrationRecovery() throws {
    var status = SMAppService.Status.notFound
    var registrations = 0
    var removals = 0
    let settings = AppSettings(preferences: isolatedPreferences(), loginItemClient: LoginItemClient(
        status: { status },
        register: { registrations += 1; status = .enabled },
        unregister: { removals += 1; status = .notRegistered },
        openSettings: {}
    ))
    try require(settings.launchAtLoginCanToggle, "notFound must not permanently disable registration")
    try require(!settings.launchAtLoginDetail.contains("Applications"), "service lookup failure does not imply an installation path")
    settings.setLaunchAtLogin(true)
    try requireEqual(registrations, 1, "retry registers a missing service")
    try require(settings.launchAtLoginEnabled, "successful registration reads enabled state")
    settings.setLaunchAtLogin(true)
    try requireEqual(registrations, 1, "enabled service is not registered twice")
    settings.toggleLaunchAtLogin()
    try requireEqual(removals, 1, "off unregisters the login item")
    try require(!settings.launchAtLoginEnabled, "successful removal reads off state")
    settings.setLaunchAtLogin(false)
    try requireEqual(removals, 1, "already unregistered service is left alone")
}

@MainActor
private func testLoginItemApprovalAndExternalChanges() throws {
    var status = SMAppService.Status.notRegistered
    var registrations = 0
    var removals = 0
    var settingsOpens = 0
    let settings = AppSettings(preferences: isolatedPreferences(), loginItemClient: LoginItemClient(
        status: { status },
        register: { registrations += 1; status = .requiresApproval },
        unregister: { removals += 1; status = .notRegistered },
        openSettings: { settingsOpens += 1 }
    ))
    settings.setLaunchAtLogin(true)
    try require(settings.launchAtLoginEnabled, "pending registration remains requested and can be switched off")
    try require(settings.launchAtLoginDetail.contains("approval"), "pending state is not presented as active")
    try requireEqual(settingsOpens, 1, "registration requiring approval opens Apple's Login Items panel")
    settings.setLaunchAtLogin(true)
    try requireEqual(registrations, 1, "pending service is not repeatedly registered")
    try requireEqual(settingsOpens, 2, "pending request can reopen approval settings")
    settings.toggleLaunchAtLogin()
    try requireEqual(removals, 1, "pending registration can be cancelled")
    status = .enabled
    settings.refreshLaunchAtLoginStatus()
    try require(settings.launchAtLoginEnabled, "external approval is observed")
    status = .notRegistered
    settings.refreshLaunchAtLoginStatus()
    try require(!settings.launchAtLoginEnabled, "external removal is observed")
    settings.openLoginItemSettings()
    try requireEqual(settingsOpens, 3, "manual Login Items shortcut uses system API")
}

@MainActor
private func testLoginItemFailuresPreserveSystemState() throws {
    var status = SMAppService.Status.notFound
    let error = NSError(domain: "LoginItemTest", code: 42, userInfo: [NSLocalizedDescriptionKey: "Registration failed"])
    let settings = AppSettings(preferences: isolatedPreferences(), loginItemClient: LoginItemClient(
        status: { status }, register: { throw error }, unregister: { throw error }, openSettings: {}
    ))
    settings.setLaunchAtLogin(true)
    try require(!settings.launchAtLoginEnabled, "failed registration never reports enabled")
    try require(settings.launchAtLoginCanToggle, "failed registration remains retryable")
    try require(settings.launchAtLoginDetail.contains("LoginItemTest 42"), "failure retains actionable system error")
    status = .enabled
    settings.setLaunchAtLogin(false)
    try require(settings.launchAtLoginEnabled, "failed removal keeps actual enabled state")
    try require(settings.launchAtLoginDetail.contains("Registration failed"), "failed removal remains visible")
}

@main
private struct RunTests {
    @MainActor
    static func main() {
        let tests: [(String, @MainActor () throws -> Void)] = [
            ("compressed logs and format deduplication", testCompressedLogsAndDuplicateFormats),
            ("compressed stream validation", testCompressedStreamErrorsAndConcatenatedFrames),
            ("thread IDs and JSON whitespace", testThreadIdentityWithSharedRuntimeAndSpacedJSON),
            ("complete lifetime trend", testLifetimeTrendIncludesAllAvailableHistory),
            ("repeated cumulative status snapshots", testRepeatedCumulativeSnapshotsDoNotRepeatRequest),
            ("compaction usage without double counting", testCompactionRecordsWithoutDoubleCountingSnapshots),
            ("Astra request identity and tier pricing", testAstraRequestAndLongContext),
            ("Astra migration", testAstraMigration),
            ("official pricing document parser", testPricingDocumentParser),
            ("automatic pricing merge and persistence", testAutomaticPricingMerge),
            ("pricing refresh scheduling and offline fallback", testPricingRefreshScheduling),
            ("GPT-6.1 migration and estimate", testGPT61MigrationAndEstimate),
            ("seven-day summary and cost", testSevenDaySummaryAndCost),
            ("today window", testTodayWindowFiltersCurrentCalendarDay),
            ("calendar window boundaries", testCalendarWindowBoundaries),
            ("complete 30-day trend", testThirtyDayTrendIncludesWholeSelectedWindow),
            ("rate lookup invalidation", testRateLookupInvalidatesAfterEveryRateEdit),
            ("bounded recent activity", testRecentActivitySelectsNewestAndPreservesTies),
            ("reused unfiltered breakdowns", testUnfilteredBreakdownsMatchCompleteOptions),
            ("bounded log discovery", testLogDiscoveryKeepsBoundedNewestFiles),
            ("background log watcher lifecycle", testLogWatcherRejectsObsoleteDiscoveryAndReopensReplacedFiles),
            ("period comparison scope", testComparisonUsesSelectedScope),
            ("scope filtering", testScopeFiltering),
            ("complete scope option lists", testScopeOptionsIncludeAllProjectsChatsAndModels),
            ("CSV export escaping", testCSVExportEscaping),
            ("lifetime total-only cost", testLifetimeIncludesOlderRowsAndTotalOnlyCost),
            ("summary text", testSummaryText),
            ("Touch Bar summary", testTouchBarSummaryText),
            ("usage health status", testUsageHealthStatus),
            ("preference persistence", testPreferencesPersistFiltersAndRates),
            ("Codex home preference", testCodexHomePreferenceCanBeChangedAndReset),
            ("unpriced model rates", testUnpricedModelsCanBeAddedToRates),
            ("pricing coverage and aliases", testPricingCoverageAndSnapshotAliases),
            ("custom rate rows", testCustomRateRowsCanBeEditedAndSanitized),
            ("transactional rate drafts", testRateDraftsStayTransactionalUntilApplied),
            ("default rate source", testDefaultRateSourceAndReset),
            ("default rate catalog migration", testDefaultRateCatalogMigration),
            ("startup refresh guard", testRefreshGuardPreventsDuplicateStartupScan),
            ("scan source consistency", testChangingCodexHomeRejectsStaleScanResults),
            ("reset-credit display", testResetCreditDisplay),
            ("credit balance is not reset inventory", testCreditBalanceIsNotResetInventory),
            ("account reset inventory schema", testAccountResetInventorySchema),
            ("account reset opt-in and offline state", testAccountResetSyncAndOfflineState),
            ("obsolete account reset responses", testResetSyncRejectsObsoleteResults),
            ("read-only reset CLI handshake", testResetCLIReadOnlyHandshake),
            ("reset CLI timeout and corrupt output", testResetCLITimeoutAndCorruptOutput),
            ("window limit expiry display", testWindowLimitExpiryDisplay),
            ("rate-limit window classification", testRateLimitWindowClassification),
            ("rate-limit snapshot selection", testRateLimitSnapshotSelectionRejectsSyntheticSlidingZero),
            ("app startup preference", testAppSettingsPersistStartupPreference),
            ("login item registration recovery", testLoginItemRegistrationRecovery),
            ("login item approval and external changes", testLoginItemApprovalAndExternalChanges),
            ("login item failure state", testLoginItemFailuresPreserveSystemState),
            ("budget settings", testBudgetSettingsAndStatus),
            ("settings import export", testSettingsConfigurationImportExport),
            ("status menu snapshot", testStatusMenuSnapshotLines),
            ("diagnostic report", testDiagnosticReportIncludesSupportContext),
            ("parse cache", testParseCacheReusesAndInvalidatesFiles),
            ("parse diagnostics", testParseDiagnosticsReportMalformedTokenLines),
            ("counter reset and per-turn parsing", testParserHandlesCounterResetsAndFallbackRepeats),
            ("per-turn usage preference", testParserPrefersPerTurnUsageAndResolvesAutoReviewModel),
            ("fork replay suppression", testParserSkipsThreadSpawnAndForkReplayHistory),
            ("copied event deduplication", testParserDeduplicatesCopiedEventsAcrossSessionFiles),
            ("active archive path deduplication", testParserPrefersActiveCopyOverArchivedRelativePath),
            ("oversized log line bounds", testParserBoundsOversizedRelevantLines),
            ("Codex JSONL parsing", testCodexJSONLParsing),
            ("long-running session parsing", testLongRunningSessionIncludesRecentEvents),
            ("extreme numeric log values", testExtremeNumericLogValuesAreContained),
            ("privacy manifest", testPrivacyManifestDeclaresRequiredReasonAPIs)
        ]

        var failures: [String] = []
        for (name, test) in tests {
            do {
                try test()
                print("PASS \(name)")
            } catch {
                let message = "FAIL \(name): \(error)"
                failures.append(message)
                print(message)
            }
        }

        if failures.isEmpty {
            print("All \(tests.count) tests passed.")
        } else {
            exit(1)
        }
    }
}
