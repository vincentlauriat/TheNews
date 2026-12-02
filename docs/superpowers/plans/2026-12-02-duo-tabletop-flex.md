# iPhone Duo half-folded "flex" mode — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Half-folded, the upper pane shows the article (or the section's « une »), the lower pane is a touch pad (navigation, actions, related coverage, next headlines / headline list).

**Architecture:** A detail-column container splits at the crease and keeps the pager in a fixed structural slot; a pure `TabletopNavigator` computes pad navigation; `ReaderLayout` decides the tabletop columns. `ArticleDetailView` drops its own tabletop split and uses `.sideBySide` in the short upper pane.

**Tech Stack:** Swift 6.4 / SwiftUI, SwiftData, XCTest (macOS target `TheNewsTests`), XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-02-duo-tabletop-flex-design.md`

## Global Constraints

- iOS-only UI behind `#if os(iOS)`; pure types compile on every platform (no `#if os`), like `ReaderLayout.swift`.
- No new hinge code: consume `tabletopCreaseY` only. CI (Xcode 26.6) must build.
- H1 identity rule: in `ContentView`'s detail column the `ArticlePagerView` branch stays first and is never wrapped in a posture-dependent `if`; the split container must keep the pager as its first child in every posture (only frames change).
- No main-thread fetch of articles for the pad or home: use `vm.orderedArticles` (in memory) and `RelatedArticlesEngine.related` (already backgrounded).
- Crease gap 14 pt each side. Home rotation 8 s (`TentBillboardSession.rotationInterval`). « Ensuite » shows 3 headlines.
- Alerts: unchanged (list + reader half-folded when nothing open).
- Commits: conventional, English, no `Co-Authored-By` trailer. Never commit the staged tvOS icon files (commit with explicit paths).

`$TEST` = `xcodebuild test -scheme TheNews -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO`
`$IOS` = `xcodebuild build -scheme TheNewsiOS -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`
`$MAC` = `xcodebuild build -scheme TheNews -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`

## Review Focus

1. **Fold / unfold with an article open and mid-scroll** → same article, pager not recreated. Owner: Task 3 (structure) + device check.
2. **Pad "next" on the last article / "previous" on the first** → button disabled, no crash. Owner: Task 1 tests `testFirstHasNoPrevious`, `testLastHasNoNext`.
3. **Selected article not in `orderedArticles`** (opened from a related chip or a notification with a narrower scope) → pad shows no position, prev/next disabled, no crash. Owner: Task 1 test `testUnknownCurrentGivesEmptyNavigation`.
4. **Empty section half-folded, nothing open** → home shows the usual empty state, no blank billboard. Owner: Task 3.
5. **Alerts half-folded** → unchanged list + reader. Owner: Task 1 test `testTabletopAlertsKeepsListAndReader`.

---

### Task 1: Pure logic — `ReaderLayout` tabletop columns + `TabletopNavigator`

**Files:**
- Modify: `TheNews/Views/ReaderLayout.swift` (`columns(for:…)`)
- Create: `TheNews/Views/TabletopNavigator.swift`
- Modify: `TheNewsTests/ReaderLayoutTests.swift` (lines 48–49, 117–118 + new test)
- Create: `TheNewsTests/TabletopNavigatorTests.swift`

**Interfaces:**
- Produces:
```swift
// ReaderLayout
static func columns(for posture: Posture, wantsPage: Bool = false, wantsTabletopHome: Bool = false,
                    windowWidth: CGFloat, hasSelection: Bool) -> Columns?
// .tabletop: (hasSelection || wantsTabletopHome) ? .readerOnly : .listAndReader
static func showsTabletopHome(posture: Posture, isAlerts: Bool, hasSelection: Bool) -> Bool
// posture == .tabletop && !isAlerts && !hasSelection

struct TabletopNavigator: Equatable {
    static let upcomingCount = 3
    let previous: String?, next: String?
    let position: Int?          // 1-based, nil if current not found
    let count: Int
    let upcoming: [String]      // up to 3 ids after current
    init(ids: [String], current: String?)
}
```

- [ ] **Step 1: Write the failing tests.** Update the two existing tabletop "no selection" assertions: with `wantsTabletopHome: true` → `.readerOnly`; default (`false`) → `.listAndReader` (unchanged). Add:
```swift
func testTabletopAlertsKeepsListAndReader() {
    XCTAssertFalse(L.showsTabletopHome(posture: .tabletop, isAlerts: true, hasSelection: false))
    XCTAssertEqual(L.columns(for: .tabletop, wantsTabletopHome: false, windowWidth: 951, hasSelection: false), .listAndReader)
}
func testTabletopHomeOnlyHalfFoldedWithoutSelection() {
    XCTAssertTrue(L.showsTabletopHome(posture: .tabletop, isAlerts: false, hasSelection: false))
    XCTAssertFalse(L.showsTabletopHome(posture: .tabletop, isAlerts: false, hasSelection: true))
    XCTAssertFalse(L.showsTabletopHome(posture: .unfolded, isAlerts: false, hasSelection: false))
}
```
`TabletopNavigatorTests` (ids `["a","b","c","d","e"]`): `testMiddle` (current "c": prev "b", next "d", position 3, count 5, upcoming ["d","e"]); `testFirstHasNoPrevious` ("a": prev nil, upcoming ["b","c","d"]); `testLastHasNoNext` ("e": next nil, upcoming []); `testUnknownCurrentGivesEmptyNavigation` ("z" and nil: prev/next/position nil, upcoming [], count 5).
- [ ] **Step 2:** `$TEST -only-testing:TheNewsTests/ReaderLayoutTests -only-testing:TheNewsTests/TabletopNavigatorTests` → FAIL.
- [ ] **Step 3:** Implement (French header comments like the neighbours). `xcodegen generate`.
- [ ] **Step 4:** Same command → PASS; full `$TEST` green.
- [ ] **Step 5:** Commit `feat: tabletop columns and pad navigation logic for the iPhone Duo`.

