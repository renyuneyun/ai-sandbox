# bash completion for ai-sandbox and its aliases (asb / asb-claude / asb-codex /
# asb-opencode). The OpenCode server/UI subcommands moved to oc-sandbox; this
# file completes the interactive surface (plus the temporary `oc` alias). Keep
# in sync with the launcher's --help text when options, tools, or aliases change
# (see docs/development.md).
_ai_sandbox() {
    local cur prev i
    cur="${COMP_WORDS[COMP_CWORD]}"
    prev="${COMP_WORDS[COMP_CWORD-1]}"

    # Everything after a bare -- belongs to the selected tool; defer to the
    # shell's default (file) completion there.
    for ((i = 1; i < COMP_CWORD; i++)); do
        [[ "${COMP_WORDS[i]}" == "--" ]] && return 0
    done

    if [[ "${COMP_WORDS[1]:-}" == "overlays" ]]; then
        case "$prev" in
            overlays)
                COMPREPLY=($(compgen -W "list ls rm prune --help -h" -- "$cur"))
                return 0
                ;;
            rm)
                if [[ "$cur" == -* ]]; then
                    COMPREPLY=($(compgen -W "--legacy --help -h" -- "$cur"))
                    return 0
                fi
                ;;
            prune)
                if [[ "$cur" == -* ]]; then
                    COMPREPLY=($(compgen -W "--empty --older-than --help -h" -- "$cur"))
                    return 0
                fi
                ;;
        esac
    fi

    case "$prev" in
        --tool)
            COMPREPLY=($(compgen -W "claude codex opencode" -- "$cur"))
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
        --mount)
            COMPREPLY=($(compgen -d -- "$cur"))
            return 0
            ;;
        --auto-symlinks-mode)
            COMPREPLY=($(compgen -W "ro rw" -- "$cur"))
            return 0
            ;;
        --deny)
            COMPREPLY=($(compgen -f -- "$cur"))
            return 0
            ;;
    esac

    if [[ "$cur" == -* ]]; then
        COMPREPLY=($(compgen -W "--help -h --version -V --tool --git-preset --git-allow --git-block --git-identity-name --git-identity-email --no-git-host-config --allow-local-git --runtime --read-home --mount --auto-symlinks-mode --browser --no-browser --browser-url --deny --no-mounts --no-language-caches --no-android --xdg-cache --no-xdg-cache --no-git-worktree --no-auto-symlinks --no-claude-config --no-codex-config --no-opencode-config --no-opencode-data --no-opencode-cache --no-opencode-state --" -- "$cur"))
        return 0
    fi

    # The optional workspace argument, the `overlays` subcommand, and the
    # temporary `oc` alias.
    COMPREPLY=($(compgen -W "oc overlays" -- "$cur") $(compgen -d -- "$cur"))
    return 0
}

complete -F _ai_sandbox ai-sandbox asb asb-claude asb-codex asb-opencode