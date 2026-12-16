# KhoiAptv iOS

This repository contains the iOS project and a Codemagic workflow for building an unsigned IPA.

## Build with Codemagic

1. Connect the private GitHub repository `kuquan33333/khoiaptv` to Codemagic.
2. Select branch `main` and workflow `ios_unsigned_ipa` from `codemagic.yaml`.
3. Start the build. No API key or signing secret is required for this unsigned workflow.
4. Download `KhoiAptv-iOS-2.0.1-unsigned.ipa` from the build artifacts.

The IPA uses bundle identifier `com.khoiaptv.ios`, so it installs as a separate app from Kienplayer. It is **unsigned** and must be re-signed with ESign or an equivalent signing service before installation. For a directly installable signed IPA, add your Apple distribution certificate and provisioning profile to Codemagic and configure a signed workflow.

## Project

- Xcode project: `ios-app/Kienplayer.xcodeproj`
- Scheme: `Kienplayer`
- Minimum iOS: 15.0
- Display name: KhoiAptv
- Version: 2.0.1 (build 201)

The Swift project is reconstructed from the supplied iOS package metadata and binary analysis; it is not the original Swift source. Build it in Codemagic before relying on it for distribution.
