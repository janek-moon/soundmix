# SoundMix MVP Design

Status: approved for implementation on 2026-07-10

## 1. Purpose

SoundMix is a macOS menu-bar application that lets a user attenuate or mute each audio-producing application independently. The MVP proves that this can be done with Apple's Core Audio process taps without installing a virtual audio driver, requesting administrator privileges, or requiring a reboot.

The initial distribution is an ad-hoc-signed app delivered through a private Homebrew Cask tap. Developer ID signing and Apple notarization are later distribution hardening steps; Homebrew installation does not replace either mechanism.

## 2. Product Scope

### Goals

- Show regular applications that currently own a Core Audio output client.
- Group helper processes under their parent application's bundle identifier.
- Provide a `0...100%` volume control and mute toggle for each application.
- Leave an application on the native audio path until its volume first differs from 100%.
- Preserve a configured application's volume and mute state by bundle identifier across app restarts and SoundMix relaunches.
- Recover safely when an application exits, the default output device changes, the Mac wakes from sleep, or audio-capture permission is unavailable.
- Build a standalone `SoundMix.app`, a release archive, and a Homebrew Cask definition without third-party build dependencies.

### Non-goals

- Volume boost above 100%.
- Equalization, Audio Unit effects, or per-app output-device routing.
- Per-browser-tab controls.
- AirPlay or multi-output-device orchestration.
- Automatic in-app updates.
- Mac App Store distribution.
- Developer ID signing and notarization in the first release.

## 3. Platform and Distribution Boundary

- MVP runtime target: macOS 14.4 or later.
- Implementation language and UI: Swift 6 and SwiftUI/AppKit.
- Build system: Swift Package Manager plus repository-owned packaging scripts.
- Bundle identifier: `dev.eunho.soundmix`.
- App mode: menu-bar-only (`LSUIElement`).
- Required privacy declaration: `NSAudioCaptureUsageDescription`.
- Release artifact: versioned ZIP containing `SoundMix.app`.
- Install surface: a private Homebrew Cask tap that copies the app into `/Applications`.

Apple's process-tap API is available from macOS 14.2, but this MVP claims 14.4+ only. Supporting 14.2 and 14.3 is deferred until the full capture, device-switch, and wake-recovery test matrix passes on those releases.

## 4. User Experience

1. SoundMix launches as a menu-bar icon and does not open a Dock window.
2. Opening the panel shows applications with an active Core Audio client, including whether each is currently producing output.
3. Each row contains the app icon, app name, current percentage, slider, and mute toggle.
4. At 100% and never previously adjusted, the app remains on its native output path.
5. The first non-neutral adjustment creates a tap session and triggers the system-audio-recording permission prompt when needed.
6. If permission is denied, SoundMix leaves the source untouched and displays a link to Privacy & Security settings.
7. Once a session exists, later changes, including returning to 100%, update gain in place so repeated path switching does not create audible transients.
8. Quitting SoundMix tears down every tap synchronously so all source audio returns to its normal path.

## 5. Architecture

```text
Core Audio process list
        |
        v
AppAudioMonitor -----> MixerModel -----> SwiftUI menu panel
                              |
                              v
                         VolumeEngine
                              |
              +---------------+---------------+
              | one session per bundle ID     |
              v                               v
     private process tap              current output device
              |                               ^
              v                               |
     private aggregate device -> ring buffer -> HAL output unit
                                      |
                                      v
                              gain / mute ramp
```

### `AppAudioMonitor`

- Reads `kAudioHardwarePropertyProcessObjectList`.
- Resolves Core Audio process objects to bundle identifiers.
- Joins helper bundle identifiers to the owning regular application.
- Excludes SoundMix itself to prevent feedback.
- Uses property listeners for process-list changes and a bounded poll for play/stop changes.

### `MixerModel`

- Owns presentation state and provides UI bindings.
- Keeps volume and mute settings keyed by bundle identifier.
- Persists settings through a small storage abstraction backed by `UserDefaults`.
- Folds mute into an effective gain of zero before calling the engine.

### `VolumeEngine`

- Creates a session only when effective gain first differs from `1.0`.
- Creates one logical session for all Core Audio process objects belonging to a bundle identifier.
- Reconciles sessions against live applications and removes orphaned sessions.
- Rebuilds active sessions after output-device changes and wake events.
- Destroys every tap during normal termination and on unrecoverable engine errors.

### Tap session

- Creates a private `CATapDescription` configured to capture and mute the selected source processes.
- Exposes the tap through a private aggregate device and an IOProc reader.
- Writes captured PCM into a preallocated single-producer/single-consumer ring buffer.
- Uses an independent HAL output unit to render to the current default output device.
- Applies bounded gain with a short ramp to avoid zipper noise.
- Performs no blocking I/O, heap allocation, UI work, or logging in real-time callbacks.

## 6. Audio Data and State Flow

1. The monitor publishes the current app list to the model.
2. The model restores stored state for newly observed bundle identifiers.
3. A slider or mute change updates the stored state and computes effective gain.
4. The engine either leaves the neutral native path intact or starts/updates a tap session.
5. Captured frames enter the ring buffer at the tap's clock rate.
6. The output unit consumes frames at the output device's clock rate, applying drift correction and gain.
7. Session teardown destroys the tap, which restores the source application's ordinary system output.

