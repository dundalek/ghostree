const std = @import("std");
const adw = @import("adw");
const gobject = @import("gobject");
const gtk = @import("gtk");

const configpkg = @import("../../../config.zig");
const Tab = @import("../class/tab.zig").Tab;
const Application = @import("../class/application.zig").Application;
const CloseConfirmationDialog = @import("../class/close_confirmation_dialog.zig").CloseConfirmationDialog;

const log = std.log.scoped(.gtk_ghostty_window);

/// GObject data key set on TabView during programmatic reorders
/// to suppress the pagesItemsChanged handler.
pub const reorder_suppress_key = "ghostty-suppress-reorder";

// =============================================================================
// Queries
// =============================================================================

/// Check if a tab has any children in the tree hierarchy.
pub fn hasChildren(tab: *Tab, tab_view: *adw.TabView) bool {
    const my_page = tab_view.getPage(tab.as(gtk.Widget));
    const n: usize = @intCast(tab_view.getNPages());
    for (0..n) |i| {
        const page = tab_view.getNthPage(@intCast(i));
        const child_tab = gobject.ext.cast(Tab, page.getChild()) orelse continue;
        if (child_tab.getParentTabPage() == my_page) return true;
    }
    return false;
}

/// Get all direct children of a tab in the tree hierarchy.
/// Caller must free the returned slice with the same allocator.
pub fn getChildren(tab: *Tab, tab_view: *adw.TabView, allocator: std.mem.Allocator) error{OutOfMemory}![]const *Tab {
    const my_page = tab_view.getPage(tab.as(gtk.Widget));
    return getChildrenOfPage(my_page, tab_view, allocator);
}

/// Get all direct children of a given page in the tree hierarchy.
pub fn getChildrenOfPage(parent_page: *adw.TabPage, tab_view: *adw.TabView, allocator: std.mem.Allocator) error{OutOfMemory}![]const *Tab {
    var children: std.ArrayListUnmanaged(*Tab) = .empty;
    errdefer children.deinit(allocator);

    const n: usize = @intCast(tab_view.getNPages());
    for (0..n) |i| {
        const page = tab_view.getNthPage(@intCast(i));
        const child_tab = gobject.ext.cast(Tab, page.getChild()) orelse continue;
        if (child_tab.getParentTabPage() == parent_page) {
            try children.append(allocator, child_tab);
        }
    }
    return children.toOwnedSlice(allocator);
}

/// Get the depth of a tab in the tree hierarchy (0 = root level).
pub fn getDepth(tab: *Tab) u32 {
    var depth: u32 = 0;
    var current_page = tab.getParentTabPage();
    while (current_page) |page| {
        depth += 1;
        const parent_tab = gobject.ext.cast(Tab, page.getChild()) orelse break;
        current_page = parent_tab.getParentTabPage();
    }
    return depth;
}

/// Recursively collect all descendant pages of the given parent page.
pub fn collectDescendants(
    tab_view: *adw.TabView,
    parent_page: *adw.TabPage,
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(*adw.TabPage),
) void {
    const n = tab_view.getNPages();
    var i: c_int = 0;
    while (i < n) : (i += 1) {
        const child_page = tab_view.getNthPage(i);
        const child_tab = gobject.ext.cast(Tab, child_page.getChild()) orelse continue;
        if (child_tab.getParentTabPage() == parent_page) {
            out.append(allocator, child_page) catch |err| {
                log.warn("OOM collecting descendant tab, child may be orphaned: {}", .{err});
                continue;
            };
            collectDescendants(tab_view, child_page, allocator, out);
        }
    }
}

/// Check if target_page is the same as or a descendant of ancestor_page.
/// Returns true if dropping ancestor_page onto target_page would create a cycle.
pub fn wouldCreateCycle(ancestor_page: *adw.TabPage, target_page: *adw.TabPage) bool {
    if (target_page == ancestor_page) return true;

    const target_tab = gobject.ext.cast(Tab, target_page.getChild()) orelse return false;
    var current_parent: ?*adw.TabPage = target_tab.getParentTabPage();
    while (current_parent) |parent| {
        if (parent == ancestor_page) return true;
        const parent_tab = gobject.ext.cast(Tab, parent.getChild()) orelse break;
        current_parent = parent_tab.getParentTabPage();
    }
    return false;
}

