# Sidebar tabs share one NavigationSplitView

**Status:** Accepted (2026-10-02).

Projects, Notes and Passwords are ONE `NavigationSplitView` (`ContentView.sidebarTabs`). Its sidebar column and its detail column each stack the three tabs' views (`ContentView.layer(_:)`: opacity + hit-testing, same as the tab ZStack). A tab never gets a split view of its own. The main window must contain exactly one `NavigationSplitView`, and that applies to sidebar-less tabs and detail panes too.

## Symptoms: you are looking at this bug if

- On a sidebar tab other than Projects, the sidebar button (the `sidebar.left` icon in the title bar) sits **just outside** the sidebar instead of in the sidebar's top-right corner.
- Clicking that button **does not collapse the sidebar**. The icon jumps to the far right of the title bar, or next to the traffic lights, and the sidebar stays put.
- After a relaunch, a sidebar comes back collapsed although it was only collapsed on **another** tab.
- In every case, Projects works perfectly.

## Cause

- **One toolbar, one toggle.** The window has a single `NSToolbar`. SwiftUI's `NavigationSplitView` puts two items in it:
  - its toggle, `com.apple.SwiftUI.navigationSplitView.toggleSidebar`;
  - an `NSTrackingSeparatorToolbarItem` (`com.apple.SwiftUI.splitViewSeparator-0`) whose `splitView` is the split view it follows.

  Both identifiers are fixed, so a window can carry only one of each. They go to the **first** split view mounted.
- **The tab ZStack keeps every split view alive.** It keeps every tab mounted (opacity 0, never torn down), so with one split view per tab, all of them were in the window at once. The toolbar stayed bound to Projects' split view on every tab.
- **What the probe showed.** On Notes, the tracking separator's `splitView` was the Projects one. Pressing the toggle collapsed the Projects split view (arranged widths `308c,1623`) and left the Notes split at `308,1623`. Because the button lives in the toolbar, its placement follows the Projects split view and not the visible sidebar. That is why it sat outside the Notes sidebar.
- **One shared autosave key.** Every split view in the window saves under the same key: `NSSplitView Subview Frames <window>-1-AppWindow-1, SidebarNavigationSplitView` in the app's defaults. Collapsing one tab restored all of them collapsed.

## Fix

- **One split view for the sidebar tabs** (`ContentView.sidebarTabs`). There is one toggle and one tracking separator, so the system button always acts on the sidebar on screen. Its placement is identical to Projects': inside the sidebar's top-right corner while open, next to the traffic lights while collapsed.
- **`sidebarTab`** is the tab the split view shows: the current tab, or the last sidebar tab while a sidebar-less tab is up. Leaving for Pull Requests and coming back therefore never flips the sidebar.
- **Per-tab collapsed state** is `AppState.collapsedSidebarTabs`, persisted in `UserDefaults` under `collapsedSidebarTabs`. It is wired through the split view's `columnVisibility` binding: `.detailOnly` means collapsed, anything else means shown. The binding swaps per tab, so each tab comes back the way it was left. It also overrides the shared autosave entry.
- **Column width.** `AppTab.sidebarWidth` gives each tab its own min / ideal / max constraints. The physical width is shared, so it is the one trade-off of this design.

### Adding a sidebar tab

1. Return `true` for the new case in `AppTab.hasSidebar` (`ContentView.swift`), and give it a `sidebarWidth` if the default doesn't fit.
2. Add `layer(.newTab) { NewSidebar() }` to the sidebar ZStack and `layer(.newTab) { NewDetail() }` to the detail ZStack in `sidebarTabs`.
3. Do **not** wrap the tab in its own `NavigationSplitView`.

## What did not work (don't retry these)

- **`.toolbar(removing: .sidebarToggle)` on the `NavigationSplitView` itself** has no effect: the toggle still shows. It was on every per-tab split view while the bug happened.
- **Per-tab removal**, as `.toolbar(removing: isCurrent ? nil : .sidebarToggle)` on each sidebar column. The toolbar vanished entirely (`window.toolbar == nil`) and no tab had a toggle. SwiftUI adds the toggle only when it first builds the toolbar and never re-adds it once removed.
- **`.toolbar(.hidden, for: .windowToolbar)` on sidebar-less tabs** has no effect: the toolbar view and the toggle stay visible.
- **Mounting only the current tab's split view** was rejected without trying. It tears down the hidden tabs' `@State`, which the ZStack exists to keep (see `ContentView`'s doc comment). Notes' sidebar also installs the ⇧⌥Space hotkey on appear.

## The toggle on sidebar-less tabs (fixed 2026-10-27)

The toggle used to show on the sidebar-less tabs too (Pull Requests, Servers, Assistant, Audio), where it folded the hidden split view for `sidebarTab`. `Windows/SidebarToggleVisibility` (a zero-size probe in `ContentView`) now sets `NSToolbarItem.isHidden` on the toggle while the current tab has no sidebar: hidden, never removed, since SwiftUI never re-adds a removed toggle. SwiftUI rebuilds the toolbar's items when the tabs' toolbar content changes, and a rebuilt toggle comes in unhidden, so the probe re-applies on `NSToolbar.willAddItemNotification` and on the next run-loop turn after every tab change. Checked in the `OrchestratorTest` bundle: hidden on Pull Requests and Audio (also after coming from Projects), shown and working on Projects.

## How to diagnose it again

- **Screenshots may not be available.** Screen capture and synthetic clicks need TCC grants that an agent's shell may not have: `CGPreflightScreenCaptureAccess` / `CGPreflightPostEventAccess` can return false.
- **Inspect from inside the app instead.** Do it in the `OrchestratorTest` bundle (`make test-app`), never the live app, with a temporary probe file that you delete afterwards. It listens on `DistributedNotificationCenter` and, on demand:
  - **Dumps the window's state:**
    - `window.toolbar?.items`: identifiers, `view` frames, and the `NSTrackingSeparatorToolbarItem.splitView` identity.
    - Every `NSSplitView` in the theme frame: identity and `arrangedSubviews` widths, with a `c` suffix when `isSubviewCollapsed`.
    - `window.firstResponder` and its responder chain.
  - **Presses the toggle:** builds `NSEvent.mouseEvent` down/up at the centre of the toggle item's view and passes them to `window.sendEvent`.
  - **Switches tabs:** `performActionForItem` on the View menu's tab items.
- **Read the dump this way.** More than one `NSSplitView` in the window, or a tracking separator whose split view isn't the visible tab's, means this bug is back.
- **Snapshots:** `cacheDisplay(in:to:)` of the theme frame works for layout, but draws Liquid Glass as flat white.
