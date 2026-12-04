import Foundation

/// Seams for ``AppState``'s system dependencies, so the decision loop can be
/// driven by fakes in tests. Each protocol is satisfied by the real engine in
/// production (via the defaults on `AppState.init`) — zero behaviour change —
/// and by a fake in `AppStateTests`.
///
/// All are `@MainActor` because `AppState` and the stateful engines
/// (`CaffeineEngine`, `Notifier`) live on the main actor.

@MainActor
protocol PowerAssertionScanning {
    func scan() -> [PowerAssertion]
}

@MainActor
protocol IdleReading {
    func secondsSinceLastInput() -> TimeInterval
}

@MainActor
protocol PowerReading {
    func snapshot() -> PowerSnapshot
}

@MainActor
protocol SystemSleeping {
    @discardableResult
    func sleepNow() -> Result<Void, SleepController.SleepError>
    @discardableResult
    func displayOffNow() -> Result<Void, SleepController.SleepError>
}

@MainActor
protocol KeepAwakeControlling {
    var isActive: Bool { get }
    func update(keepSystemAwake: Bool, keepDisplayAwake: Bool, reason: String)
    func releaseAll()
}

/// A notifier-agnostic view of whether the user can currently receive
/// notifications — the seam `AppState` reads instead of a raw
/// `UNAuthorizationStatus`, so tests can drive it without UserNotifications.
enum NotificationAuthorization: Equatable, Sendable {
    /// Not yet checked (or unbundled/headless — notifications never apply).
    case unknown
    case authorized
    /// Denied, or later revoked in System Settings — the firewall's
    /// notifications are silently dead until the user re-enables them there.
    case denied
}

@MainActor
protocol BlockerNotifying {
    func requestAuthorizationIfNeeded()
    /// `reason` must be a non-identifying, classified label (e.g. "Playing
    /// media"), never raw app-supplied assertion text — notifications surface on
    /// the lock screen. `holderKey` (the same firewall key `AppState.key(_:)`
    /// computes) rides in `userInfo` — never shown, just enough to resolve the
    /// "Always Allow" / "Sleep Anyway" notification actions back to a live
    /// assertion later.
    func notifyNewBlocker(appName: String, reason: String, holderKey: String)
    /// A single digest notification for a burst of ≥2 new blockers surfacing in
    /// the same tick, so the user gets one notification, not a one-per-app drip.
    /// `sample` names the first blocker for a concrete lead-in.
    func notifyNewBlockers(count: Int, sample: String)
    /// Posted when a confirmed forced sleep actually happens.
    func notifyForcedSleep(reason: String)
    /// Posted when a **user-initiated** Sleep Now was issued and the Mac did not
    /// sleep. The only reliable channel for it: pressing Sleep Now usually closes
    /// the popover, so an error rendered inside the popover is invisible exactly
    /// when it matters. `message` already names the holder.
    func notifySleepFailed(message: String)
    /// Posted when a watched build/agent finishes and the Mac is sleeping now.
    func notifyAgentFinished(label: String)
    /// Posted once when uptime crosses into the overdue/urgent band.
    func notifyRestartOverdue(uptimeLabel: String)
    /// Re-check the live OS notification-permission status on demand (menu-open,
    /// Settings-open) — unlike `requestAuthorizationIfNeeded()`, which only ever
    /// asks once per process launch, this notices a denial or a later revoke in
    /// System Settings. The completion always runs on the main actor.
    func refreshAuthorizationStatus(
        _ completion: @escaping @MainActor (NotificationAuthorization) -> Void)
}

/// The seam a notification action ("Always Allow" / "Sleep Anyway") needs to
/// turn a tap back into a policy change — implemented by `AppState`. Kept
/// separate from `BlockerNotifying` (which flows the other way, AppState →
/// Notifier) so `Notifier` never needs a concrete `AppState` reference, just
/// this narrow callback surface.
@MainActor
protocol NotifierActionHandling: AnyObject {
    /// Resolve a firewall key back to a currently-live matching assertion, or
    /// nil if it's no longer holding (the notification arrived, but the app
    /// already quit/settled by the time the user tapped it).
    func resolveAssertion(forFirewallKey key: String) -> PowerAssertion?
    func setPolicy(_ policy: RulePolicy, for assertion: PowerAssertion)
}

