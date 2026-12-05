import XCTest

@testable import Decaffeinate

@MainActor
final class ProcessProvenanceTests: XCTestCase {

    private func resolve(_ pid: pid_t, _ intro: FakeProcessIntrospector) -> ProcessProvenance? {
        ProcessProvenanceResolver(introspector: intro).provenance(for: pid)
    }

    // MARK: Registry

    func testRegistryClassifiesTerminalsEditorsAgents() {
        XCTAssertEqual(OriginRegistry.classify(name: "Ghostty", bundleID: nil)?.1, .terminal)
        XCTAssertEqual(
            OriginRegistry.classify(name: "x", bundleID: "com.microsoft.VSCode")?.1, .editor)
        XCTAssertEqual(
            OriginRegistry.classify(name: "x", bundleID: "com.todesktop.230313mzl4w4u92")?.1,
            .editor)
        XCTAssertEqual(
            OriginRegistry.classify(name: "x", bundleID: "com.anthropic.claude")?.1, .agentHost)
        XCTAssertNil(OriginRegistry.classify(name: "zsh", bundleID: nil))
    }

    func testFriendlyAgentNameRequiresAWordBoundary() {
        // A bare substring match relabeled ordinary holds as agent sessions —
        // changing row titles and the session-coalescing key.
        XCTAssertNil(
            ProcessProvenance.friendlyAgentName(
                argv: ["/bin/sh", "/Users/x/dev/cursor-pagination-demo/run.sh"]))
        XCTAssertNil(ProcessProvenance.friendlyAgentName(argv: ["psql", "--cursor", "q"]))
        XCTAssertEqual(ProcessProvenance.friendlyAgentName(argv: ["cursor", "chat"]), "Cursor")
        XCTAssertEqual(
            ProcessProvenance.friendlyAgentName(
                argv: ["/Applications/Cursor.app/Contents/MacOS/Cursor", "--type=utility"]),
            "Cursor")
        XCTAssertEqual(
            ProcessProvenance.friendlyAgentName(argv: ["/usr/local/bin/windsurf"]), "Windsurf")
        // Cursor's standalone CLI must keep its attribution under the
        // word-boundary rule.
        XCTAssertEqual(
            ProcessProvenance.friendlyAgentName(argv: ["cursor-agent", "fix the tests"]),
            "Cursor")
    }

    func testProvenanceCacheSweepsOrphanedEntries() {
        // Each `caffeinate -t` respawn caches one entry under a pid that is
        // never looked up again once the process exits; the sweep must reclaim
        // them instead of growing for the app's whole lifetime.
        let intro = FakeProcessIntrospector()
        let clock = MutableClock()
        let resolver = ProcessProvenanceResolver(introspector: intro, now: { clock.date })

        intro.add(300, ppid: 1, name: "caffeinate", argv: ["caffeinate", "-t", "300"])
        XCTAssertNotNil(resolver.provenance(for: 300))
        XCTAssertEqual(resolver.cachedEntryCount, 1)

        intro.graph[300] = nil  // the -t hold expired; pid never queried again
        clock.date += 120
        intro.add(301, ppid: 1, name: "caffeinate", argv: ["caffeinate", "-t", "300"])
        _ = resolver.provenance(for: 301)
        XCTAssertEqual(resolver.cachedEntryCount, 1, "the orphaned entry was swept")
    }

