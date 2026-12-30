# WHOOP — personal iPhone app

A SwiftUI app for iOS 17 and later that connects to your own WHOOP 4.0, 5.0 or MG strap over Bluetooth, syncs what the strap recorded, and works out your sleep, recovery and strain on the iPhone. It is an independent project, not the official WHOOP app, and it is not affiliated with WHOOP, Inc.

The strap connection, history sync and scoring come from the open [NOOP](NOTICE) project. The interface is this project's own.

## Install

1. Open the latest successful [Build iPhone IPA run](https://github.com/abdullahalmaeeni7-dot/noop-custom1/actions/workflows/ios-ipa.yml) and download `WHOOP-unsigned-iphone-ipa`, or use the direct IPA on its `device-download/<commit>` branch.
2. Sign and install it with Sideloadly. Use the same Apple account and app identifier as before, so your saved data is kept.

The full guide is in [Docs/INSTALL-IPHONE.md](Docs/INSTALL-IPHONE.md).

## Connect your strap

1. Close the official WHOOP app. A strap talks to one app at a time.
2. In iPhone Settings › Bluetooth, tap the info button next to the WHOOP and choose **Forget This Device**.
3. Tap the top of the strap until its lights flash blue.
4. In this app, open the tracker screen, search, choose the strap and accept the pairing request.

The strap keeps recording while the app is closed. Its stored readings sync when the app is open near it, and iOS wakes the app in the background when it can. **Synced readings are cleared from the strap, so the official app will not receive them.** [How the connection works, and its limits](Docs/TRACKER.md).

## What the app does

- **Home, Recovery, Sleep, Strain and Health Monitor.** Recovery needs four nights of sleep with the strap before its first score. An imported WHOOP export can supply those nights.
- **Workouts** with live heart rate, a Lock Screen activity, and photo or video overlays.
- **Journal, activities and a recovery calendar.**
- **Nutrition**, entered by hand and calculated on the iPhone. [Details](Docs/NUTRITION.md).
- **Import** of a WHOOP data export and of Apple Health measurements. [Apple Health details](Docs/APPLE-HEALTH.md).
- **Export and backup**: [data export](Docs/DATA-EXPORT.md) and [backup format](Docs/BACKUP-FORMAT.md).
- English and Arabic.

No account, password or server is involved. Data stays on the iPhone.

## Limits

- Scores are calculated here, so they can differ from the official app. They are not medical measurements.
- Blood oxygen percentage and WHOOP Age are not measured from the strap. They appear only if you import or enter them.
- The build is compiled and tested automatically, but a build check cannot test a real strap.

## Source layout

| Folder | Contents |
| --- | --- |
| `App` | SwiftUI interface, Bluetooth transport, storage |
| `Tracker` | Strap session, history sync and scoring, ported from NOOP |
| `Packages` | NOOP's own packages: protocol, storage and analytics |
| `Core` | Models, import, export, backup, localization |
| `LiveActivityWidget` | Lock Screen workout activity |
| `Tests`, `UITests` | Unit and interface tests |

```bash
swift test
```

`Scripts/generate-project.py` regenerates `WHOOP.xcodeproj` after files are added or removed.

## Licence

[PolyForm Noncommercial 1.0.0](LICENSE). Required Notice: Copyright 2026 NoopApp. See [NOTICE](NOTICE), [ATTRIBUTION.md](ATTRIBUTION.md) and [DISCLAIMER.md](DISCLAIMER.md). The WHOOP name, icon, typefaces and motion assets are not covered by that licence.
