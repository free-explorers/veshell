# Veshell terminal integration for zsh, read through ZDOTDIR.
#
# ZDOTDIR is given back first, so zsh then reads the user's own startup files
# as usual. Once they ran (the first prompt), the tile's own history is loaded
# after the global one: the up arrow walks the tile's commands first while
# Ctrl+R still finds every command. Each command is also appended to the
# tile's file, and the working directory is reported at each prompt (OSC 7).
#
# Without the tile's file (the tile is private, or became so), no command is
# kept, in either history.

if [[ -n ${VESHELL_ZDOTDIR+set} ]]; then
    ZDOTDIR=$VESHELL_ZDOTDIR
    unset VESHELL_ZDOTDIR
else
    unset ZDOTDIR
fi

if [[ -r ${ZDOTDIR:-$HOME}/.zshenv ]]; then
    source ${ZDOTDIR:-$HOME}/.zshenv
fi

if [[ -o interactive && -n $VESHELL_TERMINAL_HISTORY ]]; then
    typeset -g __veshell_history=$VESHELL_TERMINAL_HISTORY
    unset VESHELL_TERMINAL_HISTORY

    __veshell_add() {
        local line=${1%%$'\n'}
        if [[ ! -e $__veshell_history ]]; then
            unset HISTFILE
            # In this shell's memory only.
            return 2
        fi
        [[ -n $line ]] || return 0
        # The history file's own format: a newline inside a command is
        # escaped.
        print -r -- ${line//$'\n'/\\$'\n'} >>$__veshell_history
        return 0
    }

    __veshell_cwd() {
        local path=${PWD//\%/%25}
        path=${path//$'\n'/%0A}
        path=${path//$'\e'/%1B}
        path=${path//$'\a'/%07}
        print -rn -- $'\e]7;file://'$HOST$path$'\e\\'
    }

    __veshell_setup() {
        add-zsh-hook -d precmd __veshell_setup
        if [[ -r $__veshell_history ]]; then
            fc -R $__veshell_history
        else
            unset HISTFILE
        fi
        add-zsh-hook zshaddhistory __veshell_add
        add-zsh-hook precmd __veshell_cwd
        __veshell_cwd
    }

    autoload -Uz add-zsh-hook
    add-zsh-hook precmd __veshell_setup
fi
