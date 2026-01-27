const std = @import("std");
const adw = @import("adw");
const gobject = @import("gobject");
const gtk = @import("gtk");

// Thin externs for the GTK accessible-state APIs used by this row, declared
// directly instead of `@cImport("gtk/gtk.h")` so this translation unit doesn't
// pull in all of gtk.h. No other tabtree file uses these APIs.
//
// `gtk_accessible_update_state` is variadic in C: a `GtkAccessibleState` value
// followed by (value, -1)-terminated pairs.
const GtkAccessibleState = c_uint;
// GTK_ACCESSIBLE_STATE_EXPANDED (4th member of GtkAccessibleState, 0-indexed).
const GTK_ACCESSIBLE_STATE_EXPANDED: GtkAccessibleState = 3;
extern fn gtk_accessible_update_state(
    self: *gtk.Accessible,
    first_state: GtkAccessibleState,
    ...,
) void;
extern fn gtk_accessible_reset_state(
    self: *gtk.Accessible,
    state: GtkAccessibleState,
) void;

const gresource = @import("../build/gresource.zig");
const i18n = @import("../../../os/main.zig").i18n;
const Common = @import("../class.zig").Common;
const Tab = @import("../class/tab.zig").Tab;
const tab_tree_list_model = @import("list_model.zig");
const TreeTabItem = tab_tree_list_model.TreeTabItem;

