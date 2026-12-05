# Distribution & Notarization

Decaffeinate must run **outside** the App Store sandbox — it spawns
`/usr/bin/pmset` and reads system-wide power-assertion telemetry, neither of
which is permitted to a sandboxed App Store app. So it is distributed as:

1. **Source** you build yourself, and
2. **A notarized DMG + Homebrew cask** — the pipeline is built and ready; it
   just needs an Apple Developer ID configured as repo secrets (below).

## Building locally (no signing identity)

```sh
./Scripts/build-app.sh        # → build/Decaffeinate.app, ad-hoc signed
./Scripts/make-dmg.sh         # → build/Decaffeinate-<version>.dmg
open build/Decaffeinate.app
```

Ad-hoc signing is enough to run on the machine that built it. Another Mac will
refuse it under Gatekeeper until it's Developer-ID signed and notarized.

## Signing locally with a Developer ID

```sh
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" ./Scripts/build-app.sh
./Scripts/make-dmg.sh
xcrun notarytool submit build/Decaffeinate-*.dmg \
  --key AuthKey.p8 --key-id <KEY_ID> --issuer <ISSUER_ID> --wait
xcrun stapler staple build/Decaffeinate-*.dmg
```

The entitlements live in `Resources/Decaffeinate.entitlements` (non-sandboxed;
the hardened runtime needs no extra entitlement to spawn `pmset`).

## Automated releases (recommended)

`.github/workflows/release.yml` runs the whole chain on a `v*` tag push:
**build → Developer-ID sign → DMG → `notarytool submit --wait` → staple →
upload to the GitHub Release** (plus `SHA256SUMS.txt`). It also stamps the
version into `Info.plist` from the tag.

### One-time setup — add these repository secrets

Settings → Secrets and variables → Actions:

| Secret | What it is |
| --- | --- |
| `DEVELOPER_ID_CERT_P12` | base64 of your exported "Developer ID Application" `.p12` |
| `DEVELOPER_ID_CERT_PASSWORD` | the `.p12` export password |
| `DEVELOPER_ID_NAME` | `Developer ID Application: Your Name (TEAMID)` |
| `NOTARY_KEY_P8` | base64 of your App Store Connect API key (`.p8`) |
| `NOTARY_KEY_ID` | the API key id |
| `NOTARY_ISSUER_ID` | the API key issuer id |
| `SPARKLE_PRIVATE_KEY` | Sparkle EdDSA private key for signing `appcast.xml` (required by `release.yml` preflight) |
| `TAP_REPO_TOKEN` | *(optional)* a fine-grained PAT with `Contents: write` on `harf-promo/homebrew-tap` only — enables the automatic tap-mirror step below. Everything else in the release still works without it. |

```sh
# Export the cert from Keychain Access as cert.p12, then:
base64 -i cert.p12 | pbcopy            # → DEVELOPER_ID_CERT_P12
base64 -i AuthKey_XXXX.p8 | pbcopy     # → NOTARY_KEY_P8
```

Then cut a release: `git tag v1.1.0 && git push origin v1.1.0`.

> ⚠️ Apple's notarization service had intermittent multi-day delays in early
> 2026 — check the [system status](https://developer.apple.com/system-status/)
> if `notarytool` hangs in "In Progress".

## Homebrew cask

The tap is **live** at [`harf-promo/homebrew-tap`](https://github.com/harf-promo/homebrew-tap);
the canonical cask is mirrored in this repo at [`Casks/decaffeinate.rb`](../Casks/decaffeinate.rb).

```sh
brew tap harf-promo/tap
brew trust harf-promo/tap        # Homebrew 5+ requires trusting third-party taps once
brew install --cask decaffeinate
```

**Per-release tap mirror — now automated by `release.yml`:**
The two bumps run in this order, so nothing about `main` can stand between a
published release and `brew upgrade`. Neither downgrades a cask that is already
newer than the tag (a tag pushed for an older commit).

1. **The separate `harf-promo/homebrew-tap` repo** is bumped by the `Mirror the
   cask into the Homebrew tap` step — but only if the **`TAP_REPO_TOKEN`**
   repository secret is set (a fine-grained GitHub PAT scoped to `Contents:
   write` on `harf-promo/homebrew-tap` only). Without it, that step logs a
   warning and skips cleanly — the release still succeeds, but you must then
   bump the tap's `Casks/decaffeinate.rb` by hand (GitHub UI or API) before
   `brew upgrade --cask decaffeinate` will see the new version. The `url` line
   interpolates `#{version}` so it re-resolves automatically — only `version`
   and `sha256` ever need changing, in either repo.
2. **This repo's `Casks/decaffeinate.rb`** is bumped and committed to `main`
   automatically by the `Bump the canonical cask` step — `version` + `sha256`
   (read straight from the freshly-built DMG), no manual commit needed. The
   commit is made on top of the *current* `main`, not on the tagged commit, so it
   still lands when `main` has moved on since the tag (a Dependabot merge, say);
   a push that loses a race is retried.

> **Note:** `SUFeedURL` uses `/releases/latest/download/` which resolves to the
> latest **non-prerelease, non-draft** GitHub release. Never mark a production
> release tag as prerelease or draft — if you do, `latest` will point at the
> previous release and in-app updates will stop working until you un-mark it.
> The workflow itself creates a new release as a **draft** and publishes it
> only after the DMG, `SHA256SUMS.txt` and `appcast.xml` are all uploaded; a run
> that fails midway leaves a draft, and re-running the workflow finishes it.
> Release tags must be plain `vMAJOR.MINOR.PATCH` — the workflow rejects
> `v1.2.3-beta1`, since a suffixed tag would share a `CFBundleVersion` with the
> final build.

Submitting to **homebrew/cask core** later removes the `brew trust` step (and
requires the pinned `sha256` + notarized artifact we already produce).

## Auto-update (Sparkle) — shipped

Sparkle 2.x is wired in:
- SPM dependency in `Package.swift`; `Sparkle.framework` is embedded into the
  `.app` by `build-app.sh` (and signed inside-out for Developer ID — verified
  through notarization).
- `UpdaterController` + a "Check for Updates…" item in the menu footer.
- `Info.plist` carries `SUFeedURL`
  (`…/releases/latest/download/appcast.xml`) and `SUPublicEDKey`.
- The **EdDSA private key** is in 1Password (`Sparkle EdDSA Private Key
  (Decaffeinate)`, Harf Promotions vault) and the `SPARKLE_PRIVATE_KEY` repo
  secret. `release.yml` runs `generate_appcast` to publish a signed `appcast.xml`
  on every release. Rotate by re-running `generate_keys` and updating both the
  `SUPublicEDKey` and the secret.

Updates roll out to 1.2.0 and later (the first Sparkle-enabled build).

## Want to own distribution?

If you've shipped a notarized Mac app before, this is one of the highest-impact
places to help — open a
[discussion](https://github.com/harf-promo/decaffeinate/discussions).
