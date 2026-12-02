# iPhone Duo tent billboard — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When the iPhone Duo stands in tent posture, its cover screen shows a full-screen, auto-rotating news billboard (images + headlines); tapping it or leaving the tent opens the article shown.

**Architecture:** Two pure, macOS-testable value types hold all decisions — `TentPostureDetector` (hinge samples → is-tent, with debounce, stability and hysteresis) and `TentBillboardSession` (show/hide, battery limit, tap suppression, which article to open on exit, pool ordering). An iOS-only `TentBillboardView` renders the poster; `ContentView` feeds hinge samples, battery and Low Power state into the two types and applies their decisions (overlay, idle timer, `openDeepLink`, reader column).

**Tech Stack:** Swift 6.4 / SwiftUI, SwiftData, XCTest (macOS test target `TheNewsTests`), XcodeGen, iOS 27.1 `onHingeChange`.

**Spec:** `docs/superpowers/specs/2026-12-02-duo-tent-billboard-design.md`

## Global Constraints

- iOS only for UI and hinge code; the two pure types compile on every platform (no `#if os(iOS)`), like `ReaderLayout.swift`.
- Hinge API only behind `#if compiler(>=6.4)` + `if #available(iOS 27.1, *)`; CI (Xcode 26.6) must still build.
- Detector values: enter angle **0.35 rad**, upper bound **1.4 rad**, stability tolerance **0.1 rad**, hold **1 s**, exit angle **0.17 rad**; status other than `closed` exits immediately; `unknown` / no hinge never enters.
- Session values: rotation **8 s**, minimum visible before exit opens the article **3 s**, battery limit **600 s** (10 min), pool cap **20**, photos first.
- Setting key `tentBillboardMode`, values `batteryLimited` (default) / `unlimited` / `chargingOnly`. FR copy: section « Affiche en tente », « Toujours sur secteur, 10 min sur batterie », « Sans limite », « Seulement sur secteur ».
- `isIdleTimerDisabled = true` only while the billboard is shown; `false` on hide, on limit, on leaving foreground.
- Billboard articles are never marked read; only the one opened goes through `vm.select` (via `openDeepLink`).
- No main-thread fetch/scan of all articles (the `0910e56` stall must not return): pool query in a background `ModelContext`, ids back to main, small fetch (pattern `RelatedArticlesEngine.related`).
- No change to `TheNewsTV/`, macOS, watchOS, tabletop layout, H1/H2 split-view behaviour.
- Default MainActor isolation: background work via `Task.detached` / `nonisolated`.
- Commits: conventional, English, no `Co-Authored-By` trailer (repo rule). Never commit `TentProbe.swift`.

Test command (CI-equivalent, unsigned), used below as `$TEST`:
`xcodebuild test -scheme TheNews -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO`
iOS build, used below as `$IOS`:
`xcodebuild build -scheme TheNewsiOS -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`

## Review Focus

1. **App goes to background (or screen locks) while in tent** → idle timer back to `false`; billboard re-evaluated on return. Owner: Task 4 (`scenePhase` handling) + Task 5 device check.
2. **Empty pool** (no subscriptions, nothing fetched yet) → no billboard at all, exit leaves the app untouched. Owner: Task 2 test `testEmptyPoolNeverShowsAndExitOpensNothing`.
3. **Charger unplugged after > 10 min in default mode** → billboard dismissed at the next update, stays dismissed until re-entry even if plugged back. Owner: Task 2 test `testUnplugAfterLimitDismissesAndStaysDismissed`.
4. **Hinge samples stop arriving while the angle is still** (phone set down, no new event) → tent still declared after 1 s through `reevaluate(at:)`. Owner: Task 1 test `testStillAngleBecomesTentOnReevaluate`.
5. **Article pruned between snapshot and exit** → `openDeepLink` finds nothing and leaves the app as it was, no crash, no empty pager. Owner: Task 4 (relies on existing `openDeepLink` guard; manual check not required, covered by code reading in review).

---

### Task 0: Branch housekeeping