/// Check if page is a descendant of ancestor_page in the tree hierarchy.
pub fn isDescendantOf(page: *adw.TabPage, ancestor_page: *adw.TabPage) bool {
    const tab = gobject.ext.cast(Tab, page.getChild()) orelse return false;
    var current_parent: ?*adw.TabPage = tab.getParentTabPage();
    while (current_parent) |parent| {
        if (parent == ancestor_page) return true;
        const parent_tab = gobject.ext.cast(Tab, parent.getChild()) orelse break;
        current_parent = parent_tab.getParentTabPage();
    }
    return false;
}

/// Whether the tree panel should auto-hide based on config value.
pub fn treePanelAutohide(show: configpkg.WindowShowTabBar) bool {
    return switch (show) {
        .auto => true,
        .always => false,
        .never => true,
    };
}

/// Whether the tree panel should be visible based on config value.
pub fn treePanelVisible(show: configpkg.WindowShowTabBar) bool {
    return switch (show) {
        .always, .auto => true,
        .never => false,
    };
}

// =============================================================================
// Mutations
// =============================================================================

/// Set up a newly created tab page as a child of the given parent page.
pub fn setNewChildTabParent(new_page: *adw.TabPage, parent_page: *adw.TabPage) void {
    const new_tab = gobject.ext.cast(Tab, new_page.getChild()) orelse return;
    new_tab.setParentTabPage(parent_page);
}

/// Make a newly created tab inherit the tree parent of the current tab (sibling).
pub fn inheritTreeParent(new_tab: *Tab, current_page: ?*adw.TabPage) void {
    const cp = current_page orelse return;
    const current_tab = gobject.ext.cast(Tab, cp.getChild()) orelse return;
    new_tab.setParentTabPage(current_tab.getParentTabPage());
}

/// Outdent the currently selected tab up one level in the tree hierarchy.
/// Returns true if the tab was outdented.
pub fn outdentSelectedTab(tab_view: *adw.TabView) bool {
    const current_page = tab_view.getSelectedPage() orelse return false;
    const tab = gobject.ext.cast(Tab, current_page.getChild()) orelse return false;

    const parent_page = tab.getParentTabPage() orelse return false;

    const grandparent_page = if (gobject.ext.cast(Tab, parent_page.getChild())) |parent_tab|
        parent_tab.getParentTabPage()
    else
        null;

    // Find the position after the old parent's entire subtree
    const target_pos = findSubtreeEnd(tab_view, parent_page);

    tab.setParentTabPage(grandparent_page);

    // Reorder to maintain invariant: parent before children in flat order
    reorderSubtree(tab_view, current_page, tab, target_pos);
    return true;
}

/// Find the flat position after the last descendant of the given page.
fn findSubtreeEnd(tab_view: *adw.TabView, root_page: *adw.TabPage) c_int {
    const allocator = Application.default().allocator();

    var descendants: std.ArrayListUnmanaged(*adw.TabPage) = .empty;
    defer descendants.deinit(allocator);
    collectDescendants(tab_view, root_page, allocator, &descendants);

    // Find the maximum position among root and all descendants
    var max_pos = tab_view.getPagePosition(root_page);
    for (descendants.items) |desc| {
        const pos = tab_view.getPagePosition(desc);
        if (pos > max_pos) max_pos = pos;
    }

    return max_pos + 1;
}