    func testRegistryMatchesBundlePrefixOnSegmentBoundary() {
        // Bare hasPrefix made "com.microsoft.VSCode" swallow VS Code Insiders,
        // leaving that entry unreachable and reporting the wrong bundle id.
        let insiders = OriginRegistry.classify(
            name: "x", bundleID: "com.microsoft.VSCodeInsiders")
        XCTAssertEqual(insiders?.0.name, "VS Code Insiders")
        XCTAssertEqual(insiders?.0.bundleIdentifier, "com.microsoft.VSCodeInsiders")

        // A dot-separated sub-bundle still resolves to its parent entry…
        let helper = OriginRegistry.classify(name: "x", bundleID: "com.microsoft.VSCode.helper")
        XCTAssertEqual(helper?.0.name, "VS Code")

        // …and Claude Desktop's real bundle id keeps matching via its own entry.
        XCTAssertEqual(
            OriginRegistry.classify(name: "x", bundleID: "com.anthropic.claudefordesktop")?.1,
            .agentHost)

        // Channel variants separated by "-" (Warp-Stable, Zed-Preview) still match…
        XCTAssertEqual(
            OriginRegistry.classify(name: "x", bundleID: "dev.warp.Warp-Stable")?.0.name, "Warp")
        XCTAssertEqual(
            OriginRegistry.classify(name: "x", bundleID: "dev.zed.Zed-Preview")?.0.name, "Zed")

        // …but an unrelated id sharing a bare string prefix never matches.
        XCTAssertNil(OriginRegistry.classify(name: "x", bundleID: "dev.zed.ZedPreviewFake"))
    }

    func testRegistryShellAndAgentCLI() {
        XCTAssertTrue(OriginRegistry.isShell("zsh"))
        XCTAssertTrue(OriginRegistry.isShell("-bash"))
        XCTAssertFalse(OriginRegistry.isShell("claude"))
        XCTAssertTrue(OriginRegistry.isAgentCLI("/opt/homebrew/bin/node"))
        XCTAssertFalse(OriginRegistry.isAgentCLI("Finder"))
    }

    // MARK: Pure label helpers

    func testFriendlyAgentName() {
        XCTAssertEqual(
            ProcessProvenance.friendlyAgentName(argv: ["claude", "--model", "opusplan"]),
            "Claude Code")
        XCTAssertEqual(
            ProcessProvenance.friendlyAgentName(argv: ["node", "/Users/x/.claude/local/cli.js"]),
            "Claude Code")
        XCTAssertNil(ProcessProvenance.friendlyAgentName(argv: ["node", "server.js"]))
        XCTAssertNil(ProcessProvenance.friendlyAgentName(argv: []))
    }

