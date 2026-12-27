# oops: zsh hooks. Put this line in ~/.zshrc, after whatever puts oops's Ruby
# on PATH and as early as possible after that:
#
#   eval "$(oops init zsh)"
#
# On a terminal that is not recorded yet, the shell is started again under
# `oops record` (a pty relay). Inside the recorded shell the hooks write
# invisible APC markers around every command:
#
#   ESC _ oops;start;<seq>;<epoch>;<base64 cwd>;<base64 cmd> ESC \
#   ESC _ oops;end;<seq>;<exit> ESC \
#
# "Recorded" means $OOPS_TTY (set by the relay) names this very terminal, so
# shells started from a recorded one on another tty (tmux, GUI terminals)
# get recorded on their own, and `exec zsh` on the same tty is not recorded
# twice. Markers go straight to the terminal device, so a redirected stdout
# never receives them.
# `zsh -ic 'cmd'` and `zsh -i script` are left alone so the command runs.
if [[ -o interactive && -t 0 && -t 1 && -n "${TTY:-}" && -z "${OOPS_DISABLE:-}" &&
      -z "${ZSH_EXECUTION_STRING:-}" && -z "${ZSH_SCRIPT:-}" ]]; then
  __oops_bin=__OOPS_BIN__
  # The shell that loaded this snippet; doctor and the hint read it.
  export __OOPS_SHELL=zsh
  if [[ "${OOPS_TTY:-}" != "$TTY" ]]; then
    # A failed exec ends zsh, so check first; without the binary the shell
    # simply runs unrecorded.
    if command -v "$__oops_bin" >/dev/null 2>&1; then
      # Restart this same zsh. A bare name (a login shell's "-zsh") could
      # find a different zsh on PATH, so a login shell uses $SHELL, the
      # login shell it was started as, and other bare names go through
      # `command -v`.
      __oops_zsh=${${ZSH_ARGZERO#-}:-zsh}
      if [[ "$__oops_zsh" != */* ]]; then
        if [[ "$ZSH_ARGZERO" == -* && "${SHELL:-}" == */"$__oops_zsh" && -x "$SHELL" ]]; then
          __oops_zsh=$SHELL
        else
          __oops_zsh=${$(command -v -- "$__oops_zsh" 2>/dev/null):-$__oops_zsh}
        fi
      fi
      # Ghostty injects its shell integration through ZDOTDIR and removes the
      # injection again, so the restarted shell would not get it. Note
      # whether this one has it (the integration sets _ghostty_state), so
      # the restarted shell can load it again; see the end of this block.
      if (( $+_ghostty_state )); then export __OOPS_GHOSTTY=1; else unset __OOPS_GHOSTTY; fi
      exec "$__oops_bin" record -- "$__oops_zsh"
    else
      print -ru2 -- "oops: cannot run $__oops_bin; recording disabled"
    fi
  else
    zmodload zsh/datetime 2>/dev/null
    autoload -Uz add-zsh-hook

    # The ";" before "}" keeps this valid with IGNORE_CLOSE_BRACES.
    __oops_b64() { printf '%s' "$1" | base64 | tr -d '\n'; }

    # $1 is the line as typed (empty if history is off; $3 is the full text
    # that runs). Very long lines are cut so the marker stays small.
    __oops_preexec() {
      emulate -L zsh
      local cmd=${1:-$3}
      __OOPS_SEQ=$(( __OOPS_SEQ + 1 ))
      __oops_open=$__OOPS_SEQ
      printf '\033_oops;start;%s;%s;%s;%s\033\\' "$__OOPS_SEQ" "${EPOCHSECONDS:-$(date +%s)}" \
        "$(__oops_b64 "$PWD")" "$(__oops_b64 "${cmd[1,8192]}")" 2>/dev/null >"$TTY"
    }

    # $? must be read before anything else runs; it is handed back unchanged.
    __oops_precmd() {
      local exit_status=$?
      emulate -L zsh
      if [[ -n "$__oops_open" ]]; then
        printf '\033_oops;end;%s;%s\033\\' "$__oops_open" "$exit_status" 2>/dev/null >"$TTY"
        __oops_open=
      fi
      return $exit_status
    }

    # Options may come before err, pick and grep; the other commands are only
    # known as the first word.
    __oops_complete() {
      local curcontext=$curcontext state state_descr line
      typeset -A opt_args
      local -a commands
      if (( CURRENT > 2 )); then
        case $words[2] in
          (init)
            _arguments '1: :' '2:shell:(zsh bash fish)'
            return
            ;;
          (clear)
            _arguments '1: :' '--all[Also empty the log of this tab]' '--dry-run[Say what would be removed, delete nothing]'
            return
            ;;
          (doctor | pause | resume | status) return 1 ;;
        esac
      fi
      _arguments -C \
        '-n[Copy the last N commands]:number of commands:' \
        '--github[Format for a GitHub issue or PR comment]' \
        '--time[Add the time each command started]' \
        '--output-only[Leave out the command line]' \
        '--show-secrets[Do not mask secrets]' \
        '(-p --print)'{-p,--print}'[Write the text to stdout]' \
        '--json[Write the commands as JSON to stdout]' \
        '--gist[Upload as a secret gist]' \
        '--pick[With grep, choose from the matches]' \
        '--all-tabs[Search the logs of every tab]' \
        '(- *)'{-v,--version}'[Print the version]' \
        '(- *)'{-h,--help}'[Print the help]' \
        '1:command:->command' '*: :' && return
      [[ $state == command ]] || return 1
      commands=(
        'err:Copy the last failed command'
        'pick:Choose from the last commands'
        'grep:Copy the last command that contains a text'
      )
      if (( CURRENT == 2 )); then
        commands+=(
          'init:Print the shell snippet'
          'doctor:Diagnose the setup'
          'pause:Stop recording'
          'resume:Start recording again'
          'status:Print whether this tab is recorded'
          'clear:Delete the logs of closed tabs'
        )
      fi
      _describe -t commands command commands
    }

    # compdef exists only after compinit, which usually runs below the oops
    # line or later still, and a second compinit forgets what was registered.
    # So this looks at each prompt whether oops has a completion.
    __oops_register_completion() {
      emulate -L zsh
      (( $+functions[compdef] )) || return 0
      [[ -n "${_comps[oops]:-}" ]] || compdef __oops_complete oops
    }

    # Once per shell process; sourcing ~/.zshrc again must not redo this.
    if [[ -z "${__oops_hooked:-}" ]]; then
      __oops_hooked=1
      __oops_open=
      case "${__OOPS_SEQ:-}" in ('' | *[!0-9]*) __OOPS_SEQ=0 ;; esac
      # Same pid as the shell that set __OOPS_PID: this shell replaced it
      # with `exec`, so that command (still open in the relay) is done.
      if [[ "${__OOPS_PID:-}" == "$$" && "$__OOPS_SEQ" != 0 ]]; then
        printf '\033_oops;end;%s;%s\033\\' "$__OOPS_SEQ" 0 2>/dev/null >"$TTY"
      fi
      # Exported so a nested shell on this tty continues the numbering.
      export __OOPS_SEQ
      export __OOPS_PID=$$
      # Shell parameters are not exported; oops doctor reads this one.
      export __OOPS_SHELL_VERSION=$ZSH_VERSION
    fi
    add-zsh-hook preexec __oops_preexec
    add-zsh-hook precmd __oops_precmd
    add-zsh-hook precmd __oops_register_completion

    # The shell this one replaced had Ghostty's integration (see above); load
    # it here too, as Ghostty documents for a manual setup. It does nothing
    # when it is already loaded. This comes after the hooks above, so
    # __oops_precmd stays the first precmd hook and sees $?.
    if [[ -n "${__OOPS_GHOSTTY:-}" && -n "${GHOSTTY_RESOURCES_DIR:-}" &&
          -r "$GHOSTTY_RESOURCES_DIR/shell-integration/zsh/ghostty-integration" ]]; then
      builtin source "$GHOSTTY_RESOURCES_DIR/shell-integration/zsh/ghostty-integration"
    fi
  fi
fi
