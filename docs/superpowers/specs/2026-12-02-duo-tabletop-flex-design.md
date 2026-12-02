# iPhone Duo — half-folded "flex" mode (design)

Date: 2026-12-02 · Status: approved by Vincent (proposal accepted as-is) · Platform: iOS only

## Intent

Second Duo-specific project after the tent billboard. Half-folded (phone on a table, inner screen
bent in an L, hinge `partiallyOpen`, landscape ≈ 951 × 669 pt, each pane ≈ 950 × 330 pt), the
app should behave like a laptop: **the upright pane is for looking, the flat pane is for
touching.** Today only an open article knows about the crease (photo + title top, text on the flat
pane, which is read at an angle), and with nothing open the list + reader columns run straight
across the crease.

Vincent asked for a direct proposal and accepted it without changes.

## Goals

1. **Article open, half-folded:** the whole article (photo, title, text, scrolling) sits on the
   **upper pane**; the **lower pane** is a control pad:
   - ◀ previous / position (dots + "3/12") / next ▶, favourite, share, open in Safari;
   - « Aussi couvert par… » chips (cross-source coverage, `RelatedArticlesEngine`);
   - « Ensuite » : the next 3 headlines, tap to open.
2. **No article open, half-folded:** upper pane = the section's « une » (photo + big headline,
   rotating every 8 s, like the tent billboard); lower pane = the scrollable list of headlines,
   tap to open. Briefing follows the same rule with its articles.
3. Swiping between articles on the upper pane keeps working (pager), and the pad follows.

## Non-goals

- No change flat (folded, unfolded, tent), on iPad, macOS, tvOS, watchOS.
- Alerts section keeps today's half-folded behaviour (list + reader) when nothing is open.
- No new setting.

## Anti-goals

- Losing the open article or the pager page when folding / unfolding (H1 identity rule: the pager
  stays first in the detail column and its structural position never changes).
- Reintroducing a main-thread fetch/scan of all articles per swipe (the 240 ms stall).
- Text or buttons sitting on the crease (keep a ≈ 14 pt gap on each side).

## Approaches considered

1. **Split the detail column itself** (chosen): a small container in the detail column reads
   `tabletopCreaseY` and its own global frame; when the crease crosses it, it gives the pager the
   upper height and adds the pad below. The pager keeps the same structural slot (first child,
   only its frame changes), so folding never recreates it. The pad is outside the pager, so it
   does not slide away with each swipe.
2. Put the pad inside each `ArticleDetailView` page (extend today's `.tabletop` layout) — rejected:
   the pad would swipe sideways with every page change and be duplicated on the neighbour page.
3. A separate full-screen tabletop scene replacing the split view — rejected: recreates the view
   tree on every fold, losing the open article (breaks the H1 rule).

## Design

- `ReaderLayout`: in `.tabletop`, columns are `.readerOnly` whenever an article is open **or** the
  tabletop home applies (any section except Alerts); otherwise `.listAndReader` (Alerts, nothing
  open). Pure, tested.
- Upper pane article: `ArticleDetailView` gets a "short pane" hint through the environment and then
  uses its existing `.sideBySide` layout (photo left 40 %, title + text scrolling right) and hides
  its own « Aussi couvert par » section (it moves to the pad). Its old `.tabletop` layout is
  removed: the container now handles the crease.
- Pad navigation is a pure helper over the ids of `vm.orderedArticles` (stable order, all
  articles, independent of the frozen pager sequence): previous / next / position / count / next
  three. Selecting goes through `vm.select`; the pager's existing `onChange` follows.
- Related chips open the article **in the app** (same path as the tent: `openDeepLink`, scope
  `.all`, reader) — designer's call: on the pad, touching should navigate, not leave for Safari.
- Home upper pane: reuses `TentBillboardView` (rotation 8 s, swipe, tap opens), pool built with
  `TentBillboardSession.pool` from `vm.orderedArticles` already in memory (no fetch). Tap opens the
  shown article. Lower pane: compact headline rows (`ArticleRowView`), tap → `vm.select`.
- Crease geometry: same as today (`tabletopCreaseY` from `FoldPosture`, global vertical span of the
  container), 14 pt gap each side.

## Constraints

- Same CI constraint as before (Xcode 26.6, hinge API behind the existing guards; this project adds
  no new hinge code, it only consumes `tabletopCreaseY`).
- Default MainActor isolation; no new dependency.
- Validation of the half-fold is on the device (Device Hub cannot fold); simulator only checks
  non-regression flat.

## Left to the builder

Type and file names; pad styling within the sketch; number of dots; row style in the home list.
