const std = @import("std");
const adw = @import("adw");
const gdk = @import("gdk");
const gio = @import("gio");
const gobject = @import("gobject");
const gtk = @import("gtk");

/// graphene.Point compatible struct for gtk_widget_compute_point
const GraphenePoint = extern struct {
    f_x: f32,
    f_y: f32,
};

extern fn gtk_widget_compute_point(
    widget: *gtk.Widget,
    target: *gtk.Widget,
    point: *const GraphenePoint,
    out_point: *GraphenePoint,
) c_int;

extern fn gtk_widget_paintable_new(widget: *gtk.Widget) ?*gdk.Paintable;

extern fn gtk_drag_source_set_icon(
    source: *gtk.DragSource,
    paintable: ?*gdk.Paintable,
    hot_x: c_int,
    hot_y: c_int,
) void;

const gresource = @import("../build/gresource.zig");
const Common = @import("../class.zig").Common;
const Tab = @import("../class/tab.zig").Tab;
const tree = @import("tree.zig");
const TabTreeRow = @import("row.zig").TabTreeRow;
const TabTreeSelectionModel = @import("selection_model.zig").TabTreeSelectionModel;
const tab_tree_list_model = @import("list_model.zig");
const TabTreeListModel = tab_tree_list_model.TabTreeListModel;
const TreeTabItem = tab_tree_list_model.TreeTabItem;

/// Drop zones for three-zone drag-and-drop detection.
/// - before: First quarter of height - insert as sibling before target
/// - child: Middle half of height - make dragged tab a child of target
/// - after: Last quarter of height - insert as sibling after target
const DropZone = enum {
    before,
    child,
    after,
};