/// A row widget for displaying a single tab in the TabTreePanel.
///
/// This widget encapsulates the tab row UI: expand button, icon, title, close button.
/// It binds to a TreeTabItem and automatically updates when the item changes.
pub const TabTreeRow = extern struct {
    const Self = @This();
    parent_instance: Parent,

    pub const Parent = gtk.Box;

    pub const getGObjectType = gobject.ext.defineClass(Self, .{
        .name = "GhosttyTabTreeRow",
        .instanceInit = &init,
        .classInit = &Class.init,
        .parent_class = &Class.parent,
        .private = .{ .Type = Private, .offset = &Private.offset },
    });

    pub const properties = struct {
        pub const item = struct {
            pub const name = "item";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?*TreeTabItem,
                .{
                    .accessor = C.privateObjFieldAccessor("item"),
                },
            );
        };
    };

    pub const signals = struct {
        /// Emitted when the close button is clicked.
        pub const @"close-request" = struct {
            pub const name = "close-request";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{*adw.TabPage},
                void,
            );
        };

        /// Emitted when the expand button is clicked.
        /// Parameters: tab, page, virtually_expanded
        pub const @"expand-toggle" = struct {
            pub const name = "expand-toggle";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{ *Tab, *adw.TabPage, bool },
                void,
            );
        };
    };

    const Private = struct {
        /// The TreeTabItem this row displays.
        item: ?*TreeTabItem = null,

        /// Binding for icon property.
        icon_binding: ?*gobject.Binding = null,

        /// Binding for title property.
        title_binding: ?*gobject.Binding = null,

        /// Binding for tooltip property (shows full title on hover).
        tooltip_binding: ?*gobject.Binding = null,

        // Template bindings
        tab_row: *gtk.Box,
        expand_btn: *gtk.Button,
        icon: *gtk.Image,
        title: *gtk.Label,
        child_count_label: *gtk.Label,
        close_btn: *gtk.Button,

        pub var offset: c_int = 0;
    };

    fn init(self: *Self, _: *Class) callconv(.c) void {
        gtk.Widget.initTemplate(self.as(gtk.Widget));
    }

    //---------------------------------------------------------------
    // Properties

    pub fn getItem(self: *Self) ?*TreeTabItem {
        return self.private().item;
    }

    pub fn setItem(self: *Self, item: ?*TreeTabItem) void {
        const priv = self.private();

        if (priv.item) |old| {
            old.unref();
        }

        priv.item = item;
        if (item) |i| {
            _ = i.ref();
        }

        self.as(gobject.Object).notifyByPspec(properties.item.impl.param_spec);
    }

    pub fn getPage(self: *Self) ?*adw.TabPage {
        const item = self.private().item orelse return null;
        return item.getPage();
    }

    //---------------------------------------------------------------
    // Virtual methods

    fn dispose(self: *Self) callconv(.c) void {
        const priv = self.private();

        self.clearBindings();

        if (priv.item) |item| {
            item.unref();
            priv.item = null;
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

    //---------------------------------------------------------------
    // Signal handlers

    fn propItem(
        _: *gtk.Widget,
        _: *gobject.ParamSpec,
        self: *Self,
    ) callconv(.c) void {
        self.rebind();
    }

    fn expandClicked(_: *gtk.Button, self: *Self) callconv(.c) void {
        const priv = self.private();
        const item = priv.item orelse return;
        const page = item.getPage() orelse return;
        const tab = gobject.ext.cast(Tab, page.getChild()) orelse return;

        signals.@"expand-toggle".impl.emit(self, null, .{ tab, page, item.getVirtuallyExpanded() }, null);
    }

    fn closeClicked(_: *gtk.Button, self: *Self) callconv(.c) void {
        const priv = self.private();
        const item = priv.item orelse return;
        const page = item.getPage() orelse return;

        signals.@"close-request".impl.emit(self, null, .{page}, null);
    }

    //---------------------------------------------------------------
    // Binding management

    /// Reset the per-bind visual and accessible state to its default,
    /// page-less appearance. Used when there is no item or page to display.
    fn resetVisualState(self: *Self) void {
        const priv = self.private();
        priv.expand_btn.as(gtk.Widget).setVisible(@intFromBool(false));
        priv.child_count_label.as(gtk.Widget).setVisible(@intFromBool(false));
        self.as(gtk.Widget).setMarginStart(0);
        self.as(gtk.Widget).removeCssClass("nested");
        gtk_accessible_reset_state(
            @ptrCast(self.as(gtk.Widget)),
            GTK_ACCESSIBLE_STATE_EXPANDED,
        );
    }

    fn rebind(self: *Self) void {
        const priv = self.private();

        self.clearBindings();

        const item = priv.item orelse {
            self.resetVisualState();
            return;
        };

        // Item present but page missing: clear any per-bind state a previous
        // bind may have left so a recycled row doesn't show stale visuals.
        const page = item.getPage() orelse {
            self.resetVisualState();
            return;
        };
        const tab = gobject.ext.cast(Tab, page.getChild());

        // Update indentation and nesting indicator based on depth
        const depth = item.getDepth();
        const indent_px: c_int = @intCast(depth * 16);
        const widget = self.as(gtk.Widget);
        widget.setMarginStart(indent_px);
        if (depth > 0) {
            widget.addCssClass("nested");
        } else {
            widget.removeCssClass("nested");
        }

        const child_count = item.getChildCount();
        const has_children = child_count > 0;
        const expand_widget = priv.expand_btn.as(gtk.Widget);
        expand_widget.setVisible(@intFromBool(has_children));
        expand_widget.setSensitive(@intFromBool(has_children));

        const is_collapsed = if (tab) |t| t.getCollapsed() else false;
        const virtually_expanded = item.getVirtuallyExpanded();

        // Virtually expanded: show expanded chevron with highlight
        // Truly collapsed: show collapsed chevron
        // Truly expanded: show expanded chevron
        if (virtually_expanded) {
            priv.expand_btn.setIconName("go-down-symbolic");
            expand_widget.setTooltipText(i18n._("Collapse"));
            expand_widget.addCssClass("virtually-expanded");
        } else if (is_collapsed) {
            priv.expand_btn.setIconName("go-next-symbolic");
            expand_widget.setTooltipText(i18n._("Expand"));
            expand_widget.removeCssClass("virtually-expanded");
        } else {
            priv.expand_btn.setIconName("go-down-symbolic");
            expand_widget.setTooltipText(i18n._("Collapse"));
            expand_widget.removeCssClass("virtually-expanded");
        }

        // Communicate expand/collapse state to screen readers
        // Virtually expanded tabs appear expanded visually
        const appears_expanded = !is_collapsed or virtually_expanded;
        if (has_children) {
            gtk_accessible_update_state(
                @ptrCast(self.as(gtk.Widget)),
                GTK_ACCESSIBLE_STATE_EXPANDED,
                @as(c_int, @intFromBool(appears_expanded)),
                @as(c_int, -1),
            );
        } else {
            gtk_accessible_reset_state(
                @ptrCast(self.as(gtk.Widget)),
                GTK_ACCESSIBLE_STATE_EXPANDED,
            );
        }

        // Show child count when truly collapsed (not virtually expanded)
        const show_count = is_collapsed and !virtually_expanded and has_children;
        priv.child_count_label.as(gtk.Widget).setVisible(@intFromBool(show_count));
        if (show_count) {
            var buf: [8]u8 = undefined;
            // Silently falls back to "(?)" for counts that don't fit (> 99,999).
            const count_str = std.fmt.bufPrintZ(&buf, "({d})", .{child_count}) catch "(?)";
            priv.child_count_label.setLabel(count_str);
        }

        priv.icon_binding = page.as(gobject.Object).bindProperty(
            "icon",
            priv.icon.as(gobject.Object),
            "gicon",
            .{ .sync_create = true },
        );

        priv.title_binding = page.as(gobject.Object).bindProperty(
            "title",
            priv.title.as(gobject.Object),
            "label",
            .{ .sync_create = true },
        );

        // Match tabbar behavior: show pwd as tooltip
        if (tab) |t| {
            priv.tooltip_binding = t.as(gobject.Object).bindProperty(
                "tooltip",
                priv.title.as(gobject.Object),
                "tooltip-text",
                .{ .sync_create = true },
            );
        }
    }

    fn clearBindings(self: *Self) void {
        const priv = self.private();

        if (priv.icon_binding) |binding| {
            binding.unbind();
            priv.icon_binding = null;
        }

        if (priv.title_binding) |binding| {
            binding.unbind();
            priv.title_binding = null;
        }

        if (priv.tooltip_binding) |binding| {
            binding.unbind();
            priv.tooltip_binding = null;
        }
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
            gobject.ext.ensureType(TreeTabItem);
            gtk.Widget.Class.setTemplateFromResource(
                class.as(gtk.Widget.Class),
                comptime gresource.blueprint(.{
                    .major = 1,
                    .minor = 5,
                    .name = "tab-tree-row",
                }),
            );

            gobject.ext.registerProperties(class, &.{
                properties.item.impl,
            });

            class.bindTemplateChildPrivate("tab_row", .{});
            class.bindTemplateChildPrivate("expand_btn", .{});
            class.bindTemplateChildPrivate("icon", .{});
            class.bindTemplateChildPrivate("title", .{});
            class.bindTemplateChildPrivate("child_count_label", .{});
            class.bindTemplateChildPrivate("close_btn", .{});

            class.bindTemplateCallback("notify_item", &propItem);
            class.bindTemplateCallback("expand_clicked", &expandClicked);
            class.bindTemplateCallback("close_clicked", &closeClicked);

            signals.@"close-request".impl.register(.{});
            signals.@"expand-toggle".impl.register(.{});

            gobject.Object.virtual_methods.dispose.implement(class, &dispose);
        }

        pub const as = C.Class.as;
        pub const bindTemplateChildPrivate = C.Class.bindTemplateChildPrivate;
        pub const bindTemplateCallback = C.Class.bindTemplateCallback;
    };
};