/// Indent the currently selected tab to become a child of its preceding sibling.
/// Returns true if the tab was indented.
pub fn indentSelectedTab(tab_view: *adw.TabView) bool {
    const current_page = tab_view.getSelectedPage() orelse return false;
    const tab = gobject.ext.cast(Tab, current_page.getChild()) orelse return false;
    const current_parent = tab.getParentTabPage();

    const position = tab_view.getPagePosition(current_page);
    const pos: usize = @intCast(position);
    const prev_sibling = for (0..pos) |i| {
        const page = tab_view.getNthPage(@intCast(pos - 1 - i));
        const sibling_tab = gobject.ext.cast(Tab, page.getChild()) orelse continue;
        if (sibling_tab.getParentTabPage() == current_parent) break page;
    } else return false;

    tab.setParentTabPage(prev_sibling);
    return true;
}

/// Toggle the collapsed state of the currently selected tab.
pub fn toggleSelectedTabCollapse(tab_view: *adw.TabView) void {
    const page = tab_view.getSelectedPage() orelse return;
    const tab = gobject.ext.cast(Tab, page.getChild()) orelse return;
    tab.setCollapsed(!tab.getCollapsed());
}

/// Adjust tree parent pointers before a tab move (reorder).
/// Reparents children to the tab's current parent, then returns the
/// new parent the moved tab should adopt at its destination.
pub fn prepareMoveTab(tab: *Tab, tab_view: *adw.TabView, desired_pos: c_int) ?*adw.TabPage {
    const grandparent = tab.getParentTabPage();
    const allocator = Application.default().allocator();
    const children = getChildren(tab, tab_view, allocator) catch |err| blk: {
        log.warn("out of memory collecting children before move; some children may not be reparented: {}", .{err});
        break :blk &.{};
    };
    defer allocator.free(children);
    for (children) |child| {
        child.setParentTabPage(grandparent);
    }

    const dest_page = tab_view.getNthPage(desired_pos);
    return if (gobject.ext.cast(Tab, dest_page.getChild())) |dest_tab|
        dest_tab.getParentTabPage()
    else
        null;
}

/// Suppress the pagesItemsChanged handler during a programmatic reorder.
pub fn suppressReorder(tab_view: *adw.TabView) void {
    const sentinel: *anyopaque = @ptrFromInt(@as(usize, 1));
    tab_view.as(gobject.Object).setData(reorder_suppress_key, sentinel);
}

/// Unsuppress the pagesItemsChanged handler after a programmatic reorder.
pub fn unsuppressReorder(tab_view: *adw.TabView) void {
    tab_view.as(gobject.Object).setData(reorder_suppress_key, null);
}

/// Re-parent children of a detached page to its parent (grandparent promotion).
/// Called from tabViewPageDetached when a tab is removed without tree transfer.
pub fn reparentChildrenOnDetach(tab_view: *adw.TabView, page: *adw.TabPage, tab: *Tab) void {
    const grandparent_page = tab.getParentTabPage();
    const n = tab_view.getNPages();
    var i: c_int = 0;
    while (i < n) : (i += 1) {
        const child_page = tab_view.getNthPage(i);
        const child_tab = gobject.ext.cast(Tab, child_page.getChild()) orelse continue;
        if (child_tab.getParentTabPage() == page) {
            child_tab.setParentTabPage(grandparent_page);
        }
    }
    tab.setParentTabPage(null);
}

/// Handle a pages-model items-changed signal to detect tab bar drag reorders.
/// Updates tree parent pointers so the sidebar stays in sync.
pub fn handlePagesReorder(tab_view: *adw.TabView) void {
    // Skip during our own programmatic reorders
    if (tab_view.as(gobject.Object).getData(reorder_suppress_key) != null) return;

    const page = tab_view.getSelectedPage() orelse return;
    const tab = gobject.ext.cast(Tab, page.getChild()) orelse return;

    const old_parent = tab.getParentTabPage();

    const allocator = Application.default().allocator();
    const children = getChildren(tab, tab_view, allocator) catch |err| {
        log.warn("out of memory collecting children on reorder; tree parents may be out of sync: {}", .{err});
        return;
    };
    defer allocator.free(children);
    for (children) |child| {
        child.setParentTabPage(old_parent);
    }

    const pos = tab_view.getPagePosition(page);
    const n = tab_view.getNPages();
    const neighbor_pos: c_int = if (pos > 0) pos - 1 else if (n > 1) 1 else -1;
    const new_parent = if (neighbor_pos >= 0 and neighbor_pos < n) blk: {
        const neighbor_page = tab_view.getNthPage(neighbor_pos);
        break :blk if (gobject.ext.cast(Tab, neighbor_page.getChild())) |nt|
            nt.getParentTabPage()
        else
            null;
    } else null;

    tab.setParentTabPage(new_parent);
}