/// A vertical tabs panel widget that displays tabs from a TabView.
///
/// This widget provides an alternative tab display using a ListView
/// bound to the TabView's pages model, allowing for vertical tab layouts.
pub const TabTreePanel = extern struct {
    const Self = @This();
    parent_instance: Parent,
    pub const Parent = adw.Bin;
    pub const getGObjectType = gobject.ext.defineClass(Self, .{
        .name = "GhosttyTabTreePanel",
        .instanceInit = &init,
        .classInit = &Class.init,
        .parent_class = &Class.parent,
        .private = .{ .Type = Private, .offset = &Private.offset },
    });

    pub const properties = struct {
        pub const view = struct {
            pub const name = "view";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?*adw.TabView,
                .{
                    .accessor = C.privateObjFieldAccessor("view"),
                },
            );
        };

        pub const autohide = struct {
            pub const name = "autohide";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                bool,
                .{
                    .default = false,
                    .accessor = gobject.ext.privateFieldAccessor(
                        Self,
                        Private,
                        &Private.offset,
                        "autohide",
                    ),
                },
            );
        };

        // Distinct from the inherited GtkWidget:visible property. This config-driven
        // input gates "never" mode in updateVisibility; the actual widget visibility
        // is controlled by setRevealed. Naming it "visible" would collide with the
        // inherited property and be silently skipped at registration.
        pub const @"panel-enabled" = struct {
            pub const name = "panel-enabled";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                bool,
                .{
                    .default = true,
                    .accessor = gobject.ext.privateFieldAccessor(
                        Self,
                        Private,
                        &Private.offset,
                        "panel_enabled",
                    ),
                },
            );
        };
    };

    const Private = struct {
        /// The TabView whose pages we display.
        view: ?*adw.TabView = null,

        /// The factory used to create list item widgets.
        factory: ?*gtk.SignalListItemFactory = null,

        /// Custom selection model that derives selection from TabView's selected-page.
        /// This ignores hover/focus selection changes from the ListView.
        selection_model: ?*TabTreeSelectionModel = null,

        /// Tree list model for hierarchical tab display.
        tree_model: ?*TabTreeListModel = null,

        /// Whether to automatically hide when there's only one tab.
        autohide: bool = false,

        /// Whether the panel is enabled at all (false for never mode).
        panel_enabled: bool = true,

        /// Signal handler ID for n-pages notification.
        n_pages_handler: c_ulong = 0,

        /// View the n-pages handler is connected to. The property setter
        /// updates `view` before `propView` fires, so we track the connected
        /// view separately to disconnect from the correct (old) object.
        n_pages_view: ?*adw.TabView = null,

        /// TabTreeRow highlighted as drop target.
        current_drop_row: ?*TabTreeRow = null,

        /// Current drop zone for tree-aware positioning.
        drop_zone: DropZone = .before,

        /// Row widget being dragged.
        dragged_row: ?*TabTreeRow = null,

        // Template bindings
        revealer: *gtk.Revealer,
        scrolled_window: *gtk.ScrolledWindow,
        list_view: *gtk.ListView,

        pub var offset: c_int = 0;
    };

    fn init(self: *Self, _: *Class) callconv(.c) void {
        gtk.Widget.initTemplate(self.as(gtk.Widget));

        const priv = self.private();
        const factory = gtk.SignalListItemFactory.new();
        priv.factory = factory;
        priv.list_view.setFactory(factory.as(gtk.ListItemFactory));

        _ = gtk.SignalListItemFactory.signals.setup.connect(
            factory,
            *Self,
            factorySetup,
            self,
            .{},
        );
        _ = gtk.SignalListItemFactory.signals.bind.connect(
            factory,
            *Self,
            factoryBind,
            self,
            .{},
        );
        _ = gtk.SignalListItemFactory.signals.unbind.connect(
            factory,
            *Self,
            factoryUnbind,
            self,
            .{},
        );

        _ = gtk.ListView.signals.activate.connect(
            priv.list_view,
            *Self,
            listViewActivate,
            self,
            .{},
        );

        // Set up drop target on scrolled_window for drag-and-drop reordering.
        // Using scrolled_window instead of list_view allows handling both drops on rows
        // and drops in empty space with a single handler.
        const drop_target = gtk.DropTarget.new(
            adw.TabPage.getGObjectType(),
            .{ .move = true },
        );
        _ = gtk.DropTarget.signals.drop.connect(
            drop_target,
            *Self,
            dropTargetDrop,
            self,
            .{},
        );
        _ = gtk.DropTarget.signals.motion.connect(
            drop_target,
            *Self,
            dropTargetMotion,
            self,
            .{},
        );
        _ = gtk.DropTarget.signals.leave.connect(
            drop_target,
            *Self,
            dropTargetLeave,
            self,
            .{},
        );
        priv.scrolled_window.as(gtk.Widget).addController(drop_target.as(gtk.EventController));
    }

    //---------------------------------------------------------------
    // Properties

    pub fn getView(self: *Self) ?*adw.TabView {
        return self.private().view;
    }

    //---------------------------------------------------------------
    // Virtual methods

    fn dispose(self: *Self) callconv(.c) void {
        const priv = self.private();

        if (priv.n_pages_view) |view| {
            if (priv.n_pages_handler != 0) {
                gobject.signalHandlerDisconnect(view.as(gobject.Object), priv.n_pages_handler);
                priv.n_pages_handler = 0;
            }
            priv.n_pages_view = null;
        }

        // Selection model manages its own view connection
        if (priv.selection_model) |m| {
            m.unref();
            priv.selection_model = null;
        }

        // Tree model manages its own view connection
        if (priv.tree_model) |m| {
            m.unref();
            priv.tree_model = null;
        }

        // Release the ref held by the property accessor
        if (priv.view) |v| {
            v.unref();
            priv.view = null;
        }

        if (priv.factory) |f| {
            f.unref();
            priv.factory = null;
        }

        gtk.Widget.disposeTemplate(
            self.as(gtk.Widget),
            getGObjectType(),
        );

        gobject.Object.virtual_methods.dispose.call(
            Class.parent,
            self.as(Parent),
        );
    }

    fn finalize(self: *Self) callconv(.c) void {
        gobject.Object.virtual_methods.finalize.call(
            Class.parent,
            self.as(Parent),
        );
    }

    //---------------------------------------------------------------
    // Signal handlers

    fn propView(
        _: *gtk.Widget,
        _: *gobject.ParamSpec,
        self: *Self,
    ) callconv(.c) void {
        const priv = self.private();

        // Disconnect the n-pages handler from the previously connected view.
        // The property setter updates `priv.view` before this fires, so the
        // old view is tracked separately in `priv.n_pages_view`.
        if (priv.n_pages_view) |old_view| {
            if (priv.n_pages_handler != 0) {
                gobject.signalHandlerDisconnect(old_view.as(gobject.Object), priv.n_pages_handler);
                priv.n_pages_handler = 0;
            }
            priv.n_pages_view = null;
        }

        const view = priv.view orelse return;

        if (priv.selection_model) |old_model| {
            old_model.unref();
            priv.selection_model = null;
        }
        if (priv.tree_model) |old_model| {
            old_model.unref();
            priv.tree_model = null;
        }

        priv.tree_model = TabTreeListModel.new(view);

        // Create custom selection model wrapping the tree model.
        // This model ignores hover/focus selection changes from ListView.
        priv.selection_model = TabTreeSelectionModel.newWithModel(
            view,
            priv.tree_model.?.as(gio.ListModel),
        );
        priv.list_view.setModel(priv.selection_model.?.as(gtk.SelectionModel));

        // Connect to n-pages signal for autohide behavior
        priv.n_pages_handler = gobject.Object.signals.notify.connect(
            view.as(gobject.Object),
            *Self,
            &propNPages,
            self,
            .{ .detail = "n-pages" },
        );
        priv.n_pages_view = view;

        self.updateVisibility();
    }

    fn propNPages(
        _: *gobject.Object,
        _: *gobject.ParamSpec,
        self: *Self,
    ) callconv(.c) void {
        self.updateVisibility();
    }

    fn propAutohide(
        _: *gtk.Widget,
        _: *gobject.ParamSpec,
        self: *Self,
    ) callconv(.c) void {
        self.updateVisibility();
    }

    fn propPanelEnabled(
        _: *gtk.Widget,
        _: *gobject.ParamSpec,
        self: *Self,
    ) callconv(.c) void {
        self.updateVisibility();
    }

    fn updateVisibility(self: *Self) void {
        const priv = self.private();

        // If the panel is disabled (never mode), always hide
        if (!priv.panel_enabled) {
            self.setRevealed(false);
            return;
        }

        // If autohide is disabled (always mode), always show
        if (!priv.autohide) {
            self.setRevealed(true);
            return;
        }

        // Auto mode: hide when there's 0 or 1 tabs
        const view = priv.view orelse {
            self.setRevealed(false);
            return;
        };

        self.setRevealed(view.getNPages() > 1);
    }

    fn setRevealed(self: *Self, revealed: bool) void {
        self.private().revealer.setRevealChild(@intFromBool(revealed));
        self.as(gtk.Widget).setVisible(@intFromBool(revealed));
    }

    //---------------------------------------------------------------
    // Factory signal handlers

    fn factorySetup(
        _: *gtk.SignalListItemFactory,
        list_item_obj: *gobject.Object,
        self: *Self,
    ) callconv(.c) void {
        const list_item = gobject.ext.cast(gtk.ListItem, list_item_obj) orelse return;

        const row: *TabTreeRow = @ptrCast(@alignCast(gobject.ext.newInstance(TabTreeRow, .{})));

        _ = TabTreeRow.signals.@"close-request".connect(
            row,
            *Self,
            rowCloseRequest,
            self,
            .{},
        );
        _ = TabTreeRow.signals.@"expand-toggle".connect(
            row,
            *Self,
            rowExpandToggle,
            self,
            .{},
        );

        // Set up drag source for drag-and-drop reordering and detaching
        const drag_source = gtk.DragSource.new();
        drag_source.setActions(.{ .move = true });
        _ = gtk.DragSource.signals.prepare.connect(
            drag_source,
            *gtk.ListItem,
            dragSourcePrepare,
            list_item,
            .{},
        );
        _ = gtk.DragSource.signals.drag_begin.connect(
            drag_source,
            *Self,
            dragSourceBegin,
            self,
            .{},
        );
        _ = gtk.DragSource.signals.drag_cancel.connect(
            drag_source,
            *Self,
            dragSourceCancel,
            self,
            .{},
        );
        _ = gtk.DragSource.signals.drag_end.connect(
            drag_source,
            *Self,
            dragSourceEnd,
            self,
            .{},
        );
        // Store row reference on drag_source for access in drag-begin
        drag_source.as(gobject.Object).setData("row", row);
        row.as(gtk.Widget).addController(drag_source.as(gtk.EventController));

        list_item.setChild(row.as(gtk.Widget));
    }

    fn factoryBind(
        _: *gtk.SignalListItemFactory,
        list_item_obj: *gobject.Object,
        _: *Self,
    ) callconv(.c) void {
        const list_item = gobject.ext.cast(gtk.ListItem, list_item_obj) orelse return;
        const item = list_item.getItem() orelse return;
        const tree_item = gobject.ext.cast(TreeTabItem, item) orelse return;
        const row = gobject.ext.cast(TabTreeRow, list_item.getChild() orelse return) orelse return;

        row.setItem(tree_item);
    }

    fn factoryUnbind(
        _: *gtk.SignalListItemFactory,
        list_item_obj: *gobject.Object,
        _: *Self,
    ) callconv(.c) void {
        const list_item = gobject.ext.cast(gtk.ListItem, list_item_obj) orelse return;
        const row = gobject.ext.cast(TabTreeRow, list_item.getChild() orelse return) orelse return;

        row.setItem(null);
    }

    //---------------------------------------------------------------
    // ListView activate handler

    fn listViewActivate(
        _: *gtk.ListView,
        position: c_uint,
        self: *Self,
    ) callconv(.c) void {
        const priv = self.private();
        const view = priv.view orelse return;
        const model = priv.selection_model orelse return;

        const item = model.as(gio.ListModel).getItem(position) orelse return;
        const item_obj: *gobject.Object = @ptrCast(@alignCast(item));
        defer item_obj.unref();
        const tree_item = gobject.ext.cast(TreeTabItem, item_obj) orelse return;
        const page = tree_item.getPage() orelse return;
        view.setSelectedPage(page);
    }

    //---------------------------------------------------------------
    // TabTreeRow signal handlers

    fn rowExpandToggle(_: *TabTreeRow, tab: *Tab, page: *adw.TabPage, virtually_expanded: bool, self: *Self) callconv(.c) void {
        const priv = self.private();
        const view = priv.view orelse return;
        const model = priv.tree_model orelse return;

        const appears_expanded = !tab.getCollapsed() or virtually_expanded;

        // When collapsing an expanded row, check if active tab is a descendant.
        // If so, switch to this tab first to prevent virtual expansion.
        if (appears_expanded) {
            if (view.getSelectedPage()) |selected| {
                if (selected != page and tree.isDescendantOf(selected, page)) {
                    view.setSelectedPage(page);
                    // For virtually-expanded: just selecting is enough, return early
                    if (virtually_expanded) return;
                }
            }
        }

        tab.setCollapsed(!tab.getCollapsed());
        model.rebuild();
    }

    fn rowCloseRequest(_: *TabTreeRow, page: *adw.TabPage, self: *Self) callconv(.c) void {
        const view = self.private().view orelse return;
        tree.confirmAndCloseWithChildren(view, page);
    }

    //---------------------------------------------------------------
    // Drag-and-drop handlers

    fn dragSourcePrepare(
        _: *gtk.DragSource,
        _: f64,
        _: f64,
        list_item: *gtk.ListItem,
    ) callconv(.c) ?*gdk.ContentProvider {
        const item = list_item.getItem() orelse return null;
        const tree_item = gobject.ext.cast(TreeTabItem, item) orelse return null;
        const page = tree_item.getPage() orelse return null;

        var value = std.mem.zeroes(gobject.Value);
        _ = value.init(adw.TabPage.getGObjectType());
        defer value.unset();
        value.setObject(page.as(gobject.Object));
        return gdk.ContentProvider.newForValue(&value);
    }

    fn dragSourceBegin(
        drag_source: *gtk.DragSource,
        _: *gdk.Drag,
        self: *Self,
    ) callconv(.c) void {
        const priv = self.private();
        const view = priv.view orelse return;

        const row_ptr = drag_source.as(gobject.Object).getData("row") orelse return;
        const row: *TabTreeRow = @ptrCast(@alignCast(row_ptr));
        // Hold a ref so the row survives model updates if the page is
        // transferred to another window (page-detached recycles rows).
        priv.dragged_row = row;
        _ = row.ref();

        const page = row.getPage() orelse return;
        page.as(gobject.Object).setData("source-tab-view", view);

        const row_widget = row.as(gtk.Widget);
        row_widget.addCssClass("dragging");
        const paintable = gtk_widget_paintable_new(row_widget);
        defer if (paintable) |p| p.as(gobject.Object).unref();
        gtk_drag_source_set_icon(drag_source, paintable, 0, 0);
    }

    fn dragSourceCancel(
        _: *gtk.DragSource,
        _: *gdk.Drag,
        reason: gdk.DragCancelReason,
        self: *Self,
    ) callconv(.c) c_int {
        const priv = self.private();

        const row = priv.dragged_row orelse return 0;

        const view = priv.view orelse {
            self.cleanupDragState();
            return 0;
        };

        const page = row.getPage() orelse {
            self.cleanupDragState();
            return 0;
        };

        // Check if cancelled because there was no valid drop target (dropped outside)
        // On Wayland, this may come as .error instead of .no_target
        if (reason == .no_target or reason == .@"error") {
            // The "create-window" signal returns the *adw.TabView the page
            // should be transferred into. There is no generated typed emitter
            // for it (the bindings only expose `connect`), so we emit by name
            // via the bindings' properly variadic g_signal_emit_by_name. The
            // trailing variadic argument receives the signal's return value, so
            // &new_view must point at storage for the returned *adw.TabView.
            var new_view: ?*adw.TabView = null;
            gobject.signalEmitByName(view.as(gobject.Object), "create-window", &new_view);

            if (new_view) |nv| {
                // Tear down drag state while the row/page pointers are still
                // valid; the transfer below moves the page to the new window.
                self.cleanupDragState();
                tree.transferTreeToView(view, nv, page, 0);
                return 1;
            }
        }

        self.cleanupDragState();
        return 0;
    }

    fn dragSourceEnd(
        _: *gtk.DragSource,
        _: *gdk.Drag,
        _: c_int,
        self: *Self,
    ) callconv(.c) void {
        self.cleanupDragState();
    }

    fn dropTargetDrop(
        _: *gtk.DropTarget,
        value: *gobject.Value,
        x: f64,
        y: f64,
        self: *Self,
    ) callconv(.c) c_int {
        const priv = self.private();
        const view = priv.view orelse return 0;

        const page_obj = value.getObject() orelse return 0;
        const page = gobject.ext.cast(adw.TabPage, page_obj) orelse return 0;

        if (!self.updateDropIndicator(x, y)) {
            // No valid drop position - accept drop to prevent pop-out
            return 1;
        }

        const target_row = priv.current_drop_row orelse return 1;
        const target_page = target_row.getPage() orelse return 1;
        const target_index = view.getPagePosition(target_page);
        const drop_zone = priv.drop_zone;

        const dragged_tab = gobject.ext.cast(Tab, page.getChild());
        const target_tab = gobject.ext.cast(Tab, target_page.getChild());

        const source_view_ptr = page.as(gobject.Object).getData("source-tab-view");

        // Clean up drag state while row widgets are still alive.
        // Reparenting and reorder operations can trigger model updates
        // that destroy/recycle widgets, invalidating stored pointers.
        self.cleanupDragState();

        // Calculate final position based on drop zone
        // .before -> insert at target position (before target)
        // .after/.child -> insert after target
        const final_pos: c_int = switch (drop_zone) {
            .before => target_index,
            .after, .child => target_index + 1,
        };

        // Get current position - will be -1 if page is from a different TabView
        const current_pos = view.getPagePosition(page);

        if (current_pos < 0) {
            // Cross-window: transfer entire tree first, then apply drop-zone reparenting to root.
            const source_view: *adw.TabView = @ptrCast(@alignCast(source_view_ptr orelse return 0));
            tree.transferTreeToView(source_view, view, page, final_pos);

            if (dragged_tab) |dt| {
                switch (drop_zone) {
                    .before, .after => {
                        const target_parent = if (target_tab) |tt| tt.getParentTabPage() else null;
                        dt.setParentTabPage(target_parent);
                    },
                    .child => dt.setParentTabPage(target_page),
                }
            }
        } else {
            if (dragged_tab) |dt| {
                switch (drop_zone) {
                    .before, .after => {
                        const target_parent = if (target_tab) |tt| tt.getParentTabPage() else null;
                        dt.setParentTabPage(target_parent);
                    },
                    .child => dt.setParentTabPage(target_page),
                }
            }

            // Reposition entire subtree (parent + descendants) to consecutive
            // flat positions so tabbar order and Ctrl+Tab cycling stay correct.
            tree.reorderSubtree(view, page, dragged_tab, final_pos);
        }

        // Rebuild tree model to reflect hierarchy changes
        if (priv.tree_model) |model| {
            // Save scroll position before rebuild (rebuild resets it)
            const vadj = priv.scrolled_window.getVadjustment();
            const scroll_pos = vadj.getValue();

            model.rebuild();

            // Restore scroll position
            vadj.setValue(scroll_pos);
        }

        return 1;
    }

    fn dropTargetMotion(
        _: *gtk.DropTarget,
        x: f64,
        y: f64,
        self: *Self,
    ) callconv(.c) gdk.DragAction {
        // updateDropIndicator handles finding rows and showing visual feedback.
        // If not over a valid row, it clears the indicator.
        _ = self.updateDropIndicator(x, y);
        // Always accept to prevent pop-out when dropped in empty space
        return .{ .move = true };
    }

    fn dropTargetLeave(
        _: *gtk.DropTarget,
        self: *Self,
    ) callconv(.c) void {
        self.clearDropIndicator();
    }

    /// Updates the drop indicator and returns true if the drop target is valid.
    fn updateDropIndicator(self: *Self, x: f64, y: f64) bool {
        const priv = self.private();
        const scrolled_widget = priv.scrolled_window.as(gtk.Widget);

        // Pick the widget at the drop position (descends into children including list rows)
        const picked = scrolled_widget.pick(x, y, .{}) orelse {
            self.clearDropIndicator();
            return false;
        };

        const target_row = self.findRow(picked) orelse {
            self.clearDropIndicator();
            return false;
        };
        const row_widget = target_row.as(gtk.Widget);
        const target_page = target_row.getPage() orelse {
            self.clearDropIndicator();
            return false;
        };

        // Reject drop if it would create a cycle (dropping onto self or descendant)
        if (priv.dragged_row) |row| {
            if (row.getPage()) |dragged| {
                if (tree.wouldCreateCycle(dragged, target_page)) {
                    self.clearDropIndicator();
                    return false;
                }
            }
        }

        // Translate point from scrolled_window coordinates to row coordinates
        const src_point = GraphenePoint{ .f_x = @floatCast(x), .f_y = @floatCast(y) };
        var dst_point: GraphenePoint = undefined;

        if (gtk_widget_compute_point(scrolled_widget, row_widget, &src_point, &dst_point) == 0) {
            return false;
        }

        var row_alloc: gdk.Rectangle = undefined;
        row_widget.getAllocation(&row_alloc);
        const row_height = @as(f32, @floatFromInt(row_alloc.f_height));
        const y_pos = dst_point.f_y;

        // Three zones: top quarter (before), middle half (child), bottom quarter (after)
        const drop_zone: DropZone = if (y_pos < row_height * 0.25)
            .before
        else if (y_pos > row_height * 0.75)
            .after
        else
            .child;

        self.clearDropIndicator();

        priv.drop_zone = drop_zone;
        switch (drop_zone) {
            .before => row_widget.addCssClass("drop-above"),
            .after => row_widget.addCssClass("drop-below"),
            .child => row_widget.addCssClass("drop-as-child"),
        }
        priv.current_drop_row = target_row;
        return true;
    }

    /// Walks up from `widget` to find the TabTreeRow whose parent is a direct
    /// child of the list view.
    ///
    /// Structural assumption: GtkListView wraps each item in an internal item
    /// widget that is a direct child of the list view, and our TabTreeRow is
    /// that item widget's first child. We find the item widget (its parent ==
    /// list_view) and return its first child cast to TabTreeRow.
    ///
    /// KNOWN FRAGILITY: this depends on GtkListView's internal child layout,
    /// which is not part of GTK's public API. Re-verify on GTK major upgrades;
    /// a change to how list items are wrapped would break this traversal. GTK
    /// exposes no stable public API to map an arbitrary descendant widget back
    /// to its list item, so the manual walk is the pragmatic option here.
    fn findRow(self: *Self, widget: *gtk.Widget) ?*TabTreeRow {
        const list_view = self.private().list_view.as(gtk.Widget);
        var current: ?*gtk.Widget = widget;
        while (current) |w| {
            if (w.getParent() == list_view) {
                const first_child = w.getFirstChild() orelse return null;
                return gobject.ext.cast(TabTreeRow, first_child);
            }
            current = w.getParent();
        }
        return null;
    }

    fn clearDraggedRow(priv: *Private) void {
        const row = priv.dragged_row orelse return;
        priv.dragged_row = null;
        row.unref();
    }

    fn cleanupDragState(self: *Self) void {
        const priv = self.private();

        if (priv.dragged_row) |row| {
            row.as(gtk.Widget).removeCssClass("dragging");
            if (row.getPage()) |page| {
                page.as(gobject.Object).setData("source-tab-view", null);
            }
            clearDraggedRow(priv);
        }

        self.clearDropIndicator();
    }

    fn clearDropIndicator(self: *Self) void {
        const priv = self.private();

        if (priv.current_drop_row) |row| {
            const rw = row.as(gtk.Widget);
            rw.removeCssClass("drop-above");
            rw.removeCssClass("drop-below");
            rw.removeCssClass("drop-as-child");
        }
        priv.current_drop_row = null;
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
            gobject.ext.ensureType(TabTreeRow);
            gtk.Widget.Class.setTemplateFromResource(
                class.as(gtk.Widget.Class),
                comptime gresource.blueprint(.{
                    .major = 1,
                    .minor = 5,
                    .name = "tab-tree-panel",
                }),
            );

            gobject.ext.registerProperties(class, &.{
                properties.view.impl,
                properties.autohide.impl,
                properties.@"panel-enabled".impl,
            });

            class.bindTemplateChildPrivate("revealer", .{});
            class.bindTemplateChildPrivate("scrolled_window", .{});
            class.bindTemplateChildPrivate("list_view", .{});

            class.bindTemplateCallback("notify_view", &propView);
            class.bindTemplateCallback("notify_autohide", &propAutohide);
            class.bindTemplateCallback("notify_panel_enabled", &propPanelEnabled);

            gobject.Object.virtual_methods.dispose.implement(class, &dispose);
            gobject.Object.virtual_methods.finalize.implement(class, &finalize);
        }

        pub const as = C.Class.as;
        pub const bindTemplateChildPrivate = C.Class.bindTemplateChildPrivate;
        pub const bindTemplateCallback = C.Class.bindTemplateCallback;
    };
};
