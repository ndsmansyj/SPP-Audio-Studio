# Changelog

This file tracks public, user-facing changes. Internal RC test notes and handoff documents are intentionally kept out of the public project tree.

## 1.0.8 (131) — 2026-12-26 (macOS)

- Check for updates from the app menu or environment page. Optional daily checks use a signed GitHub feed. Confirm installation to replace the current app in place and relaunch.
- Read original audio from forward-retimed Resolve clips for selection and playhead capture. Ignore crossfades when identifying the clip under the playhead.

## 1.0.7 (129) — 2026-12-26 (macOS)

- Enable the bundled Studio skill from the environment page for Codex or Claude Code. Existing custom skills are preserved.
- Discover CLI parameters, check component readiness and get repair suggestions. Read local model paths, the default voice ID and export preferences.
- Use Studio output and stem preferences in the Agent CLI unless explicitly overridden. Add authenticated capabilities, settings and diagnostics queries to the optional loopback API.

## 1.0.6 (128) — 2026-12-26 (macOS)

- Show specific failure reasons for background tasks and Resolve connections. Open redacted, rotating logs from the diagnostics panel.
- Read standard output and error separately to keep diagnostic messages out of JSON responses and prevent stalls on long error output.

- Integrate Resolve voiceover in the Studio window with a self-installing menu, quick help and project-specific drafts.
- Add microphone recording, separate file lists, stem playback, waveform views and component diagnostics.
- Use managed FFmpeg for reference transcription. Explain missing Resolve APIs and protect custom menu scripts.
- Keep existing voice libraries on upgrade. New Mac installations start with an empty library and use your own authorized references.
- Relocate Python configuration and remove build-machine paths and caches from distribution.

## 1.0.5 — 2026-12-08 (macOS)

### macOS
- Upgrade default reference-audio ASR model to `mlx-community/whisper-large-v3-turbo-q4` (~442 MB, 4-bit MLX), prioritizing ModelScope in `auto` mode with pinned Hugging Face mirror/official fallback and full backward compatibility for existing `whisper-turbo` (`weights.safetensors`) installs.
- Harden ASR subprocess transcription with structured `ASR_JSON=` output parsing, explicit empty-speech and 300s timeout error messages, and `condition_on_previous_text=False`.
- Automatically convert `.ncm` files via built-in `format_converter` and transcode non-standard audio/video containers (`.m4a`, `.aac`, `.mp4`, `.mov`, `.opus`, etc.) to temporary WAV before vocal separation.
- Display plain-language Chinese error messages in the macOS UI while preserving full sanitized error details and tracebacks for one-click copying and diagnostic reports.

## 1.0.4 — Windows 2026-11-06

### Windows
- Retry transient Windows access/sharing errors when activating or rolling back a prepared runtime, including the Whisper ASR repair path.
- Report persistent directory-switch failures as local activation errors; do not retry a download mirror or discard the verified installation.
- Preserve the previous runtime and prepared files if activation or rollback fails. A subsequent repair revalidates and reuses a complete prepared runtime, including after an interrupted activation.
- Keep models, voice templates, history and existing Qwen/Mel installation recipes unchanged.

### Validation and distribution
- Add native Windows directory-handle regression tests for both sides of the runtime switch.
- Test the actual frozen Worker with real ASR packages: repair a legacy environment, hold the active directory open, verify failure preserves both environments, release the handle and resume without another pip installation.
- Rebuild the complete Windows portable package and update the download entry points. macOS remains on v1.0.2.

## 1.0.3 — Windows 2026-11-06

### Windows
- Merge the WinUI default control resources at application startup, fixing missing theme-resource crashes when entering and refreshing the model/environment page.
- Prefer application-managed FFmpeg candidates and verify execution before marking audio tools ready; an invalid system PATH candidate no longer hides a working managed copy.
- Separate runtime installation from health and feature readiness, and add an explicit repair path for damaged or stale environments.
- Handle clipboard failures without terminating the application, add a diagnostic-file export, and publish the window icon as an external resource.
- Preserve the current 12Hz Qwen audio processing, playback controls, user models, voice templates and history.

### Distribution
- Build the launcher, WinUI app, converter, Worker, bridge scripts and Python Core from one source checkout instead of assembling a release from an older ZIP.
- Validate the final archive manifest and perform a GUI smoke test that waits for environment-page refreshes.
- Update the main download links and add `START-HERE.md` as the current project entry point.
- macOS remains on v1.0.2.

## 1.0.2 — macOS 2026-10-19 / Windows 2026-10-20

