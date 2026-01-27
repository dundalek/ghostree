
Use flat rules when show-tree-tab-panel option is never, tree rules otherwise.

Invariant: Order of tabs in horizontal tabbar always matches the order of visible tabs in the vertical sidebar (pre-order traversal - parent always before children).

## Closing tabs

Closing flat mode
- Match existing Ghostty behavior, no tree-specific confirmation.
- `confirm-close-surface` config still applies for process detection.
- Children of closed tab are re-parented to grandparent via change listener.

Closing tree mode
- When a tab has no children close it without tree-specific confirmation.
- When a tab has children, show confirmation dialog ("Close Tab and Children?"), closing will close the tab including all descendants.

Closing tabs entrypoints:
- tabbar - clicking close button on tabbar, we get signal from tabview and then re-parent according to flat mode rules
- panel - clicking button in panel, always tree mode
- action - from command palette or keybinding
    - Close Tab (single) - detect if in tree mode or flat mode, to avoid duplicate implementation in flat mode use tabview API directly and re-parenting will be handled by the signal listener
    - Close Other Tabs - make current tab a root first if it's a child, then close others (children get closed, not re-parented)
    - Close Tabs to the Right - closes all tabs after current in order; from the perspective of panel it end up being like close below

## Moving tabs

Move tabs entrypoints:
- tabbar - signal from tabview, flat mode rules
- panel - moving by dragging in panel, always tree rules
- action - from command palette or keybinding - detect tree mode vs flat mode
    - Move Tab Right
    - Move Tab Left

Ideal behavior:
- tree mode: move whole tree within the same level (similarly to moving bullet in logseq outliner)
- flat mode: to preserve the consistent order property would need to walk the tree and re-parent

Actual implementation:
- tree mode: to start with simpler implementation only implement moving trees within the same parent. when at the boundaries the action will be noop
- flat mode: use existing tabview API, re-parenting listener handles it, wraps around at boundaries (Ghostty behavior)

Tree hierarchy actions:
- Indent Tab - become child of preceding sibling, noop if no preceding sibling, children stay attached
- Outdent Tab - move up one level in position after parent (parent becomes sibling, it should be placed after all descendants of the parent), noop if already root, children stay attached
- Toggle Collapse - hide/show descendants in panel view, visual only, doesn't affect close/move behavior

Cross-window operations:
- Drag to another window: same tree/flat rules as within-window
    - from tabbar: flat mode (re-parent children, transfer single tab)
    - from panel: tree mode (transfer entire subtree)
- Pop-out to new window: tree mode pops entire subtree, flat mode pops single tab
- Cycle prevention: cannot make tab a child of its own descendant, drop rejected if would create cycle

## Misc

- Close Tabs to the Left - Ghostty does not implement it, so we will not add it either
- What happens when closing last tab? - close window like original ghostty
- Focus behavior after close
    - Same as Ghostty, to the next tab, if current tab is last in order, then focus previous
    - for tree tabs we consider tabs on the same level
        - closing last child will focus previous sibling if it exists (not next sibling of a parent)
        - closing only child will focus the previous tab which is the parent
- Focus after move - stays with moved tab
- Close during collapsed state - closing collapsed parent closes all hidden children too, collapse is visual only
- Virtual expansion
  - If a descendant tab of a collapsed parent becomes active, that parent appears expanded so the active tab stays visible. The underlying collapsed state is unchanged.
  - Switching to a visible tab removes virtual expansion.
  - Collapsing a virtually-expanded (or expanded with active descendant) parent moves focus to that parent to collapse virtual expansion.
