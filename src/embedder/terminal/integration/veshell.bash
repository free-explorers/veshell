# Veshell terminal integration for bash, read with --rcfile in place of
# ~/.bashrc, which it reads first.
#
# The tile's own history is loaded after the global one, so the up arrow walks
# the tile's commands first while Ctrl+R still finds every command. Each
# command is appended to both files at the next prompt. The working directory
# is reported at each prompt (OSC 7).
#
# Without the tile's file (the tile is private, or became so), no command is
# kept, in either history.

if [ -r "$HOME/.bashrc" ]; then
    . "$HOME/.bashrc"
fi

if [ -n "$VESHELL_TERMINAL_HISTORY" ]; then
    __veshell_history=$VESHELL_TERMINAL_HISTORY
    __veshell_pending=$VESHELL_TERMINAL_HISTORY.pending
    unset VESHELL_TERMINAL_HISTORY
    # Without it, bash would overwrite the global history at exit with the
    # list in memory, the tile's commands included.
    shopt -s histappend
    __veshell_loaded=

    __veshell_prompt() {
        local status=$? line
        # bash reads the global history after this file: the tile's is read
        # at the first prompt, to come after it.
        if [ -z "$__veshell_loaded" ]; then
            __veshell_loaded=1
            if [ -r "$__veshell_history" ]; then
                builtin history -r "$__veshell_history"
            fi
        fi
        if [ ! -e "$__veshell_history" ]; then
            unset HISTFILE
        elif builtin history -a "$__veshell_pending" &&
            [ -s "$__veshell_pending" ]; then
            while IFS= read -r line || [ -n "$line" ]; do
                printf '%s\n' "$line" >>"$__veshell_history"
                if [ -n "$HISTFILE" ]; then
                    printf '%s\n' "$line" >>"$HISTFILE"
                fi
            done <"$__veshell_pending"
            : >"$__veshell_pending"
        fi
        local path=${PWD//%/%25}
        path=${path//$'\n'/%0A}
        path=${path//$'\e'/%1B}
        path=${path//$'\a'/%07}
        printf '\e]7;file://%s%s\e\\' "$HOSTNAME" "$path"
        return $status
    }

    if [[ "$(declare -p PROMPT_COMMAND 2>/dev/null)" == "declare -a"* ]]; then
        PROMPT_COMMAND=(__veshell_prompt "${PROMPT_COMMAND[@]}")
    else
        PROMPT_COMMAND="__veshell_prompt${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
    fi
fi
