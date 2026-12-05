import AppKit
import Darwin
import Foundation

/// The per-pid facts the provenance walk needs, behind a seam so the walk is
/// testable without syscalls.
struct ProcessFacts: Sendable {
    let pid: pid_t
    let ppid: pid_t
    let name: String
    let bundleID: String?
    let ttyDev: UInt32
    let startTime: TimeInterval
    let isRegularApp: Bool
    let regularAppName: String?
    let regularAppBundleID: String?
}

/// Reads raw per-pid facts. The live implementation uses public `libproc` /
/// `sysctl` (no root, no private SPI) and is safe to call off the main actor;
/// tests inject a fake process graph.
protocol ProcessIntrospecting: Sendable {
    /// Returns nil when the pid is gone or its basic info can't be read.
    func facts(for pid: pid_t) -> ProcessFacts?
    func ttyName(forDev dev: UInt32) -> String?
    func cwd(for pid: pid_t) -> String?
    func argv(for pid: pid_t) -> [String]
}

/// Resolves where a sleep-holder came from — the window / terminal / agent /
/// project behind a `caffeinate` (or any) hold. Walks the parent chain with
/// public APIs only, cached by pid + start time with a short TTL.
///
/// The 1 Hz `AppState.tick()` never runs `libproc` / `sysctl` synchronously:
/// it reads only pre-resolved snapshots via `cachedProvenance(for:)` and
/// schedules off-actor refreshes via `scheduleRefresh(for:onUpdate:)`. Direct
/// synchronous `provenance(for:)` remains available for the CLI (`--provenance`,
/// `--sleep-if-idle`).
@MainActor
final class ProcessProvenanceResolver {
    private let introspector: any ProcessIntrospecting
    private let now: () -> Date
    private let maxDepth = 12
    private let ttl: TimeInterval = 5

    private struct CacheEntry {
        let value: ProcessProvenance
        let at: Date
        let startTime: TimeInterval
    }

    private enum RefreshOutcome: Sendable {
        case gone
        case unchanged(startTime: TimeInterval)
        case resolved(ProcessProvenance, startTime: TimeInterval)
    }

    private var cache: [pid_t: CacheEntry] = [:]
    /// PIDs currently being resolved off-actor, keyed to the refresh token that
    /// started them so duplicate concurrent walks are suppressed while
    /// `cancelPendingRefreshes()` can clear `inFlight` immediately without a
    /// stale task later removing a newer refresh's entry.
    private var inFlight: [pid_t: UUID] = [:]
    /// Active background refresh tasks, cancelled on `cancelPendingRefreshes()`.
    private var refreshTasks: [UUID: Task<Void, Never>] = [:]
    /// Cancelled background refresh tasks whose detached walks have not yet retired.
    private var retiringTasks: [UUID: Task<Void, Never>] = [:]
    /// Entries are only evicted on re-lookup of the same pid — but a vanished
    /// holder (e.g. each `caffeinate -t` respawn of a long agent session) is
    /// never looked up again, so orphans would accumulate for the app's whole
    /// lifetime without this periodic sweep.
    private var lastSweep = Date.distantPast
    private let sweepInterval: TimeInterval = 60

    /// Test hook: number of cached entries currently held.
    var cachedEntryCount: Int { cache.count }

    /// Test hook: number of PIDs currently being resolved off-actor.
    var inFlightCount: Int { inFlight.count }

    init(
        introspector: any ProcessIntrospecting = LiveProcessIntrospector(),
        now: @escaping () -> Date = { Date() }
    ) {
        self.introspector = introspector
        self.now = now
    }

    /// Resolve (and cache) the provenance for a holder pid synchronously. Nil
    /// if the process is gone or nothing readable. Cache key is pid+startTime
    /// (defeats PID reuse). Used by CLI commands and direct unit tests.
    func provenance(for pid: pid_t) -> ProcessProvenance? {
        sweepIfDue()
        guard let holder = introspector.facts(for: pid) else {
            cache[pid] = nil
            return nil
        }
        if let entry = cache[pid], entry.startTime == holder.startTime,
            now().timeIntervalSince(entry.at) < ttl
        {
            return entry.value
        }
        let resolved = Self.resolve(holder: holder, using: introspector, maxDepth: maxDepth)
        cache[pid] = CacheEntry(value: resolved, at: now(), startTime: holder.startTime)
        return resolved
    }