### Task 2: Upper-pane article + control pad view

**Files:**
- Modify: `TheNews/Views/ArticleDetailView.swift` (remove `.tabletop` layout case and its crease computation; add short-pane hint; hide `relatedSection` in short pane)
- Create: `TheNews/Views/TabletopPadView.swift` (`#if os(iOS)`)

**Interfaces:**
- Consumes: `TabletopNavigator`, `RelatedArticlesEngine.related(to:context:)`, `vm.orderedArticles`, `vm.select(_:)`.
- Produces:
```swift
extension EnvironmentValues { var readerInShortPane: Bool }   // default false; ArticleDetailView → .sideBySide when true
struct TabletopPadView: View {
    @Bindable var vm: FeedViewModel
    let article: Article
    let onOpenAnywhere: (String) -> Void   // related chips → ContentView (openDeepLink + reader)
}
```
Pad layout (rows, 14 pt from crease): row 1 `◀` / dots (≤ 7) + "3/12" / `▶`, then favourite toggle (same code as `ArticleDetailView` lines ~220), `ShareLink(item: article.link)`, Safari (`openURL(article.link)`); row 2 « Aussi couvert par » chips (source name, tap → `onOpenAnywhere(id)`), computed with `.task(id: article.id)`; row 3 « Ensuite » up to 3 headlines, tap → `vm.select`. Prev/next disabled when nil. Scrolls vertically if it overflows. New strings FR/EN in `Strings.swift` if needed (« Ensuite » / "Up next"; reuse existing keys for favourite, share, related header when they exist).

- [ ] **Step 1:** Implement; keep `.column` and `.sideBySide` behaviour identical when the hint is false and no crease logic remains in the detail view.
- [ ] **Step 2:** `$IOS`, `$MAC`, full `$TEST` → green.
- [ ] **Step 3:** Commit `feat: control pad for the half-folded iPhone Duo`.

### Task 3: Split container, home, and `ContentView` wiring

**Files:**
- Create: `TheNews/Views/TabletopSplitView.swift` (`#if os(iOS)`), containing the split container and `TabletopHomeView`
- Modify: `TheNews/Views/ContentView.swift` (detail column, `columns` call with `wantsTabletopHome`)

**Interfaces:**
- Consumes: Task 1 `showsTabletopHome`, `columns(…wantsTabletopHome:)`; Task 2 `TabletopPadView`, `readerInShortPane`; `TentBillboardView(articles:onCurrentChange:onTap:)`; `TentBillboardSession.pool`; existing `openTentArticle(_:)` in `ContentView` (rename to `openArticleAnywhere(_:)`, used by tent and pad).
- Produces:
```swift
struct TabletopSplit<Upper: View, Lower: View>: View {
    // reads \.tabletopCreaseY + own global vertical span; when the crease crosses it:
    // VStack { upper.frame(height: top - 14) ; lower.frame(height: bottom - 14) } (gap 14 each side)
    // otherwise: VStack { upper (full) } — upper ALWAYS first child, lower only added below.
    // Publishes isSplit to callers via a Binding<Bool> or closure (builder's call).
}
struct TabletopHomeView: View { @Bindable var vm: FeedViewModel; let onOpen: (String) -> Void }
```
Detail column (keep the pager branch first):
```
if vm.selectedArticle != nil {
    TabletopSplit { ArticlePagerView(vm: vm).environment(\.readerInShortPane, isSplit) …existing toolbar… }
                  lower: { TabletopPadView(vm: vm, article: selected, onOpenAnywhere: openArticleAnywhere) }
} else if showsPage { …unchanged… }
else if showsTabletopHome { TabletopHomeView(vm: vm, onOpen: openArticleAnywhere) }
else { EmptySelectionView() }
```
`TabletopHomeView`: itself a `TabletopSplit`; upper `TentBillboardView` with pool `TentBillboardSession.pool(vm.orderedArticles.map { ($0.id, $0.imageURL != nil) })` mapped back to articles (recomputed `onChange(of: vm.articles.count)` / on appear, not per frame); empty pool → `ContentUnavailableView` instead of the billboard; lower `List` of `ArticleRowView` for `vm.orderedArticles`, tap → `vm.select`.

- [ ] **Step 1:** Implement.
- [ ] **Step 2:** `$IOS`, `$MAC`, full `$TEST` → green.
- [ ] **Step 3:** Simulator non-regression (flat): iPhone Duo folded and iPad 11" portrait — build, install, launch, `xcrun simctl io <udid> screenshot` (`--display=1` for the Duo cover screen); list/reader unchanged, no pad visible.
- [ ] **Step 4:** Commit `feat: half-folded flex mode for the iPhone Duo`.

### Task 4: Device validation (Vincent) and docs

- [ ] **Step 1:** Install on « iPhone iPhone » (`00008160-001E024C0258000A`) over Wi-Fi.
- [ ] **Step 2:** Vincent checks: half-fold with an article (article on the upper pane, pad below, nothing on the crease); prev/next and swipe stay in sync; favourite / share / Safari; a related chip opens in the app; « Ensuite »; half-fold with nothing open (« une » rotating, list below, tap opens); Briefing; Alerts unchanged; fold / unfold mid-article keeps the article; pager swipe still smooth.
- [ ] **Step 3:** Fix reports (failing test first when the logic is pure).
- [ ] **Step 4:** Update `ARCHITECTURE.md` (Duo section), `README.md` (Duo row), `PLAN.md` (H5), `TODOS.md`, `CHANGES.md`; commit `docs: document the half-folded flex mode`.
