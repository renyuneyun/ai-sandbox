# bash completion for oc-sandbox and its alias (ocs). Keep in sync with the
# oc-sandbox --help text (see docs/development.md).
_oc_sandbox() {
    local cur prev i
    cur="${COMP_WORDS[COMP_CWORD]}"
    prev="${COMP_WORDS[COMP_CWORD-1]}"

    case "$prev" in
        --tool)
            COMPREPLY=($(compgen -W "opencode" -- "$cur"))
            return 0
            ;;
        --git-preset)
            COMPREPLY=($(compgen -W "strict daily relaxed" -- "$cur"))
            return 0
            ;;
        --runtime)
            COMPREPLY=($(compgen -W "auto docker bwrap seatbelt" -- "$cur"))
            return 0
            ;;
        --hostname|--ui-host)
            COMPREPLY=($(compgen -W "all lo" -- "$cur"))
            return 0
            ;;
        --openchamber-mode)
            COMPREPLY=($(compgen -W "auto cli app" -- "$cur"))
            return 0
            ;;
        --mount)
            COMPREPLY=($(compgen -d -- "$cur"))
            return 0
            ;;
        --auto-symlinks-mode)
            COMPREPLY=($(compgen -W "ro rw" -- "$cur"))
            return 0
            ;;
        --deny|--openchamber-bin|--openchamber-app)
            COMPREPLY=($(compgen -f -- "$cur"))
            return 0
            ;;
        --openchamber-data-dir)
            COMPREPLY=($(compgen -d -- "$cur"))
            return 0
            ;;
        --server-password-file|--ui-password-file)
            COMPREPLY=($(compgen -f -- "$cur"))
            return 0
            ;;
        --port|--ui-port)
            return 0
            ;;
        serve)
            COMPREPLY=($(compgen -W "start stop attach" -- "$cur"))
            return 0
            ;;
        openchamber)
            COMPREPLY=($(compgen -W "start stop" -- "$cur"))
            return 0
            ;;
    esac

    if [[ "${COMP_WORDS[1]:-}" == serve ]]; then
        if [[ "$cur" == -* ]]; then
            COMPREPLY=($(compgen -W "-h --help --tool --git-preset --git-allow --git-block --git-identity-name --git-identity-email --no-git-host-config --hostname --port --headless --server-password-file --allow-local-git --runtime --read-home --mount --auto-symlinks-mode --browser --no-browser --browser-url --deny --no-mounts --no-language-caches --no-android --xdg-cache --no-xdg-cache --no-git-worktree --no-auto-symlinks --no-claude-config --no-codex-config --no-opencode-config --no-opencode-data --no-opencode-cache --no-opencode-state" -- "$cur"))
        else
            COMPREPLY=($(compgen -d -- "$cur"))
        fi
        return 0
    fi

    if [[ "${COMP_WORDS[1]:-}" == openchamber ]]; then
        if [[ "$cur" == -* ]]; then
            COMPREPLY=($(compgen -W "-h --help --tool --git-preset --git-allow --git-block --git-identity-name --git-identity-email --no-git-host-config --hostname --port --ui-port --ui-host --openchamber-mode --openchamber-bin --openchamber-app --openchamber-data-dir --server-password-file --ui-password-file --keep-server --allow-local-git --runtime --read-home --mount --auto-symlinks-mode --browser --no-browser --browser-url --deny --no-mounts --no-language-caches --no-android --xdg-cache --no-xdg-cache --no-git-worktree --no-auto-symlinks --no-claude-config --no-codex-config --no-opencode-config --no-opencode-data --no-opencode-cache --no-opencode-state" -- "$cur"))
        else
            COMPREPLY=($(compgen -d -- "$cur"))
        fi
        return 0
    fi

    if [[ "${COMP_WORDS[1]:-}" == list || "${COMP_WORDS[1]:-}" == ls ]]; then
        [[ "$cur" == -* ]] && COMPREPLY=($(compgen -W "-h --help" -- "$cur"))
        return 0
    fi

    # The subcommand, then the optional workspace directory.
    COMPREPLY=($(compgen -W "serve openchamber list ls" -- "$cur") $(compgen -d -- "$cur"))
    return 0
}

complete -F _oc_sandbox oc-sandbox ocs