@MainActor
protocol ProcessSampling {
    /// Sample the watched process subtree right now. Returns an empty sample
    /// (`pids` empty) when no matching process is running.
    func sample(_ target: WatchTarget, now: Date) -> ProcessSample
}

@MainActor
protocol SubtreeCPUSampling {
    /// Sample each pid-rooted subtree against ONE machine snapshot, folding each
    /// holder's cumulative CPU monotonically. A non-running root returns an empty
    /// sample. Used for stale-holder CPU evidence.
    func sampleSubtrees(_ roots: Set<pid_t>, now: Date) -> [pid_t: ProcessSample]
}

@MainActor
protocol SystemStateReading {
    /// The kernel boot time, or nil if it can't be read. Uptime = now − bootTime.
    func bootTime() -> Date?
}

@MainActor
protocol ProcessProvenanceResolving {
    /// Resolve where a holder pid came from (terminal / agent / project).
    /// Synchronous resolve-and-cache (used by CLI / on-demand callers). Nil
    /// when the process is gone or nothing could be read (never throws, never
    /// traps).
    func provenance(for pid: pid_t) -> ProcessProvenance?

    /// Non-blocking cache lookup for the 1 Hz tick and SwiftUI views. Must
    /// never perform `libproc` / `sysctl` calls on the calling actor.
    func cachedProvenance(for pid: pid_t) -> ProcessProvenance?

    /// Schedule off-actor provenance resolution for the given active PIDs.
    /// Invokes `onUpdate` on the main actor when cached entries are added,
    /// replaced (e.g. PID reuse), or evicted (process exited).
    func scheduleRefresh(for pids: Set<pid_t>, onUpdate: @escaping @MainActor () -> Void)

    /// Cancel any in-flight off-actor refreshes (called on app shutdown).
    func cancelPendingRefreshes()
}

extension ProcessProvenanceResolving {
    func cachedProvenance(for pid: pid_t) -> ProcessProvenance? {
        provenance(for: pid)
    }

    func scheduleRefresh(for pids: Set<pid_t>, onUpdate: @escaping @MainActor () -> Void) {}

    func cancelPendingRefreshes() {}
}

// MARK: - Phase B spike (docs/PHASE-B-SPIKE.md) — not wired into the app

/// The seam a lid-closed session coordinator would call against the
/// privileged Phase B helper's XPC surface (`DecaffeinateLidHelper` — a
/// separate, unintegrated SwiftPM target this app does not depend on; see
/// that target's own doc comments and `docs/PHASE-B-SPIKE.md`).
/// `LidHelperClient` (`Core/LidHelperClient.swift`) is the real, XPC-calling
/// implementation and satisfies this protocol so the seam compiles — but
/// deliberately: **nothing in `AppState.swift` or any View holds a reference
/// to this protocol or to `LidHelperClient`.** It exists, compiles, and is
/// exercised in tests only via a fake; it is not part of the shipped app's
/// engine roster below.
@MainActor
protocol LidClosedControlling {
    func acquireLease(ttlSeconds: Int) async -> LidHelperReply
    func renewLease(ttlSeconds: Int) async -> LidHelperReply
    func releaseLease() async -> LidHelperReply
    func currentState() async -> LidHelperReply
    func helperVersion() async -> String?
}

// MARK: - Real engines conform

extension TelemetryEngine: PowerAssertionScanning {}
extension IdleMonitor: IdleReading {}
extension PowerSourceReader: PowerReading {}
extension SleepController: SystemSleeping {}
extension CaffeineEngine: KeepAwakeControlling {}
extension Notifier: BlockerNotifying {}
extension ProcessWatcher: ProcessSampling {}
extension SubtreeSampler: SubtreeCPUSampling {}
extension ProcessProvenanceResolver: ProcessProvenanceResolving {}