**Files:** none modified in code.

- [ ] **Step 1:** From the current `spike/tent-probe` working tree, keep the `.gitignore` line `.superpowers/`, discard the probe: `git checkout -- TheNews/Views/ContentView.swift`, `rm TheNews/Views/TentProbe.swift`. Do **not** touch the staged tvOS icon files.
- [ ] **Step 2:** `git switch -c feat/duo-tent-billboard fix/pager-swipe-hitch` (carries H2 `88b8128` + swipe fix `0910e56`; if those were merged to `main` meanwhile, branch from `main`). Run `xcodegen generate`.
- [ ] **Step 3:** Commit spec, plan and `.gitignore` only:
```bash
git add .gitignore docs/superpowers/specs/2026-12-02-duo-tent-billboard-design.md docs/superpowers/plans/2026-12-02-duo-tent-billboard.md
git commit -m "docs: design and plan for the iPhone Duo tent billboard"
```

### Task 1: `TentPostureDetector` (pure, tested)

**Files:**
- Create: `TheNews/Views/TentPostureDetector.swift`
- Test: `TheNewsTests/TentPostureDetectorTests.swift`

**Interfaces:**
- Produces:
```swift
enum TentHinge: Equatable { case closed, partiallyOpen, fullyOpen, unknown }

struct TentPostureDetector {
    static let enterAngle = 0.35, maxEnterAngle = 1.4
    static let stabilityTolerance = 0.1, exitAngle = 0.17
    static let holdDuration: TimeInterval = 1
    private(set) var isTent: Bool            // starts false
    /// Time at which `reevaluate` should be called if no new sample arrives (nil = nothing pending).
    private(set) var pendingDeadline: TimeInterval?
    mutating func ingest(_ hinge: TentHinge, angle: Double, at time: TimeInterval) -> Bool  // returns isTent
    mutating func reevaluate(at time: TimeInterval) -> Bool                                  // returns isTent
}
```
Algorithm the signatures don't fix: a *candidate* starts at the first `closed` sample with `enterAngle ≤ angle ≤ maxEnterAngle`, anchored on that angle; any sample whose angle differs from the anchor by more than `stabilityTolerance`, or leaves the range, or isn't `closed`, drops the candidate (a new one may start on that same sample). When `time - candidateStart ≥ holdDuration` (on `ingest` or `reevaluate`) → `isTent = true`. While tent: exit on non-`closed` status or `angle ≤ exitAngle`; angles between 0.17 and 1.4+ keep tent (hysteresis). `pendingDeadline = candidateStart + holdDuration` while a candidate is pending.