    /// Non-blocking cache lookup for `AppState.tick()` and SwiftUI view rendering.
    /// Never calls `ProcessIntrospecting` or any `libproc` / `sysctl` API.
    func cachedProvenance(for pid: pid_t) -> ProcessProvenance? {
        cache[pid]?.value
    }

    /// Schedule off-actor provenance resolution for any active PIDs that are
    /// uncached or past `ttl` (and not already in flight). Prunes cached entries
    /// for PIDs no longer in `pids` so an exited-and-reused PID cannot inherit a
    /// stale origin across the TTL window. Calls `onUpdate` on the main actor if
    /// any cached entry is added, replaced, or evicted.
    func scheduleRefresh(for pids: Set<pid_t>, onUpdate: @escaping @MainActor () -> Void) {
        sweepIfDue()
        let pruned = pruneInactive(retaining: pids)
        let due = collectDue(for: pids)
        guard !due.isEmpty else {
            if pruned { onUpdate() }
            return
        }
        let token = UUID()
        for item in due { inFlight[item.pid] = token }
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.refreshTasks.removeValue(forKey: token)
                self.retiringTasks.removeValue(forKey: token)
            }
            let changed = await self.runRefresh(due: due, token: token)
            if (pruned || changed), !Task.isCancelled {
                onUpdate()
            }
        }
        refreshTasks[token] = task
    }

    /// Off-actor refresh for the given active PIDs. Prunes inactive cached PIDs,
    /// runs all `ProcessIntrospecting` calls in a detached utility task, and
    /// merges results back onto the main actor. Returns `true` if the cache changed.
    @discardableResult
    func refresh(for pids: Set<pid_t>) async -> Bool {
        sweepIfDue()
        let pruned = pruneInactive(retaining: pids)
        let due = collectDue(for: pids)
        guard !due.isEmpty else { return pruned }
        let token = UUID()
        for item in due { inFlight[item.pid] = token }
        let changed = await runRefresh(due: due, token: token)
        return pruned || changed
    }

    func cancelPendingRefreshes() {
        for (token, task) in refreshTasks {
            task.cancel()
            retiringTasks[token] = task
        }
        refreshTasks.removeAll()
        inFlight.removeAll()
    }

    /// Test hook: deterministically await all currently scheduled off-tick refreshes.
    func waitForPendingRefreshes() async {
        while !refreshTasks.isEmpty {
            let tasks = Array(refreshTasks.values)
            for task in tasks {
                await task.value
            }
        }
    }

    /// Test hook: deterministically await all cancelled off-tick refreshes until
    /// their detached walks and main-actor cleanup have fully retired.
    func waitForRetiredRefreshes() async {
        while !retiringTasks.isEmpty {
            let tasks = Array(retiringTasks.values)
            for task in tasks {
                await task.value
            }
        }
    }

    private func pruneInactive(retaining activePIDs: Set<pid_t>) -> Bool {
        let before = cache.count
        cache = cache.filter { activePIDs.contains($0.key) }
        inFlight = inFlight.filter { activePIDs.contains($0.key) }
        return cache.count != before
    }

    private func collectDue(for pids: Set<pid_t>) -> [(pid: pid_t, cachedStartTime: TimeInterval?)]
    {
        let t = now()
        var due: [(pid: pid_t, cachedStartTime: TimeInterval?)] = []
        for pid in pids {
            guard inFlight[pid] == nil else { continue }
            if let entry = cache[pid] {
                if t.timeIntervalSince(entry.at) >= ttl {
                    due.append((pid, entry.startTime))
                }
            } else {
                due.append((pid, nil))
            }
        }
        return due
    }

    private func runRefresh(
        due: [(pid: pid_t, cachedStartTime: TimeInterval?)],
        token: UUID
    ) async -> Bool {
        defer {
            for item in due where inFlight[item.pid] == token {
                inFlight.removeValue(forKey: item.pid)
            }
        }
        let introspector = self.introspector
        let maxDepth = self.maxDepth

        let results: [(pid: pid_t, outcome: RefreshOutcome)] = await Task.detached(
            priority: .utility
        ) {
            due.map { item in
                guard let holder = introspector.facts(for: item.pid) else {
                    return (item.pid, .gone)
                }
                if let cachedStart = item.cachedStartTime, cachedStart == holder.startTime {
                    return (item.pid, .unchanged(startTime: holder.startTime))
                }
                let resolved = Self.resolve(
                    holder: holder, using: introspector, maxDepth: maxDepth)
                return (item.pid, .resolved(resolved, startTime: holder.startTime))
            }
        }.value

        guard !Task.isCancelled else { return false }

        let completedAt = now()
        var changed = false
        for (pid, outcome) in results {
            // Drop stale completions whose PID left the active set or whose
            // refresh token was superseded/cancelled while the detached walk ran.
            guard inFlight[pid] == token else { continue }
            switch outcome {
            case .gone:
                if cache.removeValue(forKey: pid) != nil {
                    changed = true
                }
            case .unchanged(let startTime):
                if let existing = cache[pid], existing.startTime == startTime {
                    cache[pid] = CacheEntry(
                        value: existing.value, at: completedAt, startTime: startTime)
                }
            case .resolved(let value, let startTime):
                let previous = cache[pid]?.value
                cache[pid] = CacheEntry(value: value, at: completedAt, startTime: startTime)
                if previous != value {
                    changed = true
                }
            }
        }
        return changed
    }

    /// Drop entries that have sat unrefreshed well past the TTL (any live row
    /// re-resolves within `ttl`, so a stale entry belongs to a gone process).
    private func sweepIfDue() {
        let t = now()
        guard t.timeIntervalSince(lastSweep) >= sweepInterval else { return }
        lastSweep = t
        cache = cache.filter { t.timeIntervalSince($0.value.at) < sweepInterval }
    }

    nonisolated private static func resolve(
        holder: ProcessFacts,
        using introspector: any ProcessIntrospecting,
        maxDepth: Int
    ) -> ProcessProvenance {
        let holderArgv = introspector.argv(for: holder.pid)
        let ttyName = introspector.ttyName(forDev: holder.ttyDev)
        let cwd = introspector.cwd(for: holder.pid)

        var originApp: AssertionOwner?
        var originKind: OriginKind = .unknown
        var parentChain: [ProcessLink] = []
        var originCommand: [String]?

        if holder.isRegularApp, let name = holder.regularAppName {
            // The holder is itself a regular GUI app — no walk needed.
            originApp = AssertionOwner(name: name, bundleIdentifier: holder.regularAppBundleID)
            originKind = .guiApp
        } else {
            var cur = holder.ppid
            var seen: Set<pid_t> = [holder.pid]
            var depth = 0
            walk: while cur > 1, depth < maxDepth {
                if seen.contains(cur) { break }  // cycle guard
                seen.insert(cur)
                guard let parent = introspector.facts(for: cur) else { break }
                parentChain.append(ProcessLink(pid: cur, name: parent.name))

                // A recognized terminal / editor / agent host stops the walk.
                if let (owner, kind) = OriginRegistry.classify(
                    name: parent.name, bundleID: parent.bundleID)
                {
                    if parent.isRegularApp, let regName = parent.regularAppName {
                        originApp = AssertionOwner(
                            name: regName, bundleIdentifier: parent.regularAppBundleID)
                    } else {
                        originApp = owner
                    }
                    originKind = kind
                    break walk
                }

                // A plain regular GUI app ancestor is the origin.
                if parent.isRegularApp, let regName = parent.regularAppName {
                    originApp = AssertionOwner(
                        name: regName, bundleIdentifier: parent.regularAppBundleID)
                    originKind = .guiApp
                    break walk
                }

                // Otherwise capture the nearest non-shell ancestor's command line.
                // This is how we identify an agent (e.g. Claude Code) whose process
                // name is a version string but whose argv[0] is `claude`.
                if originCommand == nil, !OriginRegistry.isShell(parent.name) {
                    let a = introspector.argv(for: cur)
                    if !a.isEmpty { originCommand = a }
                }

                cur = parent.ppid
                depth += 1
            }
            if originApp == nil, cur <= 1 {
                // Reparented to launchd — the spawning terminal already exited.
                originKind = .launchAgent
            }
            // No GUI ancestor, but the command line names a known agent.
            if originApp == nil,
                ProcessProvenance.friendlyAgentName(argv: originCommand ?? []) != nil
            {
                originKind = .agentHost
            }
        }

        let originName =
            originApp?.name
            ?? ProcessProvenance.friendlyAgentName(argv: originCommand ?? holderArgv)
        let label = ProcessProvenance.composeLabel(
            originName: originName, cwd: cwd, ttyName: ttyName)

        return ProcessProvenance(
            holderPid: holder.pid,
            holderName: holder.name,
            holderArgv: holderArgv,
            parentChain: parentChain,
            originApp: originApp,
            originKind: originKind,
            ttyName: ttyName,
            cwd: cwd,
            originCommand: originCommand,
            sessionLabel: label)
    }
}