    func testComposeLabel() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(
            ProcessProvenance.composeLabel(
                originName: "Claude Code", cwd: home + "/dev/myrepo", ttyName: "ttys004"),
            "started by Claude Code · in ~/dev/myrepo")
        XCTAssertEqual(
            ProcessProvenance.composeLabel(originName: "Terminal", cwd: nil, ttyName: "ttys004"),
            "started by Terminal")
        XCTAssertEqual(
            ProcessProvenance.composeLabel(originName: nil, cwd: nil, ttyName: "ttys004"), "ttys004"
        )
        XCTAssertNil(ProcessProvenance.composeLabel(originName: nil, cwd: nil, ttyName: nil))
    }

    func testRelativizeHome() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(ProcessProvenance.relativizeHome(home + "/dev/x"), "~/dev/x")
        XCTAssertEqual(ProcessProvenance.relativizeHome(home), "~")
        XCTAssertEqual(ProcessProvenance.relativizeHome("/opt/thing"), "/opt/thing")
        XCTAssertNil(ProcessProvenance.relativizeHome("/"))
    }

    // MARK: The walk

    func testHolderIsGUIAppShortCircuits() {
        let intro = FakeProcessIntrospector()
        intro.add(100, ppid: 1, name: "Safari", bundleID: "com.apple.Safari", regularApp: "Safari")
        let p = resolve(100, intro)
        XCTAssertEqual(p?.originApp?.name, "Safari")
        XCTAssertEqual(p?.originKind, .guiApp)
        XCTAssertTrue(p?.parentChain.isEmpty == true)
    }

    func testCaffeinateThroughShellToTerminal() {
        let intro = FakeProcessIntrospector()
        intro.add(
            30, ppid: 20, name: "caffeinate", cwd: "/Users/me/dev/x", argv: ["caffeinate", "-i"])
        intro.add(20, ppid: 10, name: "zsh")
        intro.add(
            10, ppid: 1, name: "Terminal", bundleID: "com.apple.Terminal", regularApp: "Terminal")
        let p = resolve(30, intro)
        XCTAssertEqual(p?.originApp?.name, "Terminal")
        XCTAssertEqual(p?.originKind, .terminal)
        XCTAssertEqual(p?.parentChain.map(\.name), ["zsh", "Terminal"])
    }

    func testCaffeinateFromClaudeCodeNamedByVersion() {
        // Real-world: Claude Code's process name is its version ("2.1.183"), but
        // argv[0] is `claude`. We must identify it from the command line.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let intro = FakeProcessIntrospector()
        intro.add(
            30, ppid: 20, name: "caffeinate", cwd: home + "/dev/myrepo",
            argv: ["caffeinate", "-dimsu", "-w", "20"])
        intro.add(20, ppid: 10, name: "2.1.183", argv: ["claude", "--model", "opusplan"])
        intro.add(10, ppid: 1, name: "zsh")
        let p = resolve(30, intro)
        XCTAssertEqual(p?.originKind, .agentHost)
        XCTAssertEqual(p?.originDisplayName, "Claude Code")
        XCTAssertEqual(p?.originCommand?.first, "claude")
        XCTAssertEqual(p?.sessionLabel, "started by Claude Code · in ~/dev/myrepo")
    }

    func testReparentedToLaunchd() {
        let intro = FakeProcessIntrospector()
        intro.add(30, ppid: 1, name: "caffeinate", cwd: "/Users/me/dev/x")
        let p = resolve(30, intro)
        XCTAssertEqual(p?.originKind, .launchAgent)
        XCTAssertNil(p?.originApp)
        XCTAssertTrue(p?.parentChain.isEmpty == true)
    }

    func testCycleAndDepthTerminate() {
        let intro = FakeProcessIntrospector()
        intro.add(30, ppid: 20, name: "caffeinate")
        intro.add(20, ppid: 30, name: "weird")  // cycle back to 30
        XCTAssertNotNil(resolve(30, intro))  // must not hang

        let deep = FakeProcessIntrospector()
        for i in 2...40 { deep.add(pid_t(i), ppid: pid_t(i - 1), name: "p\(i)") }
        deep.add(41, ppid: 40, name: "caffeinate")
        XCTAssertNotNil(deep.facts(for: 41).map { _ in resolve(41, deep) })  // bounded, returns
    }

    func testGoneProcessIsNil() {
        XCTAssertNil(resolve(999, FakeProcessIntrospector()))
    }

    func testCachingResolvesOncePerTTL() {
        let intro = FakeProcessIntrospector()
        intro.add(30, ppid: 1, name: "caffeinate", cwd: "/x")
        var t = Date()
        let resolver = ProcessProvenanceResolver(introspector: intro, now: { t })
        _ = resolver.provenance(for: 30)
        _ = resolver.provenance(for: 30)
        // Two calls within TTL → same cached value; advancing past TTL re-resolves.
        t = t.addingTimeInterval(10)
        XCTAssertNotNil(resolver.provenance(for: 30))
    }

    // MARK: Off-tick async resolution & cache safety

    func testCachedProvenanceNeverIntrospectsOnCacheMiss() {
        let intro = FakeProcessIntrospector()
        intro.add(30, ppid: 1, name: "caffeinate", cwd: "/x", argv: ["caffeinate", "-i"])
        let resolver = ProcessProvenanceResolver(introspector: intro)

        XCTAssertNil(resolver.cachedProvenance(for: 30))
        XCTAssertEqual(intro.factsCallCount, 0)
        XCTAssertEqual(intro.argvCallCount, 0)
        XCTAssertEqual(intro.cwdCallCount, 0)
    }

    func testOffTickRefreshResolvesOffMainThreadAndPopulatesCache() async {
        let intro = FakeProcessIntrospector()
        intro.add(
            30, ppid: 20, name: "caffeinate", cwd: "/Users/me/dev/x", argv: ["caffeinate", "-i"])
        intro.add(20, ppid: 1, name: "2.1.183", argv: ["claude", "--model", "opusplan"])
        let clock = MutableClock()
        let resolver = ProcessProvenanceResolver(introspector: intro, now: { clock.date })

        let changed = await resolver.refresh(for: [30])
        XCTAssertTrue(changed)
        XCTAssertFalse(
            intro.factsCalledOnMainThread,
            "off-tick refresh must run ProcessIntrospecting off the main actor")

        intro.resetCounts()
        let cached = resolver.cachedProvenance(for: 30)
        XCTAssertEqual(cached?.originDisplayName, "Claude Code")
        XCTAssertEqual(intro.factsCallCount, 0, "cache hit must not call introspector")
        XCTAssertEqual(intro.argvCallCount, 0)
        XCTAssertEqual(intro.cwdCallCount, 0)
    }

    func testOffTickRefreshSteadyStateWithinTTLPerformsZeroIntrospection() async {
        let intro = FakeProcessIntrospector()
        intro.add(
            30, ppid: 1, name: "caffeinate", cwd: "/x", argv: ["caffeinate", "-i"], startTime: 100)
        let clock = MutableClock()
        let resolver = ProcessProvenanceResolver(introspector: intro, now: { clock.date })

        _ = await resolver.refresh(for: [30])
        intro.resetCounts()

        clock.date += 2
        let changed = await resolver.refresh(for: [30])
        XCTAssertFalse(changed)
        XCTAssertEqual(intro.factsCallCount, 0)
        XCTAssertEqual(intro.argvCallCount, 0)
        XCTAssertEqual(intro.cwdCallCount, 0)
    }

    func testOffTickRefreshPastTTLSameStartTimeConfirmsWithoutRewalking() async {
        let intro = FakeProcessIntrospector()
        intro.add(
            30, ppid: 20, name: "caffeinate", cwd: "/Users/me/dev/x", argv: ["caffeinate", "-i"],
            startTime: 100)
        intro.add(20, ppid: 1, name: "2.1.183", argv: ["claude"])
        let clock = MutableClock()
        let resolver = ProcessProvenanceResolver(introspector: intro, now: { clock.date })

        _ = await resolver.refresh(for: [30])
        intro.resetCounts()

        // Advance past the 5s TTL while (pid, startTime) is unchanged.
        clock.date += 6
        let changed = await resolver.refresh(for: [30])
        XCTAssertFalse(changed, "unchanged (pid, startTime) should not emit a spurious update")
        XCTAssertEqual(intro.factsCallCount, 1, "should check facts once to verify startTime")
        XCTAssertEqual(intro.argvCallCount, 0, "must not re-walk argv when startTime matches")
        XCTAssertEqual(intro.cwdCallCount, 0, "must not re-read cwd when startTime matches")
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originDisplayName, "Claude Code")
    }

    func testOffTickRefreshDetectsPIDReuseAndInvalidates() async {
        let intro = FakeProcessIntrospector()
        intro.add(
            30, ppid: 20, name: "caffeinate", cwd: "/Users/me/dev/a", argv: ["caffeinate", "-i"],
            startTime: 100)
        intro.add(20, ppid: 1, name: "2.1.183", argv: ["claude"])
        let clock = MutableClock()
        let resolver = ProcessProvenanceResolver(introspector: intro, now: { clock.date })

        _ = await resolver.refresh(for: [30])
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originDisplayName, "Claude Code")

        // PID 30 exits and is reused by a different process with a new startTime.
        intro.add(
            30, ppid: 1, name: "Safari", bundleID: "com.apple.Safari", regularApp: "Safari",
            startTime: 250)
        clock.date += 6
        let changed = await resolver.refresh(for: [30])
        XCTAssertTrue(changed)
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originApp?.name, "Safari")
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originKind, .guiApp)
    }

    func testOffTickRefreshEvictsGoneProcess() async {
        let intro = FakeProcessIntrospector()
        intro.add(30, ppid: 1, name: "caffeinate", startTime: 100)
        let clock = MutableClock()
        let resolver = ProcessProvenanceResolver(introspector: intro, now: { clock.date })

        _ = await resolver.refresh(for: [30])
        XCTAssertNotNil(resolver.cachedProvenance(for: 30))

        intro.graph[30] = nil
        clock.date += 6
        let changed = await resolver.refresh(for: [30])
        XCTAssertTrue(changed)
        XCTAssertNil(resolver.cachedProvenance(for: 30))
        XCTAssertEqual(resolver.cachedEntryCount, 0)
    }

    func testOffTickRefreshPrunesInactivePIDSoReuseWithinTTLDoesNotReturnStaleOrigin() async {
        let intro = FakeProcessIntrospector()
        intro.add(
            30, ppid: 20, name: "caffeinate", cwd: "/Users/me/dev/a", argv: ["caffeinate", "-i"],
            startTime: 100)
        intro.add(20, ppid: 1, name: "2.1.183", argv: ["claude"])
        let clock = MutableClock()
        let resolver = ProcessProvenanceResolver(introspector: intro, now: { clock.date })

        _ = await resolver.refresh(for: [30])
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originDisplayName, "Claude Code")

        // PID 30 exits and disappears from the active assertion set (well within the 5 s TTL).
        clock.date += 1
        let pruned = await resolver.refresh(for: [])
        XCTAssertTrue(pruned, "evicting an inactive PID should report a cache change")
        XCTAssertNil(resolver.cachedProvenance(for: 30))
        XCTAssertEqual(resolver.cachedEntryCount, 0)

        // Still within the original 5 s TTL, a different process reuses PID 30.
        clock.date += 1
        intro.add(
            30, ppid: 1, name: "Safari", bundleID: "com.apple.Safari", regularApp: "Safari",
            startTime: 250)
        XCTAssertNil(
            resolver.cachedProvenance(for: 30),
            "reused PID must not inherit the exited process's cached origin")

        let resolved = await resolver.refresh(for: [30])
        XCTAssertTrue(resolved)
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originApp?.name, "Safari")
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originKind, .guiApp)
    }

    func testLateCompletionAfterInactiveSampleAndPIDReuseDoesNotRestoreStaleOrigin() async throws {
        let gate = GatedIntrospector()
        gate.add(
            30, ppid: 20, name: "caffeinate", cwd: "/Users/me/dev/a", argv: ["caffeinate", "-i"],
            startTime: 100)
        gate.add(20, ppid: 1, name: "2.1.183", argv: ["claude"])
        gate.armBlockOnNextFactsCall()

        let clock = MutableClock()
        let resolver = ProcessProvenanceResolver(introspector: gate, now: { clock.date })

        resolver.scheduleRefresh(for: [30]) {}
        try await gate.waitUntilEntered()
        XCTAssertEqual(resolver.inFlightCount, 1)

        // PID 30 disappears from the active assertion set while the first walk is still in flight.
        clock.date += 1
        resolver.scheduleRefresh(for: []) {}
        XCTAssertNil(resolver.cachedProvenance(for: 30))
        XCTAssertEqual(resolver.inFlightCount, 0)

        // PID 30 is reused by Safari inside the 5 s TTL, then the stale OldApp walk finishes.
        gate.add(
            30, ppid: 1, name: "Safari", bundleID: "com.apple.Safari", regularApp: "Safari",
            startTime: 250)
        gate.releaseBlockedCall()
        await resolver.waitForPendingRefreshes()
        XCTAssertNil(
            resolver.cachedProvenance(for: 30),
            "late completion for an inactive PID must not repopulate the cache")

        // Next tick sees PID 30 again inside the original TTL and resolves Safari immediately.
        clock.date += 1
        let resolved = await resolver.refresh(for: [30])
        XCTAssertTrue(resolved)
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originApp?.name, "Safari")
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originKind, .guiApp)
    }

    func testCancelPendingRefreshesClearsInFlightAndDropsStaleScheduledCompletion() async throws {
        let gate = GatedIntrospector()
        gate.add(
            30, ppid: 20, name: "caffeinate", cwd: "/Users/me/dev/a", argv: ["caffeinate", "-i"],
            startTime: 100)
        gate.add(20, ppid: 1, name: "2.1.183", argv: ["claude"])
        gate.armBlockOnNextFactsCall()

        let resolver = ProcessProvenanceResolver(introspector: gate)

        resolver.scheduleRefresh(for: [30]) {}
        try await gate.waitUntilEntered()
        XCTAssertEqual(resolver.inFlightCount, 1)

        // Cancelling pending refreshes must clear inFlight immediately while the
        // first detached walk is still suspended.
        resolver.cancelPendingRefreshes()
        XCTAssertEqual(resolver.inFlightCount, 0)

        // Replacement scheduled refresh starts and resolves NewApp before the old walk unblocks.
        gate.add(
            30, ppid: 1, name: "Safari", bundleID: "com.apple.Safari", regularApp: "Safari",
            startTime: 250)
        resolver.scheduleRefresh(for: [30]) {}
        await resolver.waitForPendingRefreshes()
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originApp?.name, "Safari")

        // Releasing the stale first walk must not overwrite NewApp.
        gate.releaseBlockedCall()
        await resolver.waitForRetiredRefreshes()
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originApp?.name, "Safari")
        XCTAssertEqual(resolver.inFlightCount, 0)
    }

    func testCancelPendingRefreshesDropsStaleDirectRefreshAfterReplacement() async throws {
        let gate = GatedIntrospector()
        gate.add(
            30, ppid: 20, name: "caffeinate", cwd: "/Users/me/dev/a", argv: ["caffeinate", "-i"],
            startTime: 100)
        gate.add(20, ppid: 1, name: "2.1.183", argv: ["claude"])
        gate.armBlockOnNextFactsCall()

        let resolver = ProcessProvenanceResolver(introspector: gate)

        let firstTask = Task { await resolver.refresh(for: [30]) }
        try await gate.waitUntilEntered()
        XCTAssertEqual(resolver.inFlightCount, 1)

        resolver.cancelPendingRefreshes()
        XCTAssertEqual(resolver.inFlightCount, 0)

        // Replacement direct refresh runs and lands NewApp while firstTask is still blocked.
        gate.add(
            30, ppid: 1, name: "Safari", bundleID: "com.apple.Safari", regularApp: "Safari",
            startTime: 250)
        let replaced = await resolver.refresh(for: [30])
        XCTAssertTrue(replaced)
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originApp?.name, "Safari")

        // Releasing the stale direct refresh must not overwrite NewApp.
        gate.releaseBlockedCall()
        let firstChanged = await firstTask.value
        XCTAssertFalse(firstChanged)
        XCTAssertEqual(resolver.cachedProvenance(for: 30)?.originApp?.name, "Safari")
        XCTAssertEqual(resolver.inFlightCount, 0)
    }

    func testGatedIntrospectorWaitUntilEnteredTimesOutPromptlyWithoutFactsCall() async {
        let gate = GatedIntrospector()
        gate.armBlockOnNextFactsCall()

        let clock = ContinuousClock()
        let start = clock.now
        do {
            try await gate.waitUntilEntered(timeout: .milliseconds(50))
            XCTFail("Expected waitUntilEntered to throw TimeoutError when facts(for:) never runs")
        } catch is GatedIntrospector.TimeoutError {
            let elapsed = start.duration(to: clock.now)
            XCTAssertLessThan(
                elapsed, .milliseconds(500),
                "waitUntilEntered must cancel and return promptly instead of hanging on continuation"
            )
        } catch {
            XCTFail("Expected TimeoutError, got \(error)")
        }
    }

    func testGatedIntrospectorWaitUntilEnteredTimesOutPromptlyWhenFactsIsDelayed() async {
        let gate = GatedIntrospector()
        gate.add(30, ppid: 1, name: "caffeinate", startTime: 100)
        gate.armBlockOnNextFactsCall()

        let delayedFacts = Task.detached {
            try? await Task.sleep(for: .milliseconds(400))
            _ = gate.facts(for: 30)
        }

        let clock = ContinuousClock()
        let start = clock.now
        do {
            try await gate.waitUntilEntered(timeout: .milliseconds(50))
            XCTFail("Expected waitUntilEntered to throw TimeoutError before delayed facts(for:)")
        } catch is GatedIntrospector.TimeoutError {
            let elapsed = start.duration(to: clock.now)
            XCTAssertLessThan(
                elapsed, .milliseconds(300),
                "waitUntilEntered must not wait for a delayed facts(for:) call after timing out")
        } catch {
            XCTFail("Expected TimeoutError, got \(error)")
        }

        // Release and drain the delayed call so its release-gate wait does not time out.
        gate.releaseBlockedCall()
        await delayedFacts.value
    }
}

