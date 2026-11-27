# Rollcall — notes for agents

Personal iPhone app (SwiftUI, iOS 18+), built only for the owner's phone on a free Apple ID: no App Store,
no TestFlight, no server push. See README.md for the plan.

## Build and test

- The project is generated: edit `project.yml`, then `xcodegen generate`. Commit the regenerated
  `Rollcall.xcodeproj` with the change.
- Until the owner runs `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`, prefix Xcode commands
  with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (the simulator panel tool won't attach before then).
- Build: `xcodebuild -project Rollcall.xcodeproj -scheme Rollcall -destination 'generic/platform=iOS Simulator' -derivedDataPath build/dd build`
- Tests (run under `calm`, per the machine's CPU rules):
  `calm xcodebuild test -project Rollcall.xcodeproj -scheme Rollcall -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath build/dd`
- Run without the panel: `xcrun simctl install booted build/dd/Build/Products/Debug-iphonesimulator/Rollcall.app`,
  `xcrun simctl privacy booted grant photos com.mhan.rollcall`, `xcrun simctl launch booted com.mhan.rollcall`,
  `xcrun simctl io booted screenshot out.png`. Add `-openDay YYYY-MM-DD` to the launch to open a day screen.
- The index lives in the app's `Library/Application Support/rollcall.sqlite`
  (`xcrun simctl get_app_container booted com.mhan.rollcall data`); inspect it with `sqlite3`.

## Code map

- `Data/SQLite.swift`: tiny wrapper over the system SQLite. `Data/Database.swift`: the actor that owns the
  index (schema + migrations via `PRAGMA user_version`, all queries). Add columns with a new `user_version` step.
- `Index/Indexer.swift`: mirrors PhotoKit metadata into `photos` (full diff by modification date each launch).
- `Index/PlaceNamer.swift`: reverse-geocodes ~200 m grid cells (`places`), throttled for Apple's rate limit.
- `Data/Stop.swift`: groups a day's photos into stops. `Views/`: home timeline, day screen, photo viewer.
- Upserts must only touch metadata columns, so later columns (captions, OCR) survive re-indexing.