- [ ] **Step 1: Write the failing tests** (samples from the 2026-12-02 probe log):
```swift
final class TentPostureDetectorTests: XCTestCase {
    private func run(_ s: [(TentHinge, Double, TimeInterval)]) -> TentPostureDetector {
        var d = TentPostureDetector(); for x in s { _ = d.ingest(x.0, angle: x.1, at: x.2) }; return d
    }
    func testClosingInHandNeverEntersTent() {          // 0.63 → 0.19 → 0 within 0.3 s
        XCTAssertFalse(run([(.closed, 0.63, 0), (.closed, 0.19, 0.15), (.closed, 0, 0.3)]).isTent)
    }
    func testHeldTentEntersAfterOneSecond() {
        XCTAssertFalse(run([(.closed, 0.62, 0), (.closed, 0.65, 0.5)]).isTent)
        XCTAssertTrue(run([(.closed, 0.62, 0), (.closed, 0.65, 0.5), (.closed, 0.64, 1.05)]).isTent)
    }
    func testStillAngleBecomesTentOnReevaluate() {
        var d = run([(.closed, 0.7, 0)])
        XCTAssertEqual(d.pendingDeadline, 1)
        XCTAssertTrue(d.reevaluate(at: 1.0))
    }
    func testFastOpeningNeverEntersTent() {           // 0.71 → 1.84 same second
        XCTAssertFalse(run([(.closed, 0.71, 0), (.closed, 1.2, 0.4), (.partiallyOpen, 1.84, 0.8)]).isTent)
    }
    func testSlowDriftingOpeningIsNotStable() {        // lingers > 1 s but keeps moving
        XCTAssertFalse(run([(.closed, 0.5, 0), (.closed, 0.65, 0.5), (.closed, 0.8, 1.0), (.closed, 0.95, 1.5)]).isTent)
    }
    func testAngleAboveUpperBoundNeverEnters() {
        XCTAssertFalse(run([(.closed, 1.5, 0), (.closed, 1.5, 2)]).isTent)
    }
    func testOpeningFromTentExits() {
        XCTAssertFalse(run([(.closed, 0.6, 0), (.closed, 0.6, 1.1), (.partiallyOpen, 1.9, 2)]).isTent)
    }
    func testClosingFromTentExitsBelowTenDegrees() {
        let held: [(TentHinge, Double, TimeInterval)] = [(.closed, 0.6, 0), (.closed, 0.6, 1.1)]
        XCTAssertTrue(run(held + [(.closed, 0.25, 2)]).isTent)     // hysteresis
        XCTAssertFalse(run(held + [(.closed, 0.1, 2)]).isTent)
    }
    func testUnknownHingeNeverEnters() {
        XCTAssertFalse(run([(.unknown, 0.6, 0), (.unknown, 0.6, 2)]).isTent)
    }
}
```
- [ ] **Step 2:** `$TEST -only-testing:TheNewsTests/TentPostureDetectorTests` → FAIL (type not found).
- [ ] **Step 3:** Implement `TentPostureDetector.swift` per the Interfaces block (header comment in French like `ReaderLayout.swift`, citing the measured table). Run `xcodegen generate`.
- [ ] **Step 4:** Same command → PASS (9 tests).
- [ ] **Step 5:** Commit `feat: pure tent posture detector for the iPhone Duo`.

### Task 2: `TentBillboardSession` + `TentBillboardMode` setting (pure, tested)

**Files:**
- Create: `TheNews/Views/TentBillboardSession.swift`
- Modify: `TheNews/Localization/Localization.swift` (enum next to `ArticleSwipeMode`; `AppSettings` property next to `swipeModeRaw`, load in `init` like line 169)
- Modify: `TheNews/Localization/Strings.swift` (FR + EN keys)
- Modify: `TheNews/Views/SettingsView.swift` (new `#if os(iOS)` section after the swipe section)
- Test: `TheNewsTests/TentBillboardSessionTests.swift`

**Interfaces:**
- Produces:
```swift
enum TentBillboardMode: String, CaseIterable, Identifiable {
    case batteryLimited, unlimited, chargingOnly       // default: batteryLimited
    var id: String { rawValue }
    var titleKey: String   // "tent_mode_battery_limited" / "tent_mode_unlimited" / "tent_mode_charging_only"
}
// AppSettings: var tentBillboardModeRaw: String (UserDefaults key "tentBillboardMode"); var tentBillboardMode: TentBillboardMode

struct TentPower: Equatable { var charging: Bool; var lowPower: Bool }

struct TentBillboardSession {
    static let rotationInterval: TimeInterval = 8, minimumVisible: TimeInterval = 3
    static let batteryLimit: TimeInterval = 600, poolCap = 20
    private(set) var isShowing: Bool
    private(set) var currentArticleID: String?
    mutating func enterTent(at: TimeInterval, mode: TentBillboardMode, power: TentPower, poolIsEmpty: Bool)
    mutating func update(at: TimeInterval, mode: TentBillboardMode, power: TentPower)  // limits; never re-shows
    mutating func show(articleID: String?)              // billboard reports the article on screen
    mutating func tap() -> String?                       // id to open; hides + suppresses until exit
    mutating func exitTent(at: TimeInterval) -> String?  // id to open, or nil
    static func pool(_ candidates: [(id: String, hasImage: Bool)], cap: Int = poolCap) -> [String]
}
```
Rules the signatures don't fix: `enterTent` shows unless `poolIsEmpty`, `power.lowPower`, or (`chargingOnly` and not charging). Once hidden for any reason (limit, low power, unplug in `chargingOnly`, tap) it stays hidden until `exitTent` + a new `enterTent`. Battery limit: hide when `mode == .batteryLimited`, not charging, and `at - shownAt ≥ batteryLimit`. `exitTent` returns `currentArticleID` only if the billboard is showing, was not tapped, and `at - shownAt ≥ minimumVisible`; it always resets the session. `pool` keeps input order (newest first), puts `hasImage` items first, caps.