### macOS
- Recover valid completed model `.part` files, discard oversized or corrupt partials, and retry failed resumed downloads from zero.
- Allow Qwen to fall back among ModelScope, Hugging Face mirror and revision-pinned official source without bypassing size and SHA-256 verification.
- Add manual fixed-version model links and Finder model storage location controls.

### Windows
- Isolate resumable model downloads per source, detect and recover corrupt/oversized partial downloads, and validate major weights with SHA-256.
- Add manual fixed-revision model links, model storage directory and Runtime directory controls.
- Changing a download source no longer accidentally cancels an in-progress model download.
- Place Python/CUDA Runtime install staging, pip cache and temporary unpack paths beneath Runtime so users who redirect Runtime to another drive move these temporary files as well.
- Include low-space diagnostics and regression tests for resumed downloads and Runtime staging.

### Distribution
- Publish Windows x64 portable ZIP and macOS Apple Silicon DMG with matching v1.0.2 user-facing versions.
- Windows portable package rebuilds WinUI and the frozen Windows Worker against the verified v1.0.1 support files and Python Core; the full archive and SHA-256 are checked before publication.
- Preserve external/user-managed models, Runtime, templates, histories and output data during app replacement.

## 1.0.1 — 2026-10-15

### Windows
- Fixed the crash when playing completed voice-clone output in the WinUI task/history panel. Audio stays inside the application and supports play/pause and position seeking.
- Fixed Whisper CUDA 12 cuBLAS dependency lookup in the separate ASR process launched for temporary voice reference transcription. Finds the existing Qwen/Mel PyTorch DLLs automatically; no machine-wide PATH or CUDA Toolkit setup is required when the managed runtime is complete.
- Improved reference-transcription error messages, UTF-8 subprocess output, and the option to supply spoken reference text manually when ASR is unavailable.

### macOS
- Added playback for saved and bundled voice templates alongside temporary reference audio.
- Unified the selected reference audio preview in the “常用人声” toolbar; changing the selected reference stops the previous preview.
- Retained existing generation, queued tasks, data, model/runtime installations and history.

### Distribution
- Refreshed the Windows portable archive and the Apple Silicon DMG, preserving user data and model caches during upgrade.
- Includes the playback Fix 1 and Whisper CUDA Fix 2 that were previously published as Windows previews, plus the macOS build 113 reference-preview changes.

## 1.0.0 — 2026-09-22

### Project
- Unified the public repository around both **Windows** and **macOS**.
- Updated the main README with platform-specific download, build, and API entry points.
- Kept source audio read-only by default; generated outputs use separate files instead of silently overwriting originals.

### Windows
- Added the native WinUI 3 desktop application and portable x64 packaging.
- Added local audio format conversion, Mel-Deux vocal/instrumental separation, Qwen3-TTS voice cloning, reusable voice templates, inline playback, and task history.
- Added in-app model/runtime management with automatic source selection for ModelScope, Hugging Face mirrors, domestic PyPI mirrors, and PyTorch CUDA sources.
- Added the opt-in loopback Agent API with Bearer authentication, capability discovery, asynchronous task IDs, task status queries, and compatibility endpoints.
- Added packaged Python Core so end users do not need to install a system Python runtime.
- Added release manifest and SHA-256 integrity files for portable builds.

### macOS
- Promoted the Apple Silicon build to **1.0.0** for macOS 14+.
- Aligned format conversion, Mel-Deux separation, and Qwen3-TTS voice cloning around one serial task queue with a consistent right-side task/history panel.
- Added queued voice-clone jobs, safe deletion for user-created voice templates, protected bundled templates, and simplified clone output filenames.
- Added robust M4A / AAC preprocessing for Mel-Deux separation while keeping original source audio read-only.
- Qwen3-TTS model downloads on macOS now use ModelScope directly; other model/runtime sources remain selectable in the app.
- Switched the desktop UI to a native light appearance with a consistent typography, card, input, hover, and task-panel system.
- Hardened the opt-in macOS local API by serializing worker execution to avoid concurrent AI jobs competing for local resources.
- Retains local playback, model/runtime management, diagnostic reporting, and bundled Python Core so normal users do not need Xcode, Homebrew, or a system Python installation.

### Distribution notes
- Windows and macOS binaries are published through GitHub Releases rather than GitHub Packages.
- Third-party model and asset licensing remains documented in `THIRD_PARTY_NOTICES.md`, `VOICE_ASSET_LICENSE.md`, and `BRANDING_ASSET_LICENSE.md`.
