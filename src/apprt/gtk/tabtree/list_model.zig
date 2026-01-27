const std = @import("std");
const adw = @import("adw");
const gio = @import("gio");
const gobject = @import("gobject");

const Application = @import("../class/application.zig").Application;
const Common = @import("../class.zig").Common;
const Tab = @import("../class/tab.zig").Tab;

const log = std.log.scoped(.gtk_tab_tree_list_model);

/// A wrapper object for tree tab list items.
/// Each rebuild creates new instances, forcing ListView to rebind.
pub const TreeTabItem = extern struct {
    const Self = @This();
    parent_instance: Parent,

    pub const Parent = gobject.Object;

    pub const getGObjectType = gobject.ext.defineClass(Self, .{
        .name = "GhosttyTreeTabItem",
        .instanceInit = &init,
        .classInit = &Class.init,
        .parent_class = &Class.parent,
        .private = .{ .Type = Private, .offset = &Private.offset },
    });

    const Private = struct {
        page: ?*adw.TabPage = null,
        depth: u32 = 0,
        child_count: u32 = 0,
        virtually_expanded: bool = false,

        pub var offset: c_int = 0;
    };

    fn init(self: *Self, _: *Class) callconv(.c) void {
        _ = self;
    }

    pub fn new(page: *adw.TabPage, depth: u32, child_count: u32, virtually_expanded: bool) *Self {
        const self: *Self = @ptrCast(@alignCast(gobject.ext.newInstance(Self, .{})));
        const priv = self.private();
        priv.page = page;
        _ = page.ref();
        priv.depth = depth;
        priv.child_count = child_count;
        priv.virtually_expanded = virtually_expanded;
        return self;
    }

    pub fn getPage(self: *Self) ?*adw.TabPage {
        return self.private().page;
    }

    pub fn getDepth(self: *Self) u32 {
        return self.private().depth;
    }

    pub fn getChildCount(self: *Self) u32 {
        return self.private().child_count;
    }

    pub fn getVirtuallyExpanded(self: *Self) bool {
        return self.private().virtually_expanded;
    }

    fn dispose(self: *Self) callconv(.c) void {
        const priv = self.private();
        if (priv.page) |page| {
            page.unref();
            priv.page = null;
        }

        gobject.Object.virtual_methods.dispose.call(
            Class.parent,
            self.as(Parent),
        );
    }

    const C = Common(Self, Private);
    pub const as = C.as;
    pub const ref = C.ref;
    pub const unref = C.unref;
    const private = C.private;

    pub const Class = extern struct {
        parent_class: Parent.Class,
        var parent: *Parent.Class = undefined;
        pub const Instance = Self;

        fn init(class: *Class) callconv(.c) void {
            gobject.Object.virtual_methods.dispose.implement(class, &dispose);
        }

        pub const as = C.Class.as;
    };
};

