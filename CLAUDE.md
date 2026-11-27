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
  `xcrun simctl io booted screenshot out.png`. Add `-openDay YYYY-MM-DD` to the launch to open a day screen (plus `-openPhoto N` for its Nth photo),
  `-openDescribe 1` for the hidden developer menu (describing, model, spending, API key), `-openAsk 1` for the chat
  (`-openChat ID` to open a saved one), `-ask "QUESTION"` to ask one, `-search WORDS` to run a search,
  `-openTab home|ask|places|stories` for a tab, `-openStory YYYY-MM-DD` for a day's story (writes it if missing and a key is set), or
  `-openInsight N` for Home's Nth insight, or `-pushAsk 1` to push Ask onto Home ready to type (`-pushAsk "QUESTION"` asks it).
- Every "ask" entry point outside the Ask tab pushes `Route.ask` (an `AskPage`) onto the current stack, so
  swiping back returns where the user was; don't switch tabs for it.
- On the phone, the developer menu opens by long-pressing the "Rollcall" title on Home.
- The index lives in the app's `Library/Application Support/rollcall.sqlite`
  (`xcrun simctl get_app_container booted com.mhan.rollcall data`); inspect it with `sqlite3`.

## Code map

- `Data/SQLite.swift`: tiny wrapper over the system SQLite. `Data/Database.swift`: the actor that owns the
  index (schema + migrations via `PRAGMA user_version`, all queries). Add columns with a new `user_version` step.
- `Index/Indexer.swift`: mirrors PhotoKit metadata into `photos` (full diff by modification date each launch).
- `Index/PlaceNamer.swift`: reverse-geocodes ~200 m grid cells (`places`), throttled for Apple's rate limit.
- `Index/RestaurantFinder.swift`: nearest food place (MapKit POI search, 60 m) for food photos, cached per
  ~10 m cell in `nearby`. Stops on the first network error and resumes next launch.
- `Data/Stop.swift`: groups a day's photos into stops. `Data/Memories.swift`: `Story` (a day written up by
  Claude, `stories` table v5, body keeps `[[pN]]` refs) and `Venue` (photos grouped by venue/restaurant/landmark
  name into visits, from `Database.venues()`).
- `Views/`: the Memory Book design (PRODUCT.md is the brief). `Theme.swift` holds the tokens (paper, card, ink,
  clay…, all light/dark), Iowan Old Style via `Theme.serif`, and shared pieces (`PrintPhoto`/`PrintRow` taped
  prints, chips, cards). `RootView` is the tab bar (Home, Ask, Places, Stories) and `Route` + `.routes()` the
  navigation. `DeveloperView` is the hidden menu; keys, models and cost never appear elsewhere. Anti-overlap with
  Apple Photos: no photo grids as a main surface, no "On this day"; photos appear as evidence next to words.
- `Data/Insights.swift`: what Home's "Rollcall noticed" shows, computed from the index with no API calls
  (favorite venue with usual weekday/time, else the fullest day; the first photo away from home; a place not
  visited in a year) plus city tallies for Places. The wording is a template for now (`Insight.story`);
  Claude-written prose would replace it and be cached. `InsightsTests` covers it.
- Describing runs automatically after each sync when a key is set (`AppModel.autoDescribe`, on by default; not
  under XCTest). Stories reuse `Asker` with `AppModel.storyInstructions` appended to the system prompt.
- `scripts/make-icon.swift` draws the app icon (light/dark/tinted) and launch mark into `Assets.xcassets`:
  `xcrun swift scripts/make-icon.swift`.
- `Describe/`: `ClaudeClient` (raw URLSession to the Messages API, structured JSON output, effort low,
  server-side refusal fallback on Opus/Sonnet), `Captioner` (4 requests at a time, retries 429/5xx, stops the
  run on a bad key or rejected request), `ScreenshotReader` + `TextReader` (Vision OCR), `Keychain` (the key, saved
  synchronizable so iCloud Keychain carries it to the owner's other devices; falls back to this-device-only).
  `BatchRunner` (overnight mode: Message Batches API, half price, custom_id `p<rowid>`, photos marked with
  `batch_id` until collected; batches can't send `fallbacks`). Token usage lives in the `usage` table keyed
  `<model>`, `batch/<model>` or `chat/<model>`, with cache reads/writes; prices are in `CaptionModel`.
- `Ask/`: `Asker` (the tool loop; the conversation is append-only because thinking blocks are tied to what
  came before, and a failed turn is rolled back whole), `AskTools`/`ToolRunner` (search_photos, day_summary,
  place_visits over `Database.findPhotos`/`dayDetails`/`placeVisits`; photos get refs `p1`… that Claude
  writes as `[[p1]]` and the app shows as thumbnails). `ChatStore` + the `chats` table (v4) save every chat after
  each answer: the raw API messages, system prompt and refs, so `Asker.restore` can carry a chat on unchanged.
  `AskTests` drives the loop through a stub URLProtocol. `scripts/set-test-key.sh` writes `Secrets.xcconfig`.
- For testing, a key can be built in: the owner puts `ANTHROPIC_API_KEY = sk-ant-...` in `Secrets.xcconfig`
  (git-ignored, pulled in by `Config.xcconfig`, read through `Rollcall/Info.plist` by `Keychain.builtInKey`).
  A key saved in the app wins. Never write a real key into any file or commit it.
- The owner pastes their own API key in the app; never enter one yourself. Calls to the API can't be tested
  without it, so `ClaudeClient.parse`/`error` and the request body are unit-tested instead.
- Models are the owner's choice: describing always uses Haiku 5.5 with no picker (owner's call, 2026-11-27); the Ask chat defaults to Opus 5.5 and can be changed. Don't change these without asking.
- Upserts must only touch metadata columns, so later columns (captions, OCR) survive re-indexing.
