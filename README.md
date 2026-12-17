# FreeRing

Independent pure-Swift iOS companion app and protocol SDK for the Oura Ring (Gen 3 / Gen 4), featuring a standalone BLE protocol library (`FreeRingProtocol`), pure-Swift physiological scoring (`FreeRingCore` — sleep staging, BDI, gait step decoding, daytime autonomic stress/restoration, high/low HR excursion screening, and multi-biomarker strain), day/week/month visualization, JSON/CSV/ZIP exports, and optional Apple Health write sync.

## Architecture

- **`FreeRingProtocol`** (`Sources/FreeRingProtocol`): Shareable Swift Package containing the CoreBluetooth transport (`BLETransport`), async/await ring session (`RingSession`), AES-128-ECB authentication (`RingCrypto`), wire-format envelope framing + CRC-8 (`Framing`), command builders/parsers (`RingCommands`), event tags & manufacturer advertisement parsing (`RingEnums`), and binary telemetry decoders (`RingRecord`, `RingRecordDecoder`, `TimeAnchor`).
- **`FreeRingCore`** (`Sources/FreeRingCore`): Pure-Swift physiological evaluation (`PlainAlgorithmEngine`, `HealthMetricsEngine`), SQLite WAL persistence (`SQLiteStore`, `RingStore`), and data export (`DataExporter`), plus `#if DEBUG` open-science cross-check evaluators.
- **`FreeRing`** (`Sources/FreeRingApp`): SwiftUI companion app, opt-in HealthKit write sync, and `#if DEBUG` Apple Health/Watch comparison and diagnostics inspector.

## Using `FreeRingProtocol` via Swift Package Manager

Add this repository as a Swift Package dependency (`https://github.com/Amidee89/FreeRing`) in Xcode or `Package.swift` and import `FreeRingProtocol`:

```swift
import FreeRingProtocol
```

## App Setup

```bash
./setup.sh
```

Then open `FreeRing.xcodeproj` in Xcode.
