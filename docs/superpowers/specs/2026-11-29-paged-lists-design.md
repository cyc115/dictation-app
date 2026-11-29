# Paged lists: History, Corrections, Vocabulary, Commands, Read Aloud

Mike's ask (Nov 29): long lists shouldn't scroll forever or lag. Show at most 50 rows per page. Search covers everything, not just the page in front.

## What's there today

- Every tab already searches from the toolbar (`MainWindow`'s `searches[tab]` → each view's `search`). Each view filters its whole list, so searching already ignores pages.
- Nothing limits how many rows are drawn:
  - `HistoryView` draws every dictation or command run in one `List`, grouped by day.
  - `CorrectionsView` draws every correction in a `LazyVStack`, plus the whole Waiting group.
  - `VocabularyView` draws every term in a `Form` section; the candidates already sit behind "Show all".
  - `CommandsView`: your scripts and the built-ins, in a `Form`.

## Decisions

- **50 rows per page.** One constant, `Pager.pageSize = 50`, used by every list.
- **Search first, then pages.** Filter the whole list, then page the results. Page 1 of "3 matches" is those 3. When the search changes, the list goes back to page 1.
- **Page bar** under the list, shown only when there's more than one page:
  - `‹  51–100 of 3,214  ›`;
  - the arrows are disabled at either end;
  - with a search on, "of 3,214" counts the matches.
  - Small, secondary text, in the style of the tab's existing footers. No page-number buttons, no jump-to field.
- **History groups by day after paging.** Slice the 50 first, then group them, so a day can run across two pages. Its heading shows again at the top of the next page.
- **A page stays put while its list changes underneath.** When a new dictation lands, page 2 still shows rows 51–100, now shifted by one; that's acceptable. If deletes leave the page number past the end, it clamps to the last page.
- **Jumping to a row opens its page.** In Corrections, `editing` (the pencil in History, or a waiting edit) sets the page that holds that entry before `scrollTo`. The same goes for any later "open this row" path.
- **Each tab keeps its own page** while the window is open (`@State` in each view). It resets to 1 when the app relaunches, and isn't saved.

## Where it applies

| List | Paged | Notes |
|---|---|---|
| History › Dictations | yes | slice, then `grouped(...)` |
| History › Commands | yes | same |
| Corrections | corrections list | The Waiting group stays above it, unpaged but capped at 50 shown, with "and N more" (it's a to-do pile; more than 50 means Learn is off or nothing has been accepted) |
| Vocabulary › Your terms | yes | The header keeps the total, "Your terms (412)" |
| Vocabulary › Seen in your edits | no | already behind "Show all"; also cap "Show all" at 50 with the same page bar |
| Commands › Yours | yes | Usually short; the bar won't show under 51 |
| Commands › Built-in | no | fixed and short |
| Read Aloud tab (saved readings) | yes | the same pieces, once Read Aloud is on main |

## Pieces

- `App/Pager.swift`, pure, with no SwiftUI:
  - `struct Pager { var page: Int; static let pageSize = 50 }`;
  - `func slice<T>(_ items: [T]) -> ArraySlice<T>` clamps `page` into range;
  - `pageCount(_:)`, `range(_:)` for "51–100", and `page(containing index: Int)`.
  - Unit-tested: empty, exactly 50, 51, the last partial page, clamping after deletes, and `page(containing:)`.
- `App/PageBar.swift`: the bar view. It takes `Binding<Pager>` and the total, and hides itself at one page. Accessibility ids: `<tab>.page.prev`, `<tab>.page.next`, `<tab>.page.label`.
- Each view: `@State private var pager = Pager(page: 0)`, `.onChange(of: search) { pager.page = 0 }`, then `pager.slice(filtered)` where it now uses `filtered`/`shown`/`matching`.
- **Cost of filtering.** Typing into search filters the whole list on every keystroke, as it does today. Measure that first: an `assertFaster` budget for filtering and slicing 10,000 History entries. Only if it misses do we add a debounce, and that goes to Mike first as a behavior change.

## Testing

- Unit tests: `PagerTests` (above).
- UI tests (`HostedView`, `click`), for History with 120 entries:
  - the bar reads "1–50 of 120";
  - next shows 51–100;
  - typing a search goes back to page 1 and counts the matches;
  - deleting down to 50 hides the bar.
- UI tests for Corrections: `editing` an entry on page 3 opens page 3.
- Snapshot: History page 2 with the bar, in `.png` and `.alt.png` where the overlay rule applies (it doesn't here; the window is fixed-scale).
- Perf: an `assertFaster` budget for filtering and slicing 10,000 History entries, plus building the first page's rows.

## Out of scope

- Loading History from disk a page at a time. `HistoryStore` keeps everything in memory; this change only limits what's drawn.
- Infinite scroll or "load more" (Mike asked for pages).
- Saving the page across launches.
