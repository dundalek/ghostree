<!-- LOGO -->
<h1>
<p align="center">
  <img src="images/gnome-green/512.png" alt="Logo" width="128">
  <br>Ghostree
</h1>
  <p align="center">
    Vertical tree tabs for <a href="https://ghostty.org/">Ghostty</a> terminal emulator.
  </p>
</p>

## About

Inspired by [Tree Style Tab](https://addons.mozilla.org/en-US/firefox/addon/tree-style-tab/) browser extension which is great. Terminals should have vertical tree tabs too.

The full power comes with grouping tabs into a nested hierarchy.

This is very useful for organizing shells by project or task, collapsing tabs to help with context switching:

![Tab Tree](https://github.com/user-attachments/assets/43437744-5d47-49bb-9050-8947feb95e93)

If you don't nest child tabs, you can use it as a more traditional basic vertical list:

![Tab List](https://github.com/user-attachments/assets/19b86b79-13f5-4c8d-b9c9-73e9d5e80a8b)

This project serves as a ground for experimentation, the goal is to track and rebase patches on top of Ghostty releases.
Possibility of upstreaming seems unlikely since vertical tabs are a custom UI which is not inline with [design goals](https://github.com/ghostty-org/ghostty/discussions/2549#discussioncomment-11105331) of Ghostty.

It is only implemented for the GTK frontend (Linux).

## Install

Easiest way to install is with Nix. Try it without installing:

```
nix run github:dundalek/ghostree
```

Install into your profile:

```
nix profile install github:dundalek/ghostree
```

Ghostree installs as its own `ghostree` binary with a separate desktop entry and icon,
it runs alongside an existing Ghostty without conflicting (terminfo, shell integration, etc. are shared).
If you hit a bug in the fork you can launch and fall back stock Ghostty at any time.

### Build from source

For non-Nix setups, clone the repo and follow the upstream
[build instructions](https://ghostty.org/docs/install/build#linux):

```
git clone https://github.com/dundalek/ghostree.git
cd ghostree
```

## Guide

Use `Ctrl+Alt+Shift+T` to create `New Child Tab` nested under current tab.

The original `Ctrl+Shift+T` to create `New Tab` works with slight modification and creates a new tab under the same parent as current tab.

Drag and Drop is supported to change order of tabs.
Dropping a tab onto another will nest it as a child tab.

Use `Toggle Tab Tree` action from the command palette to toggle between vertical and horizontal tabs.
This is useful in case you need more space. When in horizontal tabs mode, the behavior should be the same as Ghostty.

See [spec](./spec.md) for more technical details.

## Limitations

- Full model rebuild on every change and inefficient algorithms for tree traversal, needs further optimization.
- No drag and drop between horizontal tab bar and vertical tab panel.
  Drag and drop from panel in one window to panel in another window works though.
- Missing UI polish vs original Adwaita TabBar:
  - Showing elipsis instead of fade for long tab titles
      - AdwFadingLabel is a **private** widget in libadwaita (`adw-fading-label-private.h`), used internally by AdwTabBar for the tab title fade effect. It is not part of the public API.
  - No faded gradient on top/bottom edge when scrolling.

## AI disclosure

Used Claude Code with Opus 4.5 heavily for the initial implementation, been sculpting the code back into shape, but there are still more cleanups needed.
If the project gets some popularity, we should add a test suite.

As a side note this is a second implementation.
First iteration showed promise, but due to the agent picking GtkTreeListModel, trying to add drag and drop support turned into a buggy mess trying to synchronize the state and ended up beyond saving.

After scrapping I had to read [gtk docs on lists](https://docs.gtk.org/gtk4/section-list-widget.html) and had to make the decision to build our own list model.
Then for the second iteration the process was to implement drag and drop and iron out issues on the simple list first.
Then only after the foundations were in place, extended it with tree support.
