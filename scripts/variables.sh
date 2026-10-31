# tmux-park option names and defaults.
# Every @park-* option the plugin understands is declared here and nowhere else.

default_park_dir=""            # empty => computed in helpers.sh (XDG)
park_dir_option="@park-dir"

default_capture_contents="on"
capture_contents_option="@park-capture-pane-contents"

default_capture_area="visible"          # visible | full | off
capture_area_option="@park-capture-area"

default_restore_processes="on"
restore_processes_option="@park-restore-processes"

default_confirm="busy"                  # busy | always | never
confirm_option="@park-confirm"

default_safe_commands="zsh bash sh fish tmux dash ksh"
safe_commands_option="@park-safe-commands"

default_refuse_commands="ssh mosh sudo psql mysql docker vagrant"
refuse_commands_option="@park-refuse-commands"

default_restore_timeout="6"             # seconds to wait for a shell prompt
restore_timeout_option="@park-restore-timeout"

default_install_hook="on"
install_hook_option="@park-install-resurrect-hook"

default_patch_last="on"
patch_last_option="@park-patch-resurrect-last"

default_stale_days="90"
stale_days_option="@park-stale-days"

default_vim_mode="on"                   # on | off
vim_mode_option="@park-vim-mode"

# Key bindings: unset by default. The plugin binds nothing unless the user opts in.
menu_key_option="@park-menu-key"
window_key_option="@park-window-key"
session_key_option="@park-session-key"
list_key_option="@park-list-key"

# Internal bookkeeping (set by the plugin, not by the user).
saved_hook_option="@park-saved-hook-post-save-layout"
# Self-detection token for our resurrect hook. It must be part of the command
# itself: resurrect runs hooks with `eval "$hook $args"`, so a trailing
# `# marker` comment would swallow the save-file argument that follows it.
hook_marker="hook_post_save_layout.sh"