Strings (FR / EN): `tent_section` « Affiche en tente » / "Tent billboard"; `tent_mode` « En tente » / "In tent"; `tent_mode_battery_limited` « Toujours sur secteur, 10 min sur batterie » / "Always when charging, 10 min on battery"; `tent_mode_unlimited` « Sans limite » / "No limit"; `tent_mode_charging_only` « Seulement sur secteur » / "Only when charging"; `tent_footer` « iPhone pliable posé en tente : l'écran extérieur affiche les titres et reste allumé. » / "Foldable iPhone standing as a tent: the cover screen shows headlines and stays awake.". Picker style: `.menu` (labels too long for segmented).

- [ ] **Step 1: Write the failing tests:**
```swift
final class TentBillboardSessionTests: XCTestCase {
    private let battery = TentPower(charging: false, lowPower: false)
    private let plugged = TentPower(charging: true, lowPower: false)
    func testPoolPutsPhotosFirstKeepsOrderAndCaps() {
        let c = [("a", false), ("b", true), ("c", true), ("d", false)].map { (id: $0.0, hasImage: $0.1) }
        XCTAssertEqual(TentBillboardSession.pool(c), ["b", "c", "a", "d"])
        XCTAssertEqual(TentBillboardSession.pool(c, cap: 2), ["b", "c"])
    }
    func testEmptyPoolNeverShowsAndExitOpensNothing() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .unlimited, power: plugged, poolIsEmpty: true)
        XCTAssertFalse(s.isShowing); XCTAssertNil(s.exitTent(at: 10))
    }
    func testExitOpensShownArticleAfterThreeSeconds() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .batteryLimited, power: battery, poolIsEmpty: false)
        s.show(articleID: "x"); XCTAssertEqual(s.exitTent(at: 3), "x")
    }
    func testBriefVisitOpensNothing() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .batteryLimited, power: battery, poolIsEmpty: false)
        s.show(articleID: "x"); XCTAssertNil(s.exitTent(at: 2.9))
    }
    func testTapOpensOnceAndSuppressesUntilExit() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .unlimited, power: battery, poolIsEmpty: false)
        s.show(articleID: "x"); XCTAssertEqual(s.tap(), "x"); XCTAssertFalse(s.isShowing)
        s.update(at: 20, mode: .unlimited, power: battery); XCTAssertFalse(s.isShowing)
        XCTAssertNil(s.exitTent(at: 30))
        s.enterTent(at: 40, mode: .unlimited, power: battery, poolIsEmpty: false); XCTAssertTrue(s.isShowing)
    }
    func testBatteryLimitInDefaultMode() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .batteryLimited, power: battery, poolIsEmpty: false)
        s.update(at: 599, mode: .batteryLimited, power: battery); XCTAssertTrue(s.isShowing)
        s.update(at: 600, mode: .batteryLimited, power: battery); XCTAssertFalse(s.isShowing)
    }
    func testChargingHasNoLimitInDefaultMode() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .batteryLimited, power: plugged, poolIsEmpty: false)
        s.update(at: 7200, mode: .batteryLimited, power: plugged); XCTAssertTrue(s.isShowing)
    }
    func testUnplugAfterLimitDismissesAndStaysDismissed() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .batteryLimited, power: plugged, poolIsEmpty: false)
        s.update(at: 900, mode: .batteryLimited, power: battery); XCTAssertFalse(s.isShowing)
        s.update(at: 901, mode: .batteryLimited, power: plugged); XCTAssertFalse(s.isShowing)
    }
    func testUnlimitedIgnoresBattery() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .unlimited, power: battery, poolIsEmpty: false)
        s.update(at: 7200, mode: .unlimited, power: battery); XCTAssertTrue(s.isShowing)
    }
    func testChargingOnlyOnBattery() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .chargingOnly, power: battery, poolIsEmpty: false)
        XCTAssertFalse(s.isShowing)
        s.enterTent(at: 0, mode: .chargingOnly, power: plugged, poolIsEmpty: false)
        s.update(at: 5, mode: .chargingOnly, power: battery); XCTAssertFalse(s.isShowing)
    }
    func testLowPowerStopsBillboard() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .unlimited, power: plugged, poolIsEmpty: false)
        s.update(at: 5, mode: .unlimited, power: TentPower(charging: true, lowPower: true)); XCTAssertFalse(s.isShowing)
    }
}
```
- [ ] **Step 2:** `$TEST -only-testing:TheNewsTests/TentBillboardSessionTests` → FAIL.
- [ ] **Step 3:** Implement session, enum, `AppSettings` property, strings, settings section.
- [ ] **Step 4:** Same command → PASS (11 tests); full `$TEST` → all green; `$IOS` → BUILD SUCCEEDED.
- [ ] **Step 5:** Commit `feat: tent billboard session rules and its setting`.

