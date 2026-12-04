import SwiftUI

/// A small info chip, e.g. "🔋 82%" or "Idle 4m" — a stamped Harf tag: sharp 4px
/// corner, hairline border in the tint, no fill.
struct Chip: View {
    var systemImage: String?
    var text: String
    var tint: Color = .ink3

    var body: some View {
        HStack(spacing: Space.s1) {
            if let systemImage {
                Image(systemName: systemImage)
                    .imageScale(.small)
            }
            Text(text)
        }
        .scaledFont(12, relativeTo: .caption2)
        .foregroundStyle(tint)
        .padding(.horizontal, Space.s2)
        .padding(.vertical, Space.micro)
        .overlay(
            RoundedRectangle(cornerRadius: Radius.soft)
                .stroke(tint.opacity(0.35), lineWidth: 1))
    }
}

/// A destructive text button that asks for confirmation before running — the
/// app's one guard against a stray click wiping rules or history for good.
struct ConfirmableDestructiveButton: View {
    let title: String
    /// The dialog's confirm-button label (e.g. "Clear all rules").
    let confirmLabel: String
    /// The one-line "this can't be undone" message.
    let message: String
    let action: () -> Void

    @State private var showConfirm = false

    var body: some View {
        Button(title, role: .destructive) { showConfirm = true }
            .confirmationDialog(message, isPresented: $showConfirm, titleVisibility: .visible) {
                Button(confirmLabel, role: .destructive, action: action)
                Button(L10n.localized("Cancel"), role: .cancel) {}
            }
    }
}

/// A reusable "Allow for…" submenu offering the standard duration presets.
/// Used by both the firewall prompt and the per-app row menu.
struct AllowForMenu: View {
    let title: String
    let assertion: PowerAssertion
    @EnvironmentObject var appState: AppState

    var body: some View {
        Menu(title) {
            ForEach(AllowDuration.allCases, id: \.self) { duration in
                Button(duration.label) {
                    appState.setPolicy(.allowUntil(duration.expiry(from: Date())), for: assertion)
                }
            }
        }
    }
}

/// The expandable per-assertion detail: the full "why + as much detail as
/// macOS exposes" — reason, resources, real owner, how long held, auto-release,
/// type, bundle path, and the raw system reason. All copyable.
struct AssertionDetailView: View {
    let assertion: PowerAssertion
    @EnvironmentObject var appState: AppState
    @State private var showTechnical = false

    var body: some View {
        let reason = assertion.reason
        let provenance = appState.provenance(for: assertion.pid)
        VStack(alignment: .leading, spacing: Space.s2) {
            if !reason.resourceLabels.isEmpty {
                HStack(spacing: Space.s2) {
                    ForEach(reason.resourceLabels, id: \.self) { label in
                        Chip(systemImage: resourceIcon(label), text: label, tint: .info)
                    }
                }
            }
            // ── The human answer: what, who, where, how long, and when it ends ──
            row(L10n.localized("Why"), appState.displayReason(for: assertion))

            let devices = appState.audioDevices(for: assertion)
            if !devices.isEmpty { row(L10n.localized("Device"), devices.joined(separator: ", ")) }

            if let p = provenance {
                if let started = p.originDisplayName { row(L10n.localized("Started by"), started) }
                if let folder = p.cwd.flatMap(ProcessProvenance.relativizeHome) {
                    row(L10n.localized("Folder"), folder)
                }
                if let tty = p.ttyName { row(L10n.localized("Terminal"), tty) }
            }
            // Held duration anchored to the session's first sighting, so an agent's
            // `caffeinate -t` respawn doesn't reset it.
            if let secs = appState.sessionHeldSeconds(for: assertion) {
                row(L10n.localized("Held for"), Format.duration(secs))
            }
            if let anchor = appState.sessionAnchor(for: assertion) {
                row(
                    L10n.localized("Holding since"),
                    anchor.formatted(date: .abbreviated, time: .shortened))
            } else if let created = assertion.createdAt {
                row(
                    L10n.localized("Holding since"),
                    created.formatted(date: .abbreviated, time: .shortened))
            }
            row(L10n.localized("Ends"), appState.holdLifetime(for: assertion).detailLabel)
            if let secs = reason.autoReleaseSeconds {
                row(L10n.localized("Auto-releases"), L10n.localized("in %lds", secs))
            }

            // ── The raw plumbing (type, assertion name, PID, …) — hidden by default ──
            technicalToggle
            if showTechnical { technicalRows(provenance: provenance) }
        }
        .scaledFont(12, relativeTo: .caption)
        // Align under the row text, indented past the icon.
        .padding(.leading, Space.s3 + Metrics.rowIcon + Space.s2)
        .padding(.trailing, Space.s3)
        .padding(.vertical, Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.paper2)
    }

    private var technicalToggle: some View {
        Button {
            showTechnical.toggle()
        } label: {
            HStack(spacing: Space.s1) {
                Image(systemName: showTechnical ? "chevron.down" : "chevron.right")
                    .scaledFont(10, weight: .semibold, relativeTo: .caption2)
                Text(L10n.localized("Technical details"))
            }
            .scaledFont(12, relativeTo: .caption)
            .foregroundStyle(Color.ink3)
        }
        .buttonStyle(.plain)
        .padding(.top, Space.s1)
        .accessibilityLabel(
            showTechnical
                ? L10n.localized("Hide technical details")
                : L10n.localized("Show technical details"))
    }

    private func technicalRows(provenance: ProcessProvenance?) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Group {
                row(L10n.localized("Held by"), assertion.processName)
                if let owner = assertion.realOwner {
                    row(
                        L10n.localized("Real app"),
                        owner.bundleIdentifier.map { "\(owner.name) (\($0))" } ?? owner.name)
                }
                if assertion.viaRunningboard {
                    row(
                        L10n.localized("Routed via"),
                        L10n.localized("runningboardd (background app)"))
                }
                if appState.isAgentSession(assertion), let created = assertion.createdAt {
                    row(
                        L10n.localized("This process"),
                        L10n.localized(
                            "started %@", created.formatted(date: .omitted, time: .shortened)))
                }
                if let p = provenance, !p.holderArgv.isEmpty {
                    row(L10n.localized("Command"), p.holderArgv.joined(separator: " "))
                }
            }
            Group {
                if let path = assertion.bundlePath { row(L10n.localized("Where"), path) }
                row(L10n.localized("Type"), assertion.assertionType)
                if let details = assertion.details, !details.isEmpty {
                    row(L10n.localized("App context"), details)
                }
                if let raw = assertion.humanReadableReason, !raw.isEmpty {
                    row(L10n.localized("System reason"), raw)
                }
                row(L10n.localized("Assertion"), assertion.name)
                row(L10n.localized("PID"), "\(assertion.pid)")
            }
        }
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Text(key)
                .foregroundStyle(Color.ink4)
                .frame(width: 84, alignment: .leading)
            Text(value)
                .foregroundStyle(Color.ink1)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func resourceIcon(_ label: String) -> String {
        switch label {
        case "Microphone": return "mic.fill"
        case "Speaker": return "speaker.wave.2.fill"
        case "Network": return "antenna.radiowaves.left.and.right"
        default: return "cpu"
        }
    }
}