/// Live `libproc` / `sysctl` reader. Every call degrades to nil/[] on any
/// non-success return — never traps, never force-unwraps. Stateless and safe to
/// invoke off the main actor.
final class LiveProcessIntrospector: ProcessIntrospecting {
    func facts(for pid: pid_t) -> ProcessFacts? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let start =
            TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
        let reg = runningRegularApp(forPID: pid)
        return ProcessFacts(
            pid: pid,
            ppid: pid_t(info.pbi_ppid),
            name: processName(forPID: pid),
            bundleID: bundleIdentifier(forPID: pid),
            ttyDev: info.e_tdev,
            startTime: start,
            isRegularApp: reg != nil,
            regularAppName: reg?.name,
            regularAppBundleID: reg?.bundleID)
    }

    func ttyName(forDev dev: UInt32) -> String? {
        guard dev != 0, dev != UInt32.max else { return nil }
        var buffer = [CChar](repeating: 0, count: 64)
        guard
            devname_r(
                dev_t(Int32(bitPattern: dev)), mode_t(S_IFCHR), &buffer, Int32(buffer.count)) != nil
        else { return nil }
        let name = buffer.withUnsafeBytes { raw -> String in
            let bytes = raw.bindMemory(to: UInt8.self)
            let len = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[..<len], as: UTF8.self)
        }
        return name.isEmpty ? nil : name
    }

    func cwd(for pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw -> String in
            let bytes = raw.bindMemory(to: UInt8.self)
            let len = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[..<len], as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    func argv(for pid: pid_t) -> [String] {
        var argmax: Int32 = 0
        var sizeMax = MemoryLayout<Int32>.size
        var mibMax: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&mibMax, 2, &argmax, &sizeMax, nil, 0) == 0, argmax > 0 else { return [] }

        var buffer = [CChar](repeating: 0, count: Int(argmax))
        var length = Int(argmax)
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0,
            length > MemoryLayout<Int32>.size
        else { return [] }

        var argc: Int32 = 0
        withUnsafeMutableBytes(of: &argc) {
            $0.copyBytes(from: buffer.prefix(4).withUnsafeBytes { $0 })
        }
        guard argc > 0 else { return [] }

        return buffer.withUnsafeBufferPointer { ptr -> [String] in
            guard let base = ptr.baseAddress else { return [] }
            let end = base + length
            var cur = base + MemoryLayout<Int32>.size

            // Skip exec_path, then its trailing NUL padding.
            while cur < end, cur.pointee != 0 { cur += 1 }
            while cur < end, cur.pointee == 0 { cur += 1 }

            var args: [String] = []
            var i: Int32 = 0
            while i < argc, cur < end {
                let start = cur
                while cur < end, cur.pointee != 0 { cur += 1 }
                let count = start.distance(to: cur)
                if count > 0 {
                    let token = start.withMemoryRebound(to: UInt8.self, capacity: count) {
                        String(
                            decoding: UnsafeBufferPointer(start: $0, count: count), as: UTF8.self)
                    }
                    // argv is attacker-controlled free text — sanitize before it
                    // can reach the UI / --scan. The env block is never read.
                    args.append(ReasonEngine.sanitize(token, maxLength: 256))
                }
                if cur < end { cur += 1 }  // step over the NUL
                i += 1
            }
            return args
        }
    }
}