Because the MVP only attenuates, not boosts, gain never exceeds `1.0`. A limiter is therefore out of scope. The engine still clamps sample values at the final render boundary as a defensive measure.

## 7. Failure and Recovery Semantics

SoundMix is fail-open: a failure must restore native source audio rather than leave an application silent.

- Do not mute a source until its capture and output objects have been created successfully.
- If reader or output startup fails, destroy the partially created tap and aggregate device.
- If audio permission is unavailable, keep the source native and show a recovery action.
- On default-output-device change or wake, debounce events, tear down old sessions, and recreate them with their previous gains.
- If recreation fails, leave that source on its restored native path and report a non-blocking error.
- Remove orphaned private aggregate devices left by an abnormal previous termination during startup.
- Ensure a browser's helpers are handled as one failure domain so a partial helper tap cannot produce duplicated audio.

## 8. Persistence

Store a versioned dictionary keyed by bundle identifier:

```text
bundle ID -> { volume: Double in 0...1, muted: Bool }
```

Writes occur after user changes, never from an audio callback. Invalid or out-of-range values are clamped on load. Unknown fields are ignored so later schema versions remain backward compatible.

## 9. Packaging and Homebrew

The packaging workflow must:

1. Build a release binary with Swift Package Manager.
2. Assemble `SoundMix.app/Contents`, copy `Info.plist`, and apply an ad-hoc signature.
3. Produce a deterministic, versioned ZIP and SHA-256 digest.
4. Generate or update `Casks/soundmix.rb` with the release URL, version, checksum, minimum macOS requirement, and `app "SoundMix.app"` artifact.
5. Validate the Cask with `brew style`, `brew audit`, install, launch, uninstall, and reinstall checks where Homebrew is available.

The repository may provide a locally testable Cask before a remote release URL exists. Publishing a working remote tap requires an authorized Git host and release destination and is a separate external action.

An ad-hoc-signed build can still trigger Gatekeeper or repeated TCC prompts on another Mac. Documentation must disclose this and must not make disabling Gatekeeper part of the normal installation path.

## 10. Testing Strategy

### Unit tests

- Gain clamping and mute folding.
- Gain-ramp interpolation and PCM sample processing.
- Ring-buffer wraparound, underflow, overflow, and reset behavior.
- Drift-correction bounds.
- Bundle/helper ownership matching.
- Session reconciliation decisions through a protocol-backed fake Core Audio backend.
- Persistence round-trip, invalid values, and unknown schema fields.

### Build and static checks

- `swift test`.
- Debug and release builds with warnings treated as errors where practical.
- App-bundle structure and `Info.plist` validation.
- `codesign --verify --deep --strict` on the assembled app.
- Cask style, audit, and checksum validation.

### Manual integration checks

- Independently attenuate and mute Music plus a browser playing simultaneously.
- Return a tapped app to 100% without an extra path-switch transient.
- Quit an audio source while tapped and confirm session cleanup.
- Quit or force-quit SoundMix and confirm source audio is restored.
- Deny and later grant system-audio-recording permission.
- Switch among built-in, USB, Bluetooth, and available multi-output devices.
- Sleep and wake while one or more sessions are active.
- Relaunch SoundMix and confirm settings restoration.
- Install, upgrade, uninstall, and reinstall through the local/private Cask.

## 11. Privacy, Security, and Licensing

- Audio exists only in bounded in-memory buffers; SoundMix does not record, persist, analyze, or transmit audio.
- No network access is required at runtime.
- No privileged helper, driver, kernel extension, or administrator install step is included.
- Code adapted from Fabar remains covered by its MIT notice.
- Patterns or code adapted from AudioCap must retain its BSD-2 attribution when applicable.
- Release artifacts include the repository license and third-party notices required by incorporated code.

## 12. Acceptance Criteria

The MVP is complete when all of the following are true:

- The packaged app launches on a supported Mac as a menu-bar-only application.
- Two simultaneous source apps can be adjusted and muted independently without sustained duplicate playback.
- A source at untouched 100% remains on the native path.
- Permission denial and engine failure never leave a source persistently muted.
- Source exit, SoundMix exit, device switch, and wake clean up or rebuild sessions predictably.
- Per-app volume and mute settings survive relaunch.
- Automated tests pass and the app bundle verifies successfully.
- A local/private Homebrew Cask installs and removes the app successfully.
- Known limitations and unsigned-build behavior are documented.

## 13. Rejected Alternatives

- **AudioServerPlugIn virtual driver:** rejected for the MVP because it adds privileged installation, lifecycle, signing, and maintenance costs before the core product assumption is proven.
- **ScreenCaptureKit as the primary engine:** rejected because capture alone does not cleanly replace the original output path for attenuation and would require another routing layer.
- **Always tapping every source:** rejected because neutral sources should retain the lowest-risk native audio path and incur no extra latency or conversion.

## 14. References

- Apple, [Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/CoreAudio/capturing-system-audio-with-core-audio-taps)
- Apple, [Creating an Audio Server Driver Plug-in](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in)
- Homebrew, [Cask Cookbook](https://docs.brew.sh/Cask-Cookbook)
- Homebrew, [How to Create and Maintain a Tap](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap)
- Fabar, <https://github.com/gigaptera/fabar>
- AudioCap, <https://github.com/insidegui/AudioCap>