/// Close a tab and all its descendants recursively.
/// Collects all descendant pages, then closes them in reverse order
/// (deepest children first) to avoid issues with parent references.
/// Marks tabs for force close so tabViewClosePage skips confirmation.
pub fn closeWithChildren(tab: *Tab, tab_view: *adw.TabView, page: *adw.TabPage) void {
    const allocator = Application.default().allocator();

    var descendants: std.ArrayListUnmanaged(*adw.TabPage) = .empty;
    defer descendants.deinit(allocator);

    collectDescendants(tab_view, page, allocator, &descendants);

    for (descendants.items) |desc_page| {
        if (gobject.ext.cast(Tab, desc_page.getChild())) |desc_tab| {
            desc_tab.setForceClose(true);
        }
    }
    tab.setForceClose(true);

    // Children before parents in reverse order to avoid dangling parent references
    var i = descendants.items.len;
    while (i > 0) {
        i -= 1;
        tab_view.closePage(descendants.items[i]);
    }

    tab_view.closePage(page);
}

const close_with_children_page_key = "ghostty-close-with-children-page";

/// Close a page, confirming first if it has children in the tree.
/// If the page's tab has children, presents a `.tab_with_children`
/// confirmation dialog and closes the whole subtree on confirm.
/// Otherwise closes the single page immediately.
pub fn confirmAndCloseWithChildren(tab_view: *adw.TabView, page: *adw.TabPage) void {
    const tab = gobject.ext.cast(Tab, page.getChild()) orelse {
        tab_view.closePage(page);
        return;
    };

    if (!hasChildren(tab, tab_view)) {
        tab_view.closePage(page);
        return;
    }

    const dialog: *CloseConfirmationDialog = .new(.tab_with_children);
    _ = CloseConfirmationDialog.signals.@"close-request".connect(
        dialog,
        *adw.TabView,
        confirmCloseWithChildren,
        tab_view,
        .{},
    );
    // Stash the page on the dialog so the confirm callback can recover it.
    dialog.as(gobject.Object).setData(close_with_children_page_key, page);
    dialog.present(tab.as(gtk.Widget));
}

fn confirmCloseWithChildren(
    dialog: *CloseConfirmationDialog,
    tab_view: *adw.TabView,
) callconv(.c) void {
    const page_ptr = dialog.as(gobject.Object).getData(close_with_children_page_key) orelse return;
    const page: *adw.TabPage = @ptrCast(@alignCast(page_ptr));

    const tab = gobject.ext.cast(Tab, page.getChild()) orelse {
        tab_view.closePage(page);
        return;
    };
    closeWithChildren(tab, tab_view, page);
}