### Task 3: `TentBillboardView` and pool loader (iOS UI)

**Files:**
- Create: `TheNews/Views/TentBillboardView.swift` (whole file in `#if os(iOS)`)

**Interfaces:**
- Consumes: `TentBillboardSession.pool`, `.rotationInterval`; `Article.imageURL`, `Feed.byID(_:)`, `FeedSubscription.feedID`.
- Produces:
```swift
enum TentBillboardPool {
    /// Background ModelContext → ids (photos first, ≤ 20) → small main-context fetch, order kept.
    @MainActor static func load(feedIDs: [String], container: ModelContainer) async -> [Article]
}
struct TentBillboardView: View {
    let articles: [Article]                     // snapshot, never re-queried while shown
    let onCurrentChange: (String?) -> Void      // reports the article on screen (→ session.show)
    let onTap: () -> Void
}
```
Layout per spec "Billboard view": full-bleed `AsyncImage` (`.ignoresSafeArea()`), solid-colour fallback while loading/failing/no URL (colour derived from the feed's source id hash, source name shown), bottom black gradient, source · relative time in small caps, headline bold ≈ 27 pt landscape (≈ 24 pt portrait), `lineLimit(3)`, dots capped at 7, text inside safe area. Rotation every `rotationInterval` with `.easeInOut(0.5)`; a horizontal `DragGesture` (> 40 pt) goes next/previous and restarts the timer (use a `.task(id: index)` sleep loop rather than `Timer.publish`, so a swipe restarts it). Accessibility: one combined element, label "source, headline", `accessibilityAdjustableAction` for next/previous. `onCurrentChange` fires on appear and on every index change. Does **not** mark read.

- [ ] **Step 1:** Implement both types. Add a `#Preview` with 3 in-memory articles (one without image).
- [ ] **Step 2:** `$IOS` → BUILD SUCCEEDED; full `$TEST` still green; macOS build `xcodebuild build -scheme TheNews -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO` → BUILD SUCCEEDED.
- [ ] **Step 3:** Visual check: render the preview on the iPhone 18 Pro simulator in landscape (temporary launch flag or preview snapshot), screenshot, compare with mockup A (`.superpowers/brainstorm/`). Remove any temporary hook.
- [ ] **Step 4:** Commit `feat: tent billboard view for the iPhone cover screen`.

### Task 4: Wire it in `ContentView` (hinge, overlay, idle timer, exit)

**Files:**
- Modify: `TheNews/Views/ContentView.swift` (iOS paths only)

**Interfaces:**
- Consumes: Task 1 detector, Task 2 session/setting, Task 3 view/pool; `vm.openDeepLink(articleID:context:)`; existing `feedSelection`, `preferredCompactColumn`.
- Produces: nothing for later tasks.

Wiring decisions:
- State: `@State tentDetector = TentPostureDetector()`, `@State tentSession = TentBillboardSession()`, `@State tentPool: [Article] = []`, `@Environment(\.scenePhase)`.
- Hinge: a private `observingTentHinge(_:)` helper with the exact guards of `FoldPosture.observingHinge`, mapping `context.hinge?.status` to `TentHinge` (nil → `.unknown`) and `angle` (radians, `Double`), time = `ProcessInfo.processInfo.systemUptime`. After each `ingest`, if `pendingDeadline` is set, schedule one cancellable `Task.sleep` until it, then `reevaluate`.
- On `isTent` false→true: enable `UIDevice.current.isBatteryMonitoringEnabled`, load `tentPool` via `TentBillboardPool.load` (subscribed feed ids, same rule as tvOS `subscribedFeedIDs`), then `tentSession.enterTent(... poolIsEmpty: tentPool.isEmpty)`.
- Power: `charging = batteryState == .charging || .full`; observe `UIDevice.batteryStateDidChangeNotification` and `.NSProcessInfoPowerStateDidChange`; a 30 s `Task` loop while showing calls `update` (catches the 10 min limit).
- Overlay: `.overlay { if tentSession.isShowing { TentBillboardView(...) .transition(.opacity) } }` with `.animation(.easeInOut(duration: 0.3), value: tentSession.isShowing)`, placed on the split view (above toolbars).
- Idle timer: `.onChange(of: tentSession.isShowing && scenePhase == .active, initial: true) { UIApplication.shared.isIdleTimerDisabled = $1 }`.
- Open article (shared by tap and exit): `vm.openDeepLink(articleID: id, context: modelContext)`, `feedSelection = .all`, `preferredCompactColumn = .detail` — same sequence as `handle(.article)` plus the forced reader column (spec "Leaving the tent").
- On `isTent` true→false: `if let id = tentSession.exitTent(at:) { open(id) }`, disable battery monitoring, clear `tentPool`.
- Non-iOS / no hinge: nothing observed, nothing changes.

- [ ] **Step 1:** Implement.
- [ ] **Step 2:** `$IOS`, macOS build and full `$TEST` → all green (CI also builds this file without the 27.1 SDK: confirm the `#else` branch compiles by reading the guard structure against `FoldPosture.swift`).
- [ ] **Step 3:** Simulator non-regression on iPhone Duo (folded) and iPad 11": launch, screenshot, app unchanged (no hinge tent → no overlay).
- [ ] **Step 4:** Commit `feat: show the tent billboard on the iPhone Duo cover screen`.

### Task 5: Device validation (Vincent) and docs

**Files:**
- Modify: `PLAN.md` (new phase « Duo — tente »), `TODOS.md`, `CHANGES.md`, `ARCHITECTURE_EN.md` + `ARCHITECTURE.md` (two new pure types + view), `README.md` (Features table)

- [ ] **Step 1:** Install on « iPhone iPhone » over Wi-Fi (`xcodebuild -scheme TheNewsiOS -destination 'id=00008160-001E024C0258000A' build` then `xcrun devicectl device install app` + `process launch`).
- [ ] **Step 2:** Ask Vincent to check, in order: tent landscape → billboard after ~1 s; open and close the phone normally → no flash; swipe next/previous; tap → article opens, billboard does not come back until re-tent; leave tent after > 3 s by closing → article open in reader; by opening → article open on the inner screen; screen stays on > 1 min in tent; setting « Seulement sur secteur » on battery → no billboard; pager swipe still smooth.
- [ ] **Step 3:** Fix anything reported (new failing test first when the logic is in a pure type).
- [ ] **Step 4:** Update docs; commit `docs: document the iPhone Duo tent billboard`.
- [ ] **Step 5:** Push / PR / merge only on Vincent's explicit go (H2 and the swipe fix are on the same branch history).