/// A GListModel that presents TabView pages in tree order (pre-order traversal).
///
/// This model wraps a TabView's pages and exposes them in a flattened tree order,
/// with children appearing immediately after their parents. Collapsed nodes have
/// their children hidden from the model.
///
/// The model emits items-changed when:
/// - The underlying TabView pages change
/// - A tab's parent-tab-page property changes
/// - A tab's collapsed property changes
pub const TabTreeListModel = extern struct {
    const Self = @This();
    parent_instance: Parent,

    pub const Parent = gobject.Object;
    pub const Implements = [_]type{gio.ListModel};

    pub const getGObjectType = gobject.ext.defineClass(Self, .{
        .name = "GhosttyTabTreeListModel",
        .instanceInit = &init,
        .classInit = &Class.init,
        .parent_class = &Class.parent,
        .private = .{ .Type = Private, .offset = &Private.offset },
        .implements = &.{
            gobject.ext.implement(gio.ListModel, .{ .init = &listModelIfaceInit }),
        },
    });

    const Private = struct {
        /// The TabView we're tracking.
        source_view: ?*adw.TabView = null,

        /// Signal handler ID for items-changed on the source pages model.
        items_changed_handler: c_ulong = 0,

        /// Strong reference to the source view's pages model. `AdwTabView` only
        /// keeps a weak pointer to it, so we must hold our own reference while
        /// `items_changed_handler` is connected, or the model (and the handler
        /// with it) would be destroyed. Released when the view is detached.
        source_pages: ?*gobject.Object = null,

        /// Signal handler ID for selected-page changes.
        selected_page_handler: c_ulong = 0,

        /// Cached flattened list of tree items in tree order.
        /// Each rebuild creates new TreeTabItem instances, forcing ListView to rebind.
        visible_items: std.ArrayListUnmanaged(*TreeTabItem) = .empty,

        /// Signal handler IDs for tab property changes (parent-tab-page, collapsed).
        /// Keyed by page pointer for disconnection.
        tab_handlers: std.AutoHashMapUnmanaged(*adw.TabPage, TabHandlers) = .empty,

        pub var offset: c_int = 0;
    };

    const TabHandlers = struct {
        parent_handler: c_ulong = 0,
        collapsed_handler: c_ulong = 0,
    };

    fn init(self: *Self, _: *Class) callconv(.c) void {
        _ = self;
        // Private fields are zero-initialized; ArrayList and HashMap use .empty
    }

    //---------------------------------------------------------------
    // Public API

    /// Create a new TabTreeListModel for the given TabView.
    pub fn new(view: *adw.TabView) *Self {
        const self: *Self = @ptrCast(@alignCast(gobject.ext.newInstance(Self, .{})));
        self.setSourceView(view);
        return self;
    }

    /// Set the TabView to track.
    pub fn setSourceView(self: *Self, view: ?*adw.TabView) void {
        const priv = self.private();

        // Disconnect from old view
        if (priv.source_view) |old_view| {
            if (priv.items_changed_handler != 0) {
                if (priv.source_pages) |pages| {
                    gobject.signalHandlerDisconnect(pages, priv.items_changed_handler);
                    pages.unref();
                    priv.source_pages = null;
                }
                priv.items_changed_handler = 0;
            }

            if (priv.selected_page_handler != 0) {
                gobject.signalHandlerDisconnect(
                    old_view.as(gobject.Object),
                    priv.selected_page_handler,
                );
                priv.selected_page_handler = 0;
            }

            self.disconnectAllTabHandlers();

            old_view.unref();
        }

        const old_count = priv.visible_items.items.len;

        priv.source_view = view;

        if (view) |v| {
            _ = v.ref();

            // Connect to pages model items-changed
            const pages = v.getPages();
            priv.source_pages = pages.as(gobject.Object);
            priv.items_changed_handler = gio.ListModel.signals.items_changed.connect(
                pages.as(gio.ListModel),
                *Self,
                sourceItemsChanged,
                self,
                .{},
            );

            // Connect to selected-page changes for reveal path updates
            priv.selected_page_handler = gobject.Object.signals.notify.connect(
                v.as(gobject.Object),
                *Self,
                selectedPageChanged,
                self,
                .{ .detail = "selected-page" },
            );

            self.connectAllTabHandlers();
        }

        self.rebuildVisibleItems();

        // Emit items-changed for the full range
        const new_count = priv.visible_items.items.len;
        gio.ListModel.itemsChanged(
            self.as(gio.ListModel),
            0,
            @intCast(old_count),
            @intCast(new_count),
        );
    }

    pub fn getSourceView(self: *Self) ?*adw.TabView {
        return self.private().source_view;
    }

    /// Force a rebuild of the visible items list.
    /// Call this when the tree structure changes externally.
    pub fn rebuild(self: *Self) void {
        const priv = self.private();
        const old_count = priv.visible_items.items.len;

        self.rebuildVisibleItems();

        const new_count = priv.visible_items.items.len;

        // New TreeTabItem instances on each rebuild force ListView to rebind.
        gio.ListModel.itemsChanged(
            self.as(gio.ListModel),
            0,
            @intCast(old_count),
            @intCast(new_count),
        );
    }

    //---------------------------------------------------------------
    // Signal handlers

    fn sourceItemsChanged(
        _: *gio.ListModel,
        _: c_uint,
        _: c_uint,
        _: c_uint,
        self: *Self,
    ) callconv(.c) void {
        // Re-sync tab handlers (some tabs may have been added/removed)
        self.syncTabHandlers();
        self.rebuild();
    }

    fn tabParentChanged(
        _: *gobject.Object,
        _: *gobject.ParamSpec,
        self: *Self,
    ) callconv(.c) void {
        self.rebuild();
    }

    fn tabCollapsedChanged(
        _: *gobject.Object,
        _: *gobject.ParamSpec,
        self: *Self,
    ) callconv(.c) void {
        self.rebuild();
    }

    fn selectedPageChanged(
        _: *gobject.Object,
        _: *gobject.ParamSpec,
        self: *Self,
    ) callconv(.c) void {
        self.rebuild();
    }

    //---------------------------------------------------------------
    // Reveal path computation

    const RevealPath = std.ArrayListUnmanaged(*adw.TabPage);

    /// Compute the reveal path for the current selected page.
    /// The reveal path contains collapsed ancestors that should be virtually
    /// expanded so the active tab remains visible in the tree.
    fn computeRevealPath(view: ?*adw.TabView, allocator: std.mem.Allocator) RevealPath {
        var reveal_path: RevealPath = .empty;

        const v = view orelse return reveal_path;
        const active_page = v.getSelectedPage() orelse return reveal_path;

        // Walk up parent chain, collect collapsed ancestors
        var current_page = active_page;
        while (true) {
            const tab = getTabFromPage(current_page) orelse break;
            const parent_page = tab.getParentTabPage() orelse break;
            const parent_tab = getTabFromPage(parent_page) orelse break;

            if (parent_tab.getCollapsed()) {
                reveal_path.append(allocator, parent_page) catch |err| {
                    log.warn("out of memory computing reveal path; a collapsed ancestor may not expand: {}", .{err});
                };
            }
            current_page = parent_page;
        }
        return reveal_path;
    }

    //---------------------------------------------------------------
    // Tab handler management

    /// Connect handlers for every page in the source view.
    /// Pages already connected are skipped by connectTabHandlers.
    fn connectTabHandlersForAllPages(self: *Self, view: *adw.TabView) void {
        const n = view.getNPages();
        var i: c_int = 0;
        while (i < n) : (i += 1) {
            self.connectTabHandlers(view.getNthPage(i));
        }
    }

    fn connectAllTabHandlers(self: *Self) void {
        const priv = self.private();
        const view = priv.source_view orelse return;

        const n = view.getNPages();
        priv.tab_handlers.ensureTotalCapacity(Application.default().allocator(), @intCast(n)) catch |err| {
            log.warn("out of memory reserving tab handler capacity; handlers will be added on demand: {}", .{err});
        };

        self.connectTabHandlersForAllPages(view);
    }

    fn connectTabHandlers(self: *Self, page: *adw.TabPage) void {
        const priv = self.private();

        // Skip if already connected
        if (priv.tab_handlers.contains(page)) return;

        const child = page.getChild();
        const tab = gobject.ext.cast(Tab, child) orelse return;

        var handlers = TabHandlers{};

        handlers.parent_handler = gobject.Object.signals.notify.connect(
            tab.as(gobject.Object),
            *Self,
            tabParentChanged,
            self,
            .{ .detail = "parent-tab-page" },
        );

        handlers.collapsed_handler = gobject.Object.signals.notify.connect(
            tab.as(gobject.Object),
            *Self,
            tabCollapsedChanged,
            self,
            .{ .detail = "collapsed" },
        );

        priv.tab_handlers.put(Application.default().allocator(), page, handlers) catch |err| {
            log.warn("out of memory storing tab handlers; tree may not update on this tab's changes: {}", .{err});
        };
    }

    /// Disconnect a tab's notify handlers, if connected.
    fn disconnectTabHandlersFor(page: *adw.TabPage, handlers: TabHandlers) void {
        const child = page.getChild();
        const tab = gobject.ext.cast(Tab, child) orelse return;

        if (handlers.parent_handler != 0) {
            gobject.signalHandlerDisconnect(tab.as(gobject.Object), handlers.parent_handler);
        }
        if (handlers.collapsed_handler != 0) {
            gobject.signalHandlerDisconnect(tab.as(gobject.Object), handlers.collapsed_handler);
        }
    }

    fn disconnectTabHandlers(self: *Self, page: *adw.TabPage) void {
        const priv = self.private();

        const handlers = priv.tab_handlers.get(page) orelse return;
        disconnectTabHandlersFor(page, handlers);
        _ = priv.tab_handlers.remove(page);
    }

    fn disconnectAllTabHandlers(self: *Self) void {
        const priv = self.private();

        var it = priv.tab_handlers.iterator();
        while (it.next()) |entry| {
            disconnectTabHandlersFor(entry.key_ptr.*, entry.value_ptr.*);
        }
        priv.tab_handlers.clearRetainingCapacity();
    }

    fn syncTabHandlers(self: *Self) void {
        const priv = self.private();
        const view = priv.source_view orelse return;
        const allocator = Application.default().allocator();

        const n = view.getNPages();
        var current_pages: std.AutoHashMapUnmanaged(*adw.TabPage, void) = .empty;
        defer current_pages.deinit(allocator);

        var i: c_int = 0;
        while (i < n) : (i += 1) {
            const page = view.getNthPage(i);
            current_pages.put(allocator, page, {}) catch |err| {
                log.warn("out of memory tracking current pages; a stale tab handler may not be disconnected: {}", .{err});
                continue;
            };
        }

        // Disconnect handlers for pages that no longer exist
        var to_remove: std.ArrayListUnmanaged(*adw.TabPage) = .empty;
        defer to_remove.deinit(allocator);

        var it = priv.tab_handlers.keyIterator();
        while (it.next()) |page_ptr| {
            if (!current_pages.contains(page_ptr.*)) {
                to_remove.append(allocator, page_ptr.*) catch |err| {
                    log.warn("out of memory collecting stale tab handlers; a handler may leak: {}", .{err});
                    continue;
                };
            }
        }

        for (to_remove.items) |page| {
            self.disconnectTabHandlers(page);
        }

        // Connect handlers for new pages
        self.connectTabHandlersForAllPages(view);
    }

    //---------------------------------------------------------------
    // Tree traversal

    const ChildList = std.ArrayListUnmanaged(*adw.TabPage);
    const ChildrenMap = std.AutoHashMapUnmanaged(*adw.TabPage, ChildList);

    fn rebuildVisibleItems(self: *Self) void {
        const priv = self.private();
        const allocator = Application.default().allocator();

        for (priv.visible_items.items) |item| {
            item.unref();
        }
        priv.visible_items.clearRetainingCapacity();

        const view = priv.source_view orelse return;
        const n = view.getNPages();
        if (n == 0) return;

        priv.visible_items.ensureTotalCapacity(allocator, @intCast(n)) catch |err| {
            log.warn("out of memory reserving visible item capacity; items will be appended on demand: {}", .{err});
        };

        // Compute reveal path (collapsed ancestors that should appear expanded)
        var reveal_path = computeRevealPath(view, allocator);
        defer reveal_path.deinit(allocator);

        // Build children map and find roots in a single pass
        var children_map: ChildrenMap = .empty;
        defer {
            var it = children_map.valueIterator();
            while (it.next()) |list| list.deinit(allocator);
            children_map.deinit(allocator);
        }

        var roots: std.ArrayListUnmanaged(*adw.TabPage) = .empty;
        defer roots.deinit(allocator);

        var i: c_int = 0;
        while (i < n) : (i += 1) {
            const page = view.getNthPage(i);
            const tab = getTabFromPage(page) orelse continue;
            const parent = tab.getParentTabPage();

            if (parent) |p| {
                const entry = children_map.getOrPut(allocator, p) catch |err| {
                    log.warn("out of memory building children map; a tab may be missing from the sidebar: {}", .{err});
                    continue;
                };
                if (!entry.found_existing) entry.value_ptr.* = .empty;
                entry.value_ptr.append(allocator, page) catch |err| {
                    log.warn("out of memory recording child tab; a tab may be missing from the sidebar: {}", .{err});
                };
            } else {
                roots.append(allocator, page) catch |err| {
                    log.warn("out of memory recording root tab; a tab may be missing from the sidebar: {}", .{err});
                };
            }
        }

        // Build visible items list via pre-order traversal
        for (roots.items) |root| {
            self.appendWithVisibleDescendants(root, 0, &children_map, reveal_path.items);
        }
    }

    fn appendWithVisibleDescendants(
        self: *Self,
        page: *adw.TabPage,
        depth: u32,
        children_map: *ChildrenMap,
        reveal_path: []*adw.TabPage,
    ) void {
        const priv = self.private();
        const allocator = Application.default().allocator();

        const children = children_map.get(page);
        const child_count: u32 = if (children) |c| @intCast(c.items.len) else 0;

        const tab = getTabFromPage(page);
        const is_collapsed = if (tab) |t| t.getCollapsed() else false;
        const on_reveal_path = std.mem.indexOfScalar(*adw.TabPage, reveal_path, page) != null;
        const virtually_expanded = is_collapsed and on_reveal_path;

        const item = TreeTabItem.new(page, depth, child_count, virtually_expanded);
        priv.visible_items.append(allocator, item) catch |err| {
            log.warn("out of memory appending visible item; a tab may be missing from the sidebar: {}", .{err});
            item.unref();
            return;
        };

        if (tab == null) return;

        // If collapsed and not on reveal path, hide children
        if (is_collapsed and !on_reveal_path) return;

        if (children) |c| {
            for (c.items) |child| {
                self.appendWithVisibleDescendants(child, depth + 1, children_map, reveal_path);
            }
        }
    }

    fn getTabFromPage(page: *adw.TabPage) ?*Tab {
        const child = page.getChild();
        return gobject.ext.cast(Tab, child);
    }

    //---------------------------------------------------------------
    // ListModel interface implementation

    fn listModelIfaceInit(iface: *gio.ListModel.Iface) callconv(.c) void {
        gio.ListModel.virtual_methods.get_item_type.implement(iface, &listModelGetItemType);
        gio.ListModel.virtual_methods.get_n_items.implement(iface, &listModelGetNItems);
        gio.ListModel.virtual_methods.get_item.implement(iface, &listModelGetItem);
    }

    fn listModelGetItemType(_: *gio.ListModel) callconv(.c) gobject.Type {
        return TreeTabItem.getGObjectType();
    }

    fn listModelGetNItems(list_model: *gio.ListModel) callconv(.c) c_uint {
        const self: *Self = @ptrCast(@alignCast(list_model));
        return @intCast(self.private().visible_items.items.len);
    }

    fn listModelGetItem(list_model: *gio.ListModel, position: c_uint) callconv(.c) ?*gobject.Object {
        const self: *Self = @ptrCast(@alignCast(list_model));
        const priv = self.private();

        if (position >= priv.visible_items.items.len) return null;

        const item = priv.visible_items.items[position];
        _ = item.ref();
        return item.as(gobject.Object);
    }

    //---------------------------------------------------------------
    // Virtual methods

    fn dispose(self: *Self) callconv(.c) void {
        self.setSourceView(null);

        gobject.Object.virtual_methods.dispose.call(
            Class.parent,
            self.as(Parent),
        );
    }

    fn finalize(self: *Self) callconv(.c) void {
        const priv = self.private();
        const allocator = Application.default().allocator();

        for (priv.visible_items.items) |item| {
            item.unref();
        }
        priv.visible_items.deinit(allocator);
        priv.tab_handlers.deinit(allocator);

        gobject.Object.virtual_methods.finalize.call(
            Class.parent,
            self.as(Parent),
        );
    }

    //---------------------------------------------------------------
    // Class

    const C = Common(Self, Private);
    pub const as = C.as;
    pub const ref = C.ref;
    pub const unref = C.unref;
    const private = C.private;

    pub const Class = extern struct {
        parent_class: Parent.Class,
        var parent: *Parent.Class = undefined;
        pub const Instance = Self;

        fn init(class: *Class) callconv(.c) void {
            gobject.Object.virtual_methods.dispose.implement(class, &dispose);
            gobject.Object.virtual_methods.finalize.implement(class, &finalize);
        }

        pub const as = C.Class.as;
    };
};