/// Transfer a tab and all its descendants from source_view to target_view.
/// Marks all pages for tree transfer (suppressing re-parenting in page-detached),
/// transfers them in pre-order, then restores parent pointers.
pub fn transferTreeToView(
    source_view: *adw.TabView,
    target_view: *adw.TabView,
    root_page: *adw.TabPage,
    position: c_int,
) void {
    const root_tab = gobject.ext.cast(Tab, root_page.getChild()) orelse {
        source_view.transferPage(root_page, target_view, position);
        return;
    };

    const allocator = Application.default().allocator();

    // Collect all descendants in pre-order (parent before children)
    var descendants: std.ArrayListUnmanaged(*adw.TabPage) = .empty;
    defer descendants.deinit(allocator);
    collectDescendants(source_view, root_page, allocator, &descendants);

    // Parent pointers get cleared by page-detached during transfer,
    // so save and restore them from this mapping.
    const ParentEntry = struct { page: *adw.TabPage, parent: *adw.TabPage };
    var parent_map: std.ArrayListUnmanaged(ParentEntry) = .empty;
    defer parent_map.deinit(allocator);
    for (descendants.items) |desc_page| {
        const desc_tab = gobject.ext.cast(Tab, desc_page.getChild()) orelse continue;
        if (desc_tab.getParentTabPage()) |parent_page| {
            parent_map.append(allocator, .{ .page = desc_page, .parent = parent_page }) catch |err| {
                log.warn("out of memory saving parent pointers for transfer; a tab's parent may not be restored: {}", .{err});
                continue;
            };
        }
    }

    // Mark all tabs for tree transfer
    root_tab.setTreeTransfer(true);
    for (descendants.items) |desc_page| {
        if (gobject.ext.cast(Tab, desc_page.getChild())) |desc_tab| {
            desc_tab.setTreeTransfer(true);
        }
    }

    // Transfer root page first
    source_view.transferPage(root_page, target_view, position);

    // Transfer descendants in pre-order after root
    for (descendants.items, 1..) |desc_page, i| {
        source_view.transferPage(desc_page, target_view, position + @as(c_int, @intCast(i)));
    }

    // Restore parent pointers: root becomes root-level in target,
    // descendants keep their original parent relationships
    root_tab.setParentTabPage(null);
    for (parent_map.items) |entry| {
        const desc_tab = gobject.ext.cast(Tab, entry.page.getChild()) orelse continue;
        desc_tab.setParentTabPage(entry.parent);
    }
}

/// Reorder a page and all its descendants to consecutive flat positions.
/// Builds the desired page order by removing the subtree from the current
/// flat order, then reinserting it at the target position. Applies the
/// result left-to-right so earlier positions are stable as later ones move.
pub fn reorderSubtree(
    view: *adw.TabView,
    page: *adw.TabPage,
    dragged_tab: ?*Tab,
    target_pos: c_int,
) void {
    const allocator = Application.default().allocator();
    const n: usize = @intCast(view.getNPages());
    if (n <= 1) return;

    // Build subtree list in pre-order: [root, desc1, desc2, ...]
    var subtree: std.ArrayListUnmanaged(*adw.TabPage) = .empty;
    defer subtree.deinit(allocator);
    subtree.append(allocator, page) catch |err| {
        log.warn("out of memory building subtree; reorder aborted, tab order may be inconsistent: {}", .{err});
        return;
    };
    if (dragged_tab != null) {
        collectDescendants(view, page, allocator, &subtree);
    }

    // Build set for O(1) membership test
    var subtree_set: std.AutoHashMapUnmanaged(*adw.TabPage, void) = .empty;
    defer subtree_set.deinit(allocator);
    for (subtree.items) |p| {
        subtree_set.put(allocator, p, {}) catch |err| {
            log.warn("out of memory building subtree set; tab order may be inconsistent: {}", .{err});
        };
    }

    // Snapshot all pages in current flat order
    var all_pages: std.ArrayListUnmanaged(*adw.TabPage) = .empty;
    defer all_pages.deinit(allocator);
    all_pages.ensureTotalCapacity(allocator, n) catch |err| {
        log.warn("out of memory snapshotting pages; reorder aborted, tab order may be inconsistent: {}", .{err});
        return;
    };
    for (0..n) |i| {
        all_pages.append(allocator, view.getNthPage(@intCast(i))) catch |err| {
            log.warn("out of memory snapshotting a page; tab order may be inconsistent: {}", .{err});
        };
    }

    // Count subtree pages before target_pos to compute insert point in the reduced list
    var count_before: c_int = 0;
    for (subtree.items) |p| {
        if (view.getPagePosition(p) < target_pos) count_before += 1;
    }

    var reduced: std.ArrayListUnmanaged(*adw.TabPage) = .empty;
    defer reduced.deinit(allocator);
    for (all_pages.items) |p| {
        if (!subtree_set.contains(p)) {
            reduced.append(allocator, p) catch |err| {
                log.warn("out of memory building reduced page list; tab order may be inconsistent: {}", .{err});
            };
        }
    }

    var insert_at: usize = @intCast(@max(0, target_pos - count_before));
    if (insert_at > reduced.items.len) insert_at = reduced.items.len;

    // Build desired order: reduced[0..insert_at] ++ subtree ++ reduced[insert_at..]
    var desired: std.ArrayListUnmanaged(*adw.TabPage) = .empty;
    defer desired.deinit(allocator);
    desired.ensureTotalCapacity(allocator, n) catch |err| {
        log.warn("out of memory building desired order; reorder aborted, tab order may be inconsistent: {}", .{err});
        return;
    };
    for (reduced.items[0..insert_at]) |p| desired.append(allocator, p) catch |err| {
        log.warn("out of memory building desired order; tab order may be inconsistent: {}", .{err});
    };
    for (subtree.items) |p| desired.append(allocator, p) catch |err| {
        log.warn("out of memory building desired order; tab order may be inconsistent: {}", .{err});
    };
    for (reduced.items[insert_at..]) |p| desired.append(allocator, p) catch |err| {
        log.warn("out of memory building desired order; tab order may be inconsistent: {}", .{err});
    };

    // Suppress the tabbar reorder handler during our batch reorder
    suppressReorder(view);
    defer unsuppressReorder(view);

    // Apply: process left-to-right so positions 0..i-1 are stable
    for (desired.items, 0..) |desired_page, i| {
        const pos: c_int = @intCast(i);
        if (view.getPagePosition(desired_page) != pos) {
            _ = view.reorderPage(desired_page, pos);
        }
    }
}

