We are working on a feature to add vertical tree style tab panel to Ghostty terminal in the GTK frontend.

Since the feature is out-of-scope for upstream Ghostty, we want to have maintainable set of patches to rebase on upstream branch and keep up with changes.
Therefore most let's keep majority of custom code under our own directory: src/apprt/gtk/tabtree/
Then we will surgically hook into necessary places in Ghostty sources, minimizing changes and potential conflicts in existing files.

Build with `nix-shell --command "zig build --color off"` to hide progress indicators and only show the compile errors.

## NEVER pipe zig build output

❌ `zig build --color off 2>&1 | head -50` ❌
❌ `zig build --color off | head` ❌

Zig's build output should not be truncated. Wait for full output.

Adwaita source code: https://github.com/GNOME/libadwaita
GTK4 source code: https://github.com/GNOME/gtk


@AGENTS.md
