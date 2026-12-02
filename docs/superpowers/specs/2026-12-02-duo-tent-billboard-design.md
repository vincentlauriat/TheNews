# iPhone Duo — tent-mode billboard (design)

Date: 2026-12-02 · Status: reviewed (builder check done), pending Vincent's approval · Platform: iOS only

## Intent

Vincent feels the iPhone Duo behaves "like a classic iPhone when closed and an iPad when open,
and nothing like a Duo". The postures only the Duo has (tent, half-folded) get no dedicated
experience. This first project gives the **tent** posture its own purpose: standing on a table,
the phone becomes a glanceable news billboard, like the TheNews Apple TV home screen. What should
make him look up at it: **images and headlines**.

Second project, out of scope here: rethinking the half-folded (tabletop) posture.

## What the device actually reports (measured 2026-12-02, in-app probe on Vincent's iPhone Duo)

| Situation | Screen hosting the app | `onHingeChange` status | Angle (rad) | Window (safe area) |
|---|---|---|---|---|
| Closed, in hand | cover, 466 × 678 (portrait) / 678 × 466 (landscape) | `closed` | 0 | 382 × 644 / 594 × 432 |
| **Tent** (cover screen facing the user) | cover | **`closed`** | **≈ 0.5 – 0.9** (30–50°), held for seconds | 594 × 432 landscape, 382 × 644 portrait |
| Opening beyond ≈ 100° | inner, 951 × 669 / 669 × 951 | `partiallyOpen` | > ≈ 1.8 | 867 × 635 … |
| Flat open | inner | `fullyOpen` | π | 867 × 635 |

Key facts:
- In tent, iOS keeps the app on the **cover screen** and reports the hinge as **`closed`**; only
  the angle tells tent apart from "closed in hand".
- Today the tent shows the ordinary folded-landscape UI (nothing breaks, nothing is Duo-specific).
- While closing the phone, the angle sweeps through the tent range for a fraction of a second
  (e.g. 0.63 → 0.19 → 0 within ~0.3 s), so detection must be debounced.
- The simulator (Xcode 27 Device Hub) cannot produce the tent posture: validation is on the device.

## Goals

1. Detect the tent posture reliably: hinge status `closed` **and** angle above an entry threshold,
   held for a short stability delay.
