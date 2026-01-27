const std = @import("std");
const adw = @import("adw");
const gio = @import("gio");
const gobject = @import("gobject");
const gtk = @import("gtk");

const Common = @import("../class.zig").Common;
const TreeTabItem = @import("list_model.zig").TreeTabItem;

const log = std.log.scoped(.gtk_tab_tree_selection_model);

/// A SelectionModel that derives selection state from a TabView's selected-page.
///
/// This model wraps a ListModel (typically TabTreeListModel or TabView's pages)
/// and exposes selection based solely on which page is currently selected in the
/// TabView. Unlike SingleSelection, this model ignores selection requests from
/// the ListView (e.g., on hover) and only changes selection when the TabView's
/// selected-page changes.
pub const TabTreeSelectionModel = extern struct {
    const Self = @This();
    parent_instance: Parent,

    pub const Parent = gobject.Object;
    pub const Implements = [_]type{ gio.ListModel, gtk.SelectionModel };

    pub const getGObjectType = gobject.ext.defineClass(Self, .{
        .name = "GhosttyTabTreeSelectionModel",
        .instanceInit = &init,
        .classInit = &Class.init,
        .parent_class = &Class.parent,
        .private = .{ .Type = Private, .offset = &Private.offset },
        .implements = &.{
            gobject.ext.implement(gio.ListModel, .{ .init = &listModelIfaceInit }),
            gobject.ext.implement(gtk.SelectionModel, .{ .init = &selectionModelIfaceInit }),
        },
    });

    const Private = struct {
        /// The TabView we're tracking for selection state.
        view: ?*adw.TabView = null,

        /// The underlying list model (can be TabTreeListModel or TabView's pages).
        model: ?*gio.ListModel = null,

        /// Signal handler ID for notify::selected-page.
        selected_page_handler: c_ulong = 0,

        /// Signal handler IDs for the underlying model.
        items_changed_handler: c_ulong = 0,

        /// Cached selected position to avoid repeated O(n) scans.
        /// null means the cache is invalid and needs recomputation.
        cached_selected_position: CachedPosition = .invalid,

        pub var offset: c_int = 0;
    };

    const CachedPosition = union(enum) {
        invalid,
        none,
        position: c_uint,
    };

    fn init(self: *Self, _: *Class) callconv(.c) void {
        _ = self;
    }

    //---------------------------------------------------------------
    // Public API

    /// Create a new TabTreeSelectionModel for the given TabView.
    /// Uses TabView's pages model as the underlying list model.
    pub fn new(view: *adw.TabView) *Self {
        const self: *Self = @ptrCast(@alignCast(gobject.ext.newInstance(Self, .{})));
        self.setView(view);
        const pages = view.getPages();
        defer pages.as(gobject.Object).unref();
        self.setModel(pages.as(gio.ListModel));
        return self;
    }

    /// Create a new TabTreeSelectionModel with a custom underlying model.
    /// The model should contain TabPage items (e.g., TabTreeListModel).
    pub fn newWithModel(view: *adw.TabView, model: *gio.ListModel) *Self {
        const self: *Self = @ptrCast(@alignCast(gobject.ext.newInstance(Self, .{})));
        self.setView(view);
        self.setModel(model);
        return self;
    }

    /// Set the TabView to track for selection state.
    pub fn setView(self: *Self, view: ?*adw.TabView) void {
        const priv = self.private();

        // Disconnect from old view
        if (priv.view) |old_view| {
            if (priv.selected_page_handler != 0) {
                gobject.signalHandlerDisconnect(
                    old_view.as(gobject.Object),
                    priv.selected_page_handler,
                );
                priv.selected_page_handler = 0;
            }
            old_view.unref();
        }

        priv.view = view;

        if (view) |v| {
            _ = v.ref();

            priv.selected_page_handler = gobject.Object.signals.notify.connect(
                v.as(gobject.Object),
                *Self,
                notifySelectedPage,
                self,
                .{ .detail = "selected-page" },
            );
        }
    }

    /// Set the underlying list model.
    pub fn setModel(self: *Self, model: ?*gio.ListModel) void {
        const priv = self.private();

        // Disconnect from old model
        if (priv.model) |old_model| {
            if (priv.items_changed_handler != 0) {
                gobject.signalHandlerDisconnect(
                    old_model.as(gobject.Object),
                    priv.items_changed_handler,
                );
                priv.items_changed_handler = 0;
            }
            old_model.unref();
        }

        priv.model = model;

        if (model) |m| {
            _ = m.ref();

            priv.items_changed_handler = gio.ListModel.signals.items_changed.connect(
                m,
                *Self,
                modelItemsChanged,
                self,
                .{},
            );
        }
    }

    pub fn getView(self: *Self) ?*adw.TabView {
        return self.private().view;
    }

    pub fn getModel(self: *Self) ?*gio.ListModel {
        return self.private().model;
    }

    //---------------------------------------------------------------
    // Signal handlers

    fn notifySelectedPage(
        _: *gobject.Object,
        _: *gobject.ParamSpec,
        self: *Self,
    ) callconv(.c) void {
        const priv = self.private();
        priv.cached_selected_position = .invalid;

        const model = priv.model orelse return;
        const n_items = model.getNItems();
        if (n_items > 0) {
            gtk.SelectionModel.selectionChanged(
                self.as(gtk.SelectionModel),
                0,
                @intCast(n_items),
            );
        }
    }

    fn modelItemsChanged(
        _: *gio.ListModel,
        position: c_uint,
        removed: c_uint,
        added: c_uint,
        self: *Self,
    ) callconv(.c) void {
        self.private().cached_selected_position = .invalid;

        gio.ListModel.itemsChanged(
            self.as(gio.ListModel),
            position,
            removed,
            added,
        );
    }

    //---------------------------------------------------------------
    // ListModel interface implementation

    fn listModelIfaceInit(iface: *gio.ListModel.Iface) callconv(.c) void {
        gio.ListModel.virtual_methods.get_item_type.implement(iface, &listModelGetItemType);
        gio.ListModel.virtual_methods.get_n_items.implement(iface, &listModelGetNItems);
        gio.ListModel.virtual_methods.get_item.implement(iface, &listModelGetItem);
    }

    fn listModelGetItemType(list_model: *gio.ListModel) callconv(.c) gobject.Type {
        const self: *Self = @ptrCast(@alignCast(list_model));
        const priv = self.private();
        const model = priv.model orelse return TreeTabItem.getGObjectType();
        return model.getItemType();
    }

    fn listModelGetNItems(list_model: *gio.ListModel) callconv(.c) c_uint {
        const self: *Self = @ptrCast(@alignCast(list_model));
        const priv = self.private();
        const model = priv.model orelse return 0;
        return model.getNItems();
    }

    fn listModelGetItem(list_model: *gio.ListModel, position: c_uint) callconv(.c) ?*gobject.Object {
        const self: *Self = @ptrCast(@alignCast(list_model));
        const priv = self.private();
        const model = priv.model orelse return null;
        const item = model.getItem(position) orelse return null;
        return @ptrCast(@alignCast(item));
    }

    //---------------------------------------------------------------
    // SelectionModel interface implementation

    fn selectionModelIfaceInit(iface: *gtk.SelectionModel.Iface) callconv(.c) void {
        gtk.SelectionModel.virtual_methods.is_selected.implement(iface, &selectionModelIsSelected);
        gtk.SelectionModel.virtual_methods.get_selection_in_range.implement(iface, &selectionModelGetSelectionInRange);
        gtk.SelectionModel.virtual_methods.select_item.implement(iface, &selectionModelSelectItem);
        gtk.SelectionModel.virtual_methods.unselect_item.implement(iface, &selectionModelUnselectItem);
        gtk.SelectionModel.virtual_methods.select_range.implement(iface, &selectionModelSelectRange);
        gtk.SelectionModel.virtual_methods.unselect_range.implement(iface, &selectionModelUnselectRange);
        gtk.SelectionModel.virtual_methods.select_all.implement(iface, &selectionModelSelectAll);
        gtk.SelectionModel.virtual_methods.unselect_all.implement(iface, &selectionModelUnselectAll);
        gtk.SelectionModel.virtual_methods.set_selection.implement(iface, &selectionModelSetSelection);
    }

    /// Find the position of the selected page in our model.
    /// Uses a cache that is invalidated on selected-page and items-changed.
    fn findSelectedPosition(self: *Self) ?c_uint {
        const priv = self.private();

        return switch (priv.cached_selected_position) {
            .invalid => {
                const result = self.computeSelectedPosition();
                priv.cached_selected_position = if (result) |pos| .{ .position = pos } else .none;
                return result;
            },
            .none => null,
            .position => |pos| pos,
        };
    }

    fn computeSelectedPosition(self: *Self) ?c_uint {
        const priv = self.private();
        const view = priv.view orelse return null;
        const model = priv.model orelse return null;
        const selected_page = view.getSelectedPage() orelse return null;

        const n_items = model.getNItems();
        for (0..n_items) |i| {
            const item = model.getItem(@intCast(i)) orelse continue;
            const item_obj: *gobject.Object = @ptrCast(@alignCast(item));
            defer item_obj.unref();

            const tree_item = gobject.ext.cast(TreeTabItem, item_obj);
            const page = if (tree_item) |ti|
                ti.getPage()
            else
                gobject.ext.cast(adw.TabPage, item_obj);

            if (page) |p| {
                if (p == selected_page) {
                    return @intCast(i);
                }
            }
        }
        return null;
    }

    fn selectionModelIsSelected(selection_model: *gtk.SelectionModel, position: c_uint) callconv(.c) c_int {
        const self: *Self = @ptrCast(@alignCast(selection_model));
        const selected_position = self.findSelectedPosition() orelse return @intFromBool(false);
        return @intFromBool(selected_position == position);
    }

    fn selectionModelGetSelectionInRange(
        selection_model: *gtk.SelectionModel,
        position: c_uint,
        n_items: c_uint,
    ) callconv(.c) *gtk.Bitset {
        const self: *Self = @ptrCast(@alignCast(selection_model));
        const bitset = gtk.Bitset.newEmpty();

        const selected_position = self.findSelectedPosition() orelse return bitset;
        if (selected_position >= position and selected_position < position + n_items) {
            _ = bitset.add(selected_position);
        }

        return bitset;
    }

    fn selectionModelSelectItem(
        _: *gtk.SelectionModel,
        _: c_uint,
        _: c_int, // unselect_rest
    ) callconv(.c) c_int {
        // Reject selection changes from ListView (e.g., on hover).
        // Tab switching is handled by ListView's activate signal (click).
        return @intFromBool(false);
    }

    fn selectionModelUnselectItem(
        _: *gtk.SelectionModel,
        _: c_uint,
    ) callconv(.c) c_int {
        // Single selection - can't unselect
        return @intFromBool(false);
    }

    fn selectionModelSelectRange(
        _: *gtk.SelectionModel,
        _: c_uint,
        _: c_uint,
        _: c_int,
    ) callconv(.c) c_int {
        // Single selection - range selection not supported
        return @intFromBool(false);
    }

    fn selectionModelUnselectRange(
        _: *gtk.SelectionModel,
        _: c_uint,
        _: c_uint,
    ) callconv(.c) c_int {
        return @intFromBool(false);
    }

    fn selectionModelSelectAll(_: *gtk.SelectionModel) callconv(.c) c_int {
        return @intFromBool(false);
    }

    fn selectionModelUnselectAll(_: *gtk.SelectionModel) callconv(.c) c_int {
        return @intFromBool(false);
    }

    fn selectionModelSetSelection(
        _: *gtk.SelectionModel,
        _: *gtk.Bitset,
        _: *gtk.Bitset,
    ) callconv(.c) c_int {
        return @intFromBool(false);
    }

    //---------------------------------------------------------------
    // Virtual methods

    fn dispose(self: *Self) callconv(.c) void {
        self.setModel(null);
        self.setView(null);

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
