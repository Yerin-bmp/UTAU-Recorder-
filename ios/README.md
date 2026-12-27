# UTAU Recorder — iOS (source only)

This folder contains the iOS version source code (SwiftUI).

## Status

**Source-only.** No prebuilt `.ipa` is available.
Building the iOS app requires macOS with Xcode and an Apple Developer account.

## Requirements

- macOS with Xcode 15+
- iOS 16+ device or simulator
- Apple Developer account (for installing on a real iPhone)

## Build steps

1. Create a new iOS App project in Xcode (SwiftUI, Swift)
2. Replace the generated `App.swift` with `UTAURecorderApp.swift`
3. Add the keys from `Info.plist.additions.plist` to the target Info:
   - `UIFileSharingEnabled` = YES
   - `LSSupportsOpeningDocumentsInPlace` = YES
   - `NSMicrophoneUsageDescription` = "Microphone access is required to record voicebank samples for UTAU."
4. Set minimum iOS version to 16.0
5. Build & run

## Features

- Record CV voicebank samples
- Built-in Minimum CV reclist (103 lines)
- Import custom reclists (`.txt`)
- Playback of recorded samples
- Edit `oto.ini` values per sample
- Generate `oto.ini` and `character.txt`
- Saves files to `Documents/UTAU_recordings/<character>/`