private final class GatedIntrospector: ProcessIntrospecting, @unchecked Sendable {
    struct TimeoutError: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    private let lock = NSLock()
    private let releaseGate = DispatchSemaphore(value: 0)
    private var armed = false
    private var entered = false
    private var entryWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private let inner = FakeProcessIntrospector()

    func add(
        _ pid: pid_t,
        ppid: pid_t,
        name: String,
        bundleID: String? = nil,
        cwd: String? = nil,
        argv: [String] = [],
        regularApp: String? = nil,
        startTime: TimeInterval = 100
    ) {
        lock.lock()
        inner.add(
            pid, ppid: ppid, name: name, bundleID: bundleID, regularApp: regularApp, cwd: cwd,
            argv: argv, startTime: startTime)
        lock.unlock()
    }

    func armBlockOnNextFactsCall() {
        lock.lock()
        armed = true
        entered = false
        lock.unlock()
    }

    private func waitForEntry() async throws {
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                self.lock.lock()
                if self.entered {
                    self.lock.unlock()
                    continuation.resume()
                    return
                }
                if Task.isCancelled {
                    self.lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.entryWaiters[waiterID] = continuation
                self.lock.unlock()
            }
        } onCancel: {
            let continuation: CheckedContinuation<Void, Error>? = self.lock.withLock {
                self.entryWaiters.removeValue(forKey: waiterID)
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    func waitUntilEntered(timeout: Duration = .seconds(2)) async throws {
        let alreadyEntered: Bool = lock.withLock { entered }
        if alreadyEntered { return }

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await self.waitForEntry()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw TimeoutError(
                    message: "Timed out waiting for detached provenance walk to enter facts(for:)"
                )
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    func releaseBlockedCall() {
        releaseGate.signal()
    }

    func facts(for pid: pid_t) -> ProcessFacts? {
        lock.lock()
        let result = inner.facts(for: pid)
        let shouldBlock = armed
        if shouldBlock {
            armed = false
            entered = true
            let waiters = Array(entryWaiters.values)
            entryWaiters.removeAll()
            lock.unlock()
            for waiter in waiters { waiter.resume() }
            let waitResult = releaseGate.wait(timeout: .now() + 5)
            if waitResult == .timedOut {
                XCTFail("Timed out waiting for releaseBlockedCall() in GatedIntrospector")
            }
            return result
        }
        lock.unlock()
        return result
    }

    func ttyName(forDev dev: UInt32) -> String? {
        lock.withLock { inner.ttyName(forDev: dev) }
    }

    func cwd(for pid: pid_t) -> String? {
        lock.withLock { inner.cwd(for: pid) }
    }

    func argv(for pid: pid_t) -> [String] {
        lock.withLock { inner.argv(for: pid) }
    }
}