2. In tent, show a full-screen **billboard** over the app on the cover screen (chosen mockup "A ·
   L'affiche"): full-bleed article photo, dark bottom gradient, source + relative time in small
   caps, headline in large bold type (≈ 27 pt in landscape), progress dots. Readable at 1–2 m.
3. Headlines rotate automatically every **8 s**; a horizontal swipe goes to the next / previous one.
4. The screen stays awake while (and only while) the billboard is shown, within the limits of a
   user setting (see "Screen stays awake").
5. Leaving the tent (closing the phone in hand, or opening it) **opens the article that was on
   the billboard** in the normal reader (pager), on whichever screen the app lands.
6. A tap opens the article shown.

## Non-goals

- No change to the Apple TV app (`TheNewsTV/`), macOS, or watchOS.
- No change to the half-folded (tabletop) layout, the unfolded split view (H1/H2), or the folded
  landscape article layout validated earlier.
- No widget, StandBy or Live Activity.
- Articles shown on the billboard are **not** marked as read (only the one opened on exit is, by
  the normal `vm.select` path).

## Anti-goals (would be a failure even if it technically works)

- The billboard flashing up while Vincent simply closes or opens the phone.
- The phone staying awake outside the tent posture or beyond the chosen setting (battery drain), including after the app goes
  to background.
- Swipes in the pager or anywhere else regressing (the 240 ms stall fixed in `0910e56` must not
  come back: no main-thread fetch/scan of all articles on each change).
- Breaking the CI build (Xcode 26.6 SDK has no hinge API).

## Approaches considered

1. **iPhone-specific billboard plugged into the existing app** — *chosen by Vincent.* A new
   `TentBillboardView` overlays the app when tent is detected; a small pure, unit-tested type holds
   detection and rotation logic (like `ReaderLayout`). The Apple TV code stays untouched; the price
   is that the visual style mirrors `TVBillboardView` without sharing code.
2. Extract `TVBillboardView` into a component shared by tvOS and iOS — rejected: it is entangled
   with the tvOS focus engine and the card strip, and would reopen an already-validated tvOS screen
   for little gain.
3. Widget / StandBy — rejected: StandBy only runs while charging in landscape, and widgets cannot
   rotate a headline every 8 s.

## Design

### Tent detection (pure, tested)

A pure value type, e.g. `TentPostureDetector` in `TheNews/Views/` next to `ReaderLayout.swift`,
fed with `(status, angle, timestamp)` samples and returning `isTent`:

- **Enter** when status is `closed`, angle between **0.35 rad (≈ 20°)** and **1.4 rad (≈ 80°)**,
  and the angle **stable** (variation ≤ ≈ 0.1 rad) for **≥ 1 s**. *(Designer's call, from the
  builder check.)* Every normal opening passes through the tent range with status `closed`; the
  probe shows it is fast (0.71 → 1.84 rad within the same second, 18:22:05), but a slow
  two-handed opening could linger: the stability rule and the upper bound keep the billboard
  from flashing up during an opening.
- **Exit opens the article only if the billboard was visible ≥ 3 s** *(designer's call)*, so a
  brief false detection never hijacks navigation; a shorter visit just leaves the app as it was.
- **Exit** immediately when status is not `closed`, or when angle ≤ **0.17 rad (≈ 10°)**
  (hysteresis, so small wobbles around 20° do not toggle it).
- Status `unknown` / no hinge (non-Duo iPhones, iPad, older iOS) → never tent.
- The 1 s delay is implemented by re-evaluating after the delay (a sample alone may not arrive
  if the angle stays still); the builder picks the mechanism (e.g. a cancellable `Task.sleep`).

Unit tests replay sample sequences taken from the probe log: closing in hand (angle sweeps
0.63 → 0 in < 0.3 s → never tent), tent held (0.5–0.9 for > 1 s → tent), opening from tent
(`partiallyOpen` → exit), closing from tent (angle → 0 → exit).

The hinge is observed in `ContentView` (iOS) with the same guards as `FoldPosture.swift`:
`#if compiler(>=6.4)` + `if #available(iOS 27.1, *)` + `onHingeChange`.

### Billboard content

- Source: the newest articles across **subscribed feeds** (same rule as tvOS `reload()`:
  `FeedStore.articles(feedIDs:)`), **with a photo first**, capped at ~20 items; articles without a
  photo are allowed after those with one and are rendered on a solid colour background derived
  from the source, with the source name.
- Snapshot taken when the billboard appears (no live re-query while rotating; refresh the pool on
  the next tent entry). The query must not run on the main thread in a way that stalls the UI
  (cf. anti-goals); a background `ModelContext` returning ids, then a small main-context fetch, is
  the established pattern (`RelatedArticlesEngine.related`).
- Rotation every 8 s; swipe left/right = next/previous and restarts the 8 s timer. Dots show the
  position (cap the dots at ~5–7 like the mockup, the builder picks).

### Billboard view

- `TentBillboardView`, iOS only, full-screen overlay above the split view, ignoring safe areas for
  the photo; text respects safe areas.
- Landscape (594 × 432 usable): mockup A — photo full-bleed, bottom gradient, source · relative
  time, headline 2–3 lines max, dots. Portrait (382 × 644): same elements, photo filling the frame,
  text block at the bottom.
- Photo loading: `AsyncImage` like tvOS; while loading or on failure, the solid-colour fallback.
- Typography and colours follow `TVBillboardView` (visual consistency with the Apple TV).
- Appearance/disappearance animated with a short fade.
- Accessibility: the billboard is one element whose label is "source, headline"; VoiceOver users
  can swipe as with the gesture.

### Screen stays awake — user setting (decided by Vincent)

A new setting in `AppSettings` (persisted like the others, shown in the iOS settings screen, in
French and English), **"Affiche en tente"**, with three values:

1. **Default — "Toujours sur secteur, 10 min sur batterie"**: while charging, the billboard stays
   up as long as the phone is in tent; on battery it stops after **10 min** (billboard dismissed,
   idle timer back to normal, iOS may sleep the screen). Low Power Mode also stops it.
2. **"Sans limite"**: stays up as long as the phone is in tent, battery or not.
3. **"Seulement sur secteur"**: on battery, no billboard at all in tent.

`UIApplication.shared.isIdleTimerDisabled = true` only while the billboard is shown; restored to
`false` when it disappears, when the time limit ends, and when the scene leaves the foreground.
Charging state comes from `UIDevice.batteryState` (monitoring enabled only while in tent), Low
Power Mode from `ProcessInfo.isLowPowerModeEnabled` + its change notification. After the 10 min
limit, the billboard stays dismissed until the phone leaves the tent and enters it again.

### Tap on the billboard (decided by Vincent)

A tap **opens the article shown**, immediately, without changing posture (same opening path as
the exit, below). The billboard then stays **suppressed until the phone leaves the tent** and
enters it again, so it does not cover the reader at the next hinge sample; leaving the tent after
a tap must not open the article a second time. Swipes still go next/previous.

### Leaving the tent opens the article

On exit, the article currently shown is opened through the existing deep-link path
`FeedViewModel.openDeepLink(articleID:context:)` (switches to `.all`, guarantees the article is in
the pager sequence, selects it). The reader column must then be **forced**: exiting by opening the
phone changes the posture so `ReaderLayout` already shows the reader, but exiting by closing it in
hand does not (tent and closed-in-hand are the same folded posture, `applyLayout` does not run and
`preferredCompactColumn` stays on the list). Set `preferredCompactColumn = .detail` explicitly on
exit (cf. `ContentView.applyLayout`, `ReaderLayout.compactColumnAfterFolding`).
If the billboard never showed an article (empty pool), exit leaves the app where it was.

## Constraints

- iOS 27.1 hinge API only behind `#if compiler(>=6.4)` + `#available(iOS 27.1, *)`; CI (Xcode 26.6)
  must still build.
- Default MainActor isolation in this project: background work needs explicit `nonisolated` /
  `Task.detached`, as in `RelatedArticlesEngine` and `FeedsSidebarView`.
- No new dependency.
- Verification: unit tests for the detector; iOS + macOS builds; tests from the CI-equivalent
  unsigned run; final validation by Vincent on the device (the simulator cannot do tent).

## Left to the builder

File names and type names; exact debounce mechanism; colour derivation for no-photo articles;
exact font sizes within the stated intent; how the overlay is attached in `ContentView`.

## Housekeeping

- The temporary `TentProbe` lives only on branch `spike/tent-probe` and is never committed; the
  feature branch starts from the branch holding H2 + the swipe fix (or `main` once they are merged).
- Update `PLAN.md` (new phase), `TODOS.md`, `CHANGES.md`, `ARCHITECTURE*.md`, `README.md` when it
  ships.
