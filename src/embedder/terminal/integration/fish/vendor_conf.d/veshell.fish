# Veshell terminal integration for fish, read through XDG_DATA_DIRS.
#
# The tile's commands go to a history session of their own (fish_history),
# which the up arrow and Ctrl+R search; each one is also appended to the
# global history. The working directory is reported at each change (OSC 7).

if set -q VESHELL_XDG_DATA_DIRS
    if test -n "$VESHELL_XDG_DATA_DIRS"
        set -gx XDG_DATA_DIRS (string split : -- $VESHELL_XDG_DATA_DIRS)
    else
        set -e XDG_DATA_DIRS
    end
    set -e VESHELL_XDG_DATA_DIRS
end

if status is-interactive; and set -q VESHELL_FISH_HISTORY
    set -g fish_history $VESHELL_FISH_HISTORY
    set -e VESHELL_FISH_HISTORY

    function __veshell_add --on-event fish_postexec
        set -l command $argv[1]
        if test -z "$command"; or string match -q -- ' *' $command
            return
        end
        set -l data_home ~/.local/share
        if set -q XDG_DATA_HOME
            set data_home $XDG_DATA_HOME
        end
        set -l escaped (string replace -a -- '\\' '\\\\' $command | string join '\n')
        printf -- '- cmd: %s\n  when: %s\n' $escaped (date +%s) >>$data_home/fish/fish_history
    end

    function __veshell_cwd --on-variable PWD
        set -l path (string replace -a -- % %25 $PWD)
        printf '\e]7;file://%s%s\e\\' $hostname $path
    end
    __veshell_cwd
end