/// Move tab in tree mode - moves within siblings, noop at boundaries.
/// Returns true if tab was moved.
pub fn moveTabTreeMode(
    tab: *Tab,
    tab_view: *adw.TabView,
    page: *adw.TabPage,
    amount: isize,
) bool {
    const parent_page = tab.getParentTabPage();
    const allocator = Application.default().allocator();

    // Find siblings (tabs with the same parent)
    var siblings: std.ArrayListUnmanaged(*adw.TabPage) = .empty;
    defer siblings.deinit(allocator);

    const n = tab_view.getNPages();
    var i: c_int = 0;
    while (i < n) : (i += 1) {
        const p = tab_view.getNthPage(i);
        const t = gobject.ext.cast(Tab, p.getChild()) orelse continue;
        if (t.getParentTabPage() == parent_page) {
            siblings.append(allocator, p) catch |err| {
                log.warn("out of memory collecting siblings; tab move may be inaccurate: {}", .{err});
                continue;
            };
        }
    }

    // Find current tab's index among siblings
    var sibling_idx: ?usize = null;
    for (siblings.items, 0..) |sib_page, idx| {
        if (sib_page == page) {
            sibling_idx = idx;
            break;
        }
    }
    const idx = sibling_idx orelse return false;

    // Calculate new sibling index, noop at boundaries
    const sibling_count = siblings.items.len;
    if (sibling_count <= 1) return false;

    const new_idx_signed: isize = @as(isize, @intCast(idx)) + amount;
    if (new_idx_signed < 0 or new_idx_signed >= @as(isize, @intCast(sibling_count))) {
        return false;
    }
    const new_idx: usize = @intCast(new_idx_signed);
    if (new_idx == idx) return false;

    // Get target sibling and its flat position
    const target_sibling = siblings.items[new_idx];
    const target_pos = tab_view.getPagePosition(target_sibling);

    // Calculate the final flat position based on direction
    const final_pos: c_int = if (amount > 0) target_pos + 1 else target_pos;

    // Reorder the entire subtree to maintain hierarchy
    reorderSubtree(tab_view, page, tab, final_pos);
    return true;
}
