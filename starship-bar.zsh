# The Starship prompt's bar. Sourced by ~/.zshrc after `starship init zsh` and the bell hook.
#
# The Starship prompt is two lines: the "╭─…" bar and "╰─❯❯❯". On every resize zsh redraws its
# prompt by first moving up the rows it took at the old width. When tmux re-wraps a bar wider
# than the pane, that count is wrong: a narrower pane is left with copies of the bar and a wider
# one loses the output line above the prompt. So the bar is printed as plain output before each
# prompt (tmux re-wraps it like any other output), and zsh's own prompt is just the last line,
# "the prompt line". Where the bar has to change while the prompt waits (a new git state or
# folder, Ctrl-L, a job notice, output printed between it and the prompt line), the widgets
# below redraw it themselves. A widget of your own that changes what the bar shows can run
# `zle _prompt_refresh`; zle's reset-prompt redraws only the prompt line. Only in an interactive
# shell with the line editor on a terminal: nothing else would redraw the prompt.
[[ $PROMPT == *'starship prompt'* && -o zle && -n $TTY && -t 0 ]] || return 0

typeset -g _prompt_starship=$PROMPT     # the PROMPT starship init set
typeset -g _prompt_line                 # zsh's PROMPT: starship's last line, in prompt syntax
typeset -g _prompt_bar                  # the lines above it, as terminal text ending in a newline
typeset -g _prompt_bar_at=above         # where the bar is: "above" the prompt line, "moved" (a
                                        # widget may have printed in between), "none" (no room)
typeset -g _prompt_jobs                 # the job states when the bar was printed (_prompt_jobs_now)
typeset -g _prompt_notify=${options[notify]}  # the NOTIFY option at the last prompt
typeset -g _prompt_git                  # the git state the bar shows (_prompt_git_state)
typeset -gi _prompt_in_repo             # 1: the bar was drawn in a git repo (the tick watches it)
typeset -gi _prompt_stale               # 1: the bar must be redrawn (a new git state or folder,
                                        # a job notice)
typeset -gi _prompt_no_dsr              # 1: the terminal didn't answer a cursor query
typeset -g _prompt_lastwidget           # the widget the last key ran
typeset -gi _prompt_busy                # 1 while a redraw or the tick runs (a trap, or sched
                                        # while a redraw waits for the terminal, may fire inside)
typeset -gi _prompt_finished=1          # 1: the line editor's last line ended with Enter
typeset -gi _prompt_deferred            # 1: the bar waits for the line editor (_prompt_precmd)
typeset -g _prompt_pane                 # this shell's tmux pane, empty outside tmux
PROMPT='${_prompt_line}'

# Starship's right prompt runs starship again on every redraw, and with a command in it zsh
# draws the prompt twice when several jobs end at once. Without a right_format in starship's
# config (a top-level one, before the first [table], that isn't commented out or empty) it is
# empty anyway.
() {
    emulate -L zsh
    setopt extendedglob
    local config=${STARSHIP_CONFIG:-$HOME/.config/starship.toml} line match mbegin mend
    if [[ -r $config ]]; then
        for line in "${(@f)$(<$config)}"; do
            [[ $line == [[:blank:]]#\[* ]] && break
            [[ $line == [[:blank:]]#right_format[[:blank:]]#=[[:blank:]]#(#b)(*) ]] || continue
            [[ $match[1] == (\"\"|\'\')[[:blank:]]#(\#*|) ]] || return 0
        done
    fi
    RPROMPT=
}

# The tmux pane this shell runs in. $TMUX and $TMUX_PANE are passed on to everything started
# from a pane, such as a terminal window opened from it or a tmux popup (which has no
# TMUX_PANE), so that pane's tty must be this shell's.
if [[ -n ${TMUX-} && -n ${TMUX_PANE-} &&
      $(tmux display -p -t "$TMUX_PANE" '#{pane_tty}' 2>/dev/null) == "$TTY" ]]; then
    _prompt_pane=$TMUX_PANE
fi

# REPLY: $1 without its escape sequences (CSI, and OSC such as hyperlinks)
_prompt_plain() {
    emulate -L zsh
    setopt extendedglob
    REPLY=${1//$'\e['[0-9;:?]#[ -\/]#[@-~]/}
    REPLY=${REPLY//$'\e]'[^$'\a\e']#($'\a'|$'\e\\')/}
}

# REPLY: the screen rows the lines of $1 take at the current width, by zsh's character widths
# (a line wider than the pane wraps; escape sequences take no room).
_prompt_rows() {
    emulate -L zsh
    local line
    local -i w rows
    for line in "${(@f)1}"; do
        _prompt_plain "$line"
        w=${(m)#REPLY}
        (( rows += w > COLUMNS ? (w + COLUMNS - 1) / COLUMNS : 1 ))
    done
    REPLY=$rows
}

# REPLY: what of this repo's git state the bar shows (branch or commit, and "*" for changes),
# or nothing outside a repo. GIT_OPTIONAL_LOCKS=0 keeps these git status runs off the index
# lock.
_prompt_git_state() {
    emulate -L zsh
    local -a lines=(${(f)"$(GIT_OPTIONAL_LOCKS=0 git status --porcelain=v2 --branch 2>/dev/null)"})
    local -a state=(${(M)lines:#\# branch.(oid|head) *})
    [[ -n ${lines[(r)[^#]*]} ]] && state+=('*')    # a line that isn't a header: a change
    REPLY=${(j: :)state}
}

# REPLY: the states of the jobs as zsh's job notices report them (running, suspended, done),
# without the states of each process, which change without a notice when one process of a
# pipeline ends. Nothing without NOTIFY: zsh then reports jobs only before a prompt.
_prompt_jobs_now() {
    emulate -L zsh
    REPLY=
    [[ $_prompt_notify == on ]] && REPLY=${(kv)jobstates%%:*}
    return 0
}

# Run starship for a new bar (_prompt_line and _prompt_bar), noting first the git state it will
# show, so that a change in between gets redrawn by the next tick. With "quiet", starship's
# warnings are dropped: inside a widget they would land on the prompt line.
_prompt_new_bar() {
    emulate -L zsh
    local REPLY p
    _prompt_git_state
    _prompt_git=$REPLY
    (( _prompt_in_repo = $#REPLY > 0 ))
    if [[ $1 == quiet ]]; then
        { p=${(e)_prompt_starship} } 2>/dev/null
    else
        p=${(e)_prompt_starship}
    fi
    _prompt_line=${p##*$'\n'}
    _prompt_bar=
    [[ $p == *$'\n'* ]] && _prompt_bar=${(%)${p%$'\n'*}}$'\n'
}

# Before each prompt: print the bar. zsh's PROMPT_SP has just filled this line with spaces; they
# are erased first (with the colours reset, as zle does before drawing), or tmux would keep
# them as part of the bar's line. With PROMPT_CR or PROMPT_SP off, zsh didn't move to a line of
# its own, and neither does this. With IGNORE_EOF, after a line that ended without Enter it
# waits for the line editor (_prompt_line_init): that was Ctrl-C or Ctrl-G, and zle draws a new
# prompt line, or an ignored Ctrl-D, and zle goes on with the prompt line on the screen, where a
# bar printed now would be. Ctrl-C while this runs (git status and starship take a while in a big
# repo) stops it and the hooks after it: then nothing above the prompt line counts as its bar,
# and the next tick draws one.
_prompt_precmd() {
    # (the shell's options, read before emulate -L resets them; ${...}: KSH_ARRAYS may be on)
    _prompt_notify=${options[notify]}
    local ignoreeof=${options[ignoreeof]} cr=${options[promptcr]} sp=${options[promptsp]}
    emulate -L zsh
    local REPLY out
    _prompt_lastwidget=                 # a new line: nothing a key did is left to protect
    if (( ! _prompt_finished )) && [[ $ignoreeof == on ]]; then
        _prompt_deferred=1
        return 0
    fi
    _prompt_finished=0
    _prompt_bar_at=none
    _prompt_stale=1
    _prompt_new_bar
    [[ $cr == on ]] && out=$'\r'
    out+=$'\e[0m'
    [[ $cr == on && $sp == on ]] && out+=$'\e[K'
    print -rn -- $out$_prompt_bar > $TTY
    _prompt_bar_at=above
    _prompt_jobs_now
    _prompt_jobs=$REPLY
    _prompt_stale=0
}
add-zsh-hook precmd _prompt_precmd

# For widgets. REPLY: the bar that belongs above the line being edited: _prompt_bar, or nothing
# at a ">" (PS2), select or vared prompt ($CONTEXT other than start).
_prompt_bar_now() {
    emulate -L zsh
    REPLY=
    [[ $CONTEXT == start ]] && REPLY=$_prompt_bar
    return 0
}

# For widgets. REPLY: the cursor's screen row (1 = top), or 0 if the terminal doesn't answer
# within a second (then, outside tmux, it isn't asked again; tmux always answers). The
# terminal is asked with ESC[6n; tmux answers after handling the output sent before the
# question. Keys typed meanwhile arrive before the answer and are handed back to the line
# editor.
_prompt_cursor_row() {
    emulate -L zsh
    setopt extendedglob
    local answer= c match mbegin mend
    REPLY=0
    (( _prompt_no_dsr )) && return 0
    print -rn -- $'\e[6n' > $TTY
    while read -sk 1 -t 1 c; do
        answer+=$c
        [[ $answer == *$'\e['[0-9]##';'[0-9]##R ]] && break
    done
    if [[ $answer == (#b)(*)$'\e['([0-9]##)';'[0-9]##R ]]; then
        answer=$match[1]
        REPLY=$match[2]
    elif [[ -z $_prompt_pane ]]; then
        _prompt_no_dsr=1
    fi
    [[ -n $answer ]] && zle -U -- "$answer"
    return 0
}

# The screen check behind _prompt_check, without side effects. $1: the bar; $2: the prompt line
# (both terminal text); $3: what tmux printed: the screen as lines it joined where they wrapped
# (capture-pane -J), a line holding only $'\x1f', then the screen row by row; $4: the rows the
# text being edited takes. The prompt line is the last line starting with the prompt (nothing
# below it does). The bar's lines must come directly before it in the joined lines (the first
# may carry earlier output: -J joins PROMPT_SP's "%" line, which wrapped into it), and its rows
# are counted on the screen: tmux's widths of some characters (emoji) differ from zsh's.
# reply=(up below), as in _prompt_check.
_prompt_match() {
    emulate -L zsh
    setopt extendedglob
    local REPLY prompt sep=$'\x1f'
    local -a want joined rows
    local -i i n p r
    reply=(0 0)
    _prompt_plain "$1"
    want=("${(@f)REPLY}")
    want=("${(@)want%%[[:blank:]]#}")
    _prompt_plain "$2"
    prompt=${REPLY%%[[:blank:]]#}
    joined=("${(@f)3}")
    i=${joined[(ie)$sep]}
    rows=("${(@)joined[i+1,-1]%%[[:blank:]]#}")
    joined=("${(@)joined[1,i-1]%%[[:blank:]]#}")
    p=${rows[(I)${(b)prompt}*]}
    (( reply[2] = p && ${#${(j::)rows[p+$4,-1]}} ))
    i=${joined[(I)${(b)prompt}*]}
    n=$#want
    (( i > n )) || return 0
    [[ $joined[i-n] == *"$want[1]" ]] || return 0
    (( n == 1 )) || [[ ${(F)joined[i-n+1,i-1]} == "${(F)want[2,-1]}" ]] || return 0
    if [[ -z $want[1] ]]; then              # a blank first line: count by zsh's widths
        _prompt_rows "$1"
        reply[1]=$REPLY
        return 0
    fi
    # the first of those rows: the nearest one above that the first line starts with
    for (( r = p - n; r > 0; r-- )); do
        [[ -n $rows[r] && $want[1] == "$rows[r]"* ]] && break
    done
    (( r > 0 )) && reply[1]=$(( p - r ))
    return 0
}

# For widgets; nothing is drawn. reply=(up below jobs). up: how many rows directly above the
# prompt line the bar takes, 0 when it isn't all there (a job notice, a widget's output or a
# long completion list was printed in between, or there was no room for it). below: 1 when
# something is shown below the text being edited (a completion list, a zle -M message), which
# a redraw would erase. jobs: the job states this was decided with. Inside tmux the screen is
# read back (_prompt_match); outside, it goes by _prompt_bar_at and the job states (a job
# notice changes them), and below is 0.
_prompt_check() {
    emulate -L zsh
    local REPLY bar jobs capture
    _prompt_jobs_now
    jobs=$REPLY
    reply=(0 0 "$jobs")
    _prompt_bar_now
    bar=${REPLY%$'\n'}
    [[ -n $bar ]] || return 0
    if [[ -z $_prompt_pane ]]; then
        [[ $_prompt_bar_at == above && $jobs == "$_prompt_jobs" ]] || return 0
        _prompt_rows "$bar"
        reply[1]=$REPLY
        return 0
    fi
    capture=$(tmux capture-pane -p -J -t "$_prompt_pane" \; display -p -t "$_prompt_pane" $'\x1f' \; \
        capture-pane -p -t "$_prompt_pane" 2>/dev/null)
    _prompt_match "$bar" "${(%)_prompt_line}" "$capture" $BUFFERLINES
    reply+=("$jobs")
    # A job notice since the bar was printed is between them, even where tmux hasn't drawn it yet.
    [[ $jobs == "$_prompt_jobs" ]] || reply[1]=0
    return 0
}

# For widgets, with the cursor at the start of the prompt line: erase from there to the end of
# the screen, and the $1 rows of the bar above it (0: none, where the bar isn't directly above,
# it stays), then print the bar again; the caller redraws the prompt line (reset-prompt). The
# old lines are erased with ED from the second column and then EL, because with
# scroll-on-clear on, an ED at the top-left corner copies the screen into history. The bar is
# left out where the pane has no room for it and the text being edited. $2: the job states
# $1 was decided with; after a job notice since then, nothing above is erased. "clear <row>"
# also clears the screen, its rows scrolled off the top into scrollback (just a clear wouldn't
# keep them: scroll-on-clear is off at the prompt, see the end); <row>: the prompt line's row
# (1 = top), or 0 if the terminal didn't tell.
_prompt_paint() {
    emulate -L zsh
    local REPLY out bar=
    local -i up=$1 row=$4
    _prompt_bar_now
    if [[ -n $REPLY ]]; then
        bar=$REPLY
        _prompt_rows "${bar%$'\n'}"
        (( REPLY + BUFFERLINES <= LINES )) || bar=
    fi
    _prompt_jobs_now
    [[ $REPLY == "$2" ]] || up=0
    (( row && up > row - 1 )) && up=$(( row - 1 ))
    out=$'\r'
    (( up )) && out+=$'\e['$up'A'           # (ESC[0A would still move up one row)
    out+=$'\e[C\e[J\r\e[K'
    if [[ $3 == clear ]]; then
        if (( row )); then
            out+=$'\e['$LINES';1H'          # the bottom row, where a newline scrolls
            repeat $(( row - 1 - up )) out+=$'\n'
            out+=$'\e[H'
        else
            out+=$terminfo[clear]
        fi
    fi
    print -rn -- $out$bar > $TTY
    _prompt_jobs=$2
    [[ -n $bar ]] && _prompt_bar_at=above || _prompt_bar_at=none
}

# Ctrl-L (and Esc Ctrl-L: every key bound to clear-screen): clear the screen but keep what was
# on it in scrollback, without the prompt (so pressing it again adds nothing), and draw the bar
# as starship draws it now. In a completion menu and in incremental search (Ctrl-R) zsh runs its
# own clear-screen; bound to another name, the key leaves the menu or the search and runs this.
_prompt_clear() {
    emulate -L zsh
    local REPLY
    local -a reply
    local -i cur=$CURSOR row _prompt_busy=1
    CURSOR=0
    zle -R                                  # the cursor to the prompt line, zle's output sent
    _prompt_cursor_row                      # (tmux answers once it has drawn what came before)
    row=$REPLY
    _prompt_check
    if [[ $CONTEXT == start ]]; then
        _prompt_new_bar quiet
        _prompt_stale=0
    fi
    _prompt_paint $reply[1] "$reply[3]" clear $row
    CURSOR=$cur
    zle reset-prompt
}
zle -N clear-screen _prompt_clear
zle -N _prompt_clear
zmodload zsh/complist
bindkey -M menuselect '^L' _prompt_clear '^[^L' _prompt_clear
bindkey -M isearch '^L' _prompt_clear '^[^L' _prompt_clear

# Run starship again and redraw the bar and the prompt line: for the tick (a new git state or
# folder, a job notice) and for widgets that change what the bar shows. Returns 1 without
# drawing while something is shown below the text being edited (it would be erased; the tick
# tries again).
_prompt_refresh() {
    emulate -L zsh
    local REPLY
    local -a reply
    local -i cur=$CURSOR _prompt_busy=1
    _prompt_check
    (( reply[2] )) && return 1
    CURSOR=0
    zle -R                                  # the cursor to the prompt line
    _prompt_new_bar quiet
    _prompt_paint $reply[1] "$reply[3]"
    CURSOR=$cur
    zle reset-prompt
}
zle -N _prompt_refresh

# For the tick, inside tmux: print the bar again above the prompt line where output pushed it
# away (a completion list taller than the pane, a widget's zle -I output). Returns 1 without
# drawing while something is shown below the text being edited.
_prompt_place() {
    emulate -L zsh
    local REPLY
    local -a reply
    local -i cur=$CURSOR _prompt_busy=1
    _prompt_check
    _prompt_bar_now
    if (( reply[1] )) || [[ -z $REPLY ]]; then
        _prompt_bar_at=above                # still in place, or nothing belongs above
        return 0
    fi
    (( reply[2] )) && return 1
    CURSOR=0
    zle -R
    _prompt_paint 0 "$reply[3]"
    CURSOR=$cur
    zle reset-prompt
}
zle -N _prompt_place

# zle-line-init, after _prompt_precmd waited (IGNORE_EOF): Ctrl-C (no keys) or Ctrl-G
# (send-break) made zle draw a new prompt line, which gets its bar now. Anything else was an
# ignored Ctrl-D: zle went on with the prompt line on the screen, under its bar. At a prompt
# (not ">", select or vared) it also sets up the tmux pane for one, in case Ctrl-C stopped the
# precmd hooks before theirs (_prompt_tmux_at_prompt). And it starts the tick again if it
# stopped: a Ctrl-C that lands while the tick runs (its git status) stays pending until the next
# key, and zsh drops a scheduled function that comes due meanwhile without running it, so the
# tick would not run again.
_prompt_line_init() {
    emulate -L zsh
    local REPLY
    local -i _prompt_busy=1
    (( ${zsh_scheduled_events[(I)*:_prompt_tick]} )) || sched +5 _prompt_tick
    [[ $CONTEXT == start ]] && (( $+functions[_prompt_tmux_at_prompt] )) && _prompt_tmux_at_prompt
    (( _prompt_deferred )) || return 0
    _prompt_deferred=0
    [[ -z $KEYS || $LASTWIDGET == send-break ]] || return 0
    _prompt_new_bar quiet
    _prompt_jobs_now
    _prompt_paint 0 "$REPLY"
    _prompt_stale=0
    zle reset-prompt
    return 0
}

# zle-line-finish: the line was entered (it doesn't run after Ctrl-C, Ctrl-G or Ctrl-D).
_prompt_line_finish() {
    _prompt_finished=1
    return 0
}

# Before each redraw: note the widget the last key ran (the tick can't see $LASTWIDGET without
# calling a widget), and whether it may have printed between the prompt line and the bar: a
# completion list (one longer than the pane is printed above the prompt) or a widget of the
# user's own (zle -I). A user widget wrapping a builtin one (.name exists) counts as that one.
# zle's own hooks (zle-line-init, zle-keymap-select, …) are not keys: the key's widget stays
# noted, so in incremental search (Ctrl-R), noted when it returns, the one before it counts.
_prompt_note_widget() {
    emulate -L zsh
    local w=$LASTWIDGET
    [[ $w == zle-* ]] && return 0
    _prompt_lastwidget=$w
    [[ -n $w && $w != _prompt_* && $_prompt_bar_at == above ]] || return 0
    if [[ $w == (*complet*|*list*|menu-*) ||
          ( $widgets[$w] != builtin && $widgets[.$w] != builtin ) ]]; then
        _prompt_bar_at=moved
    fi
    return 0
}
autoload -Uz add-zle-hook-widget
add-zle-hook-widget line-pre-redraw _prompt_note_widget
add-zle-hook-widget line-init _prompt_line_init
add-zle-hook-widget line-finish _prompt_line_finish
# zsh's dispatcher for these hooks runs with the shell's options, and SH_GLOB (if set later)
# breaks its "<->" pattern: every redraw would print "No such widget". It runs without it.
() {
    emulate -L zsh
    local f
    for f in azhw:zle-line-pre-redraw azhw:zle-line-init azhw:zle-line-finish; do
        [[ $functions[$f] == *'<->'* && $functions[$f] != *noshglob* ]] &&
            functions[$f]=$'setopt localoptions noshglob\n'$functions[$f]
    done
}

# A widget that changes the folder (a key bound to a cd): the tick redraws the bar. At the
# command line the next prompt does.
_prompt_chpwd() {
    zle && _prompt_stale=1
    return 0
}
add-zsh-hook chpwd _prompt_chpwd

# Every 5 seconds while the prompt waits for input: redraw the bar when this repo's branch or
# "*" changed outside this pane (an edit or a commit in another pane), when the folder changed
# or a job notice left the prompt line without it, or, inside tmux, when output may have pushed
# it away from the prompt line (place). Outside tmux, where that can't be checked, a new git
# state then waits for the next prompt or Ctrl-L; inside tmux the redraw waits while a
# completion list or message is shown below the line. Calling a widget between two keys makes
# zle forget what the first one did (Alt-Y after Ctrl-Y, a second Ctrl-W adding to the first
# one's cut), and a completion menu may still be open and would be garbled, so the redraw waits
# while the last key ran any other widget than these (until another key has been pressed).
# zsh/sched runs the tick: TMOUT with a TRAPALRM would log the shell out if the trap were ever
# removed.
zmodload zsh/sched
_prompt_tick() {
    emulate -L zsh
    local REPLY
    (( ${zsh_scheduled_events[(I)*:_prompt_tick]} )) || sched +5 _prompt_tick
    zle || return 0                         # sched also runs it just before a prompt
    (( _prompt_busy )) && return 0          # the next tick does it
    local -i _prompt_busy=1                 # (a job ending during git status runs TRAPCHLD)
    if (( _prompt_in_repo )); then
        _prompt_git_state
        [[ $REPLY != "$_prompt_git" ]] && _prompt_stale=1
    fi
    if (( ! _prompt_stale )); then
        [[ -n $_prompt_pane && $_prompt_bar_at == moved ]] || return 0
    elif [[ -z $_prompt_pane && $_prompt_bar_at == moved ]]; then
        _prompt_jobs_now
        [[ $REPLY == "$_prompt_jobs" ]] && return 0
    fi
    [[ $_prompt_lastwidget == (|accept-line|self-insert|self-insert-unmeta|backward-delete-char|delete-char|forward-char|backward-char|beginning-of-line|end-of-line|clear-screen|redisplay|send-break|_prompt_*) ]] ||
        return 0
    # (-N -f nolast: keep the numeric argument and LASTWIDGET)
    if (( _prompt_stale )); then
        _prompt_stale=0                     # (first: a job notice during the redraw sets it again)
        zle _prompt_refresh -N -f nolast || _prompt_stale=1
    else
        zle _prompt_place -N -f nolast
    fi
    return 0
}
_prompt_tick

# A background job that ends or stops while the prompt waits makes zsh print "[1] + done …"
# under the prompt and redraw only the prompt line below that: the tick redraws it with the bar
# (at once where the line editor is usable: not inside completion). (A TRAP function's
# non-zero return would interrupt the shell, so it returns 0.)
TRAPCHLD() {
    emulate -L zsh
    local REPLY
    _prompt_jobs_now
    if [[ $REPLY != "$_prompt_jobs" ]]; then
        _prompt_stale=1
        zle && _prompt_tick
    fi
    return 0
}

# tmux's scroll-on-clear (on by default) copies the screen into history when a program clears
# it from the top-left corner. zsh's redraw after a resize clears from the start of its prompt
# line, which is that corner when the prompt line is on the pane's top row (a pane squeezed to
# one row, as tmux-resurrect does while restoring, or after Ctrl-L at a ">" prompt), and each
# resize would copy the prompt into history. So it is off for this pane while the shell waits at
# a prompt, and back to tmux's setting while a command runs. The same tmux call sets the pane
# option @zsh-prompt for tmux-resurrect-drop-stale-prompts (~/.local/bin), which notes it when
# tmux-resurrect saves: the time the shell started waiting at this prompt, or "running" while
# it runs a command. When the shell exits, the pane goes back to whatever started it, which may
# not mark it (bash, or a zsh without this file): the mark goes. (zsh also runs zshexit in a
# subshell that calls exit: that is no exit of this shell.)
if [[ -n $_prompt_pane ]]; then
    zmodload zsh/datetime
    typeset -gi _prompt_waiting             # 1: the pane is set up for a prompt
    _prompt_tmux_at_prompt() {
        emulate -L zsh
        (( _prompt_waiting )) && return 0
        tmux set -p -t "$_prompt_pane" scroll-on-clear off \; \
            set -p -t "$_prompt_pane" @zsh-prompt "$EPOCHREALTIME" 2>/dev/null
        _prompt_waiting=1
    }
    _prompt_tmux_for_command() {
        emulate -L zsh
        (( _prompt_waiting )) || return 0
        tmux set -p -u -t "$_prompt_pane" scroll-on-clear \; \
            set -p -t "$_prompt_pane" @zsh-prompt running 2>/dev/null
        _prompt_waiting=0
    }
    _prompt_tmux_at_exit() {
        emulate -L zsh
        (( ZSH_SUBSHELL )) && return 0
        tmux set -p -u -t "$_prompt_pane" scroll-on-clear \; \
            set -p -u -t "$_prompt_pane" @zsh-prompt 2>/dev/null
        _prompt_waiting=0
    }
    add-zsh-hook precmd _prompt_tmux_at_prompt
    add-zsh-hook preexec _prompt_tmux_for_command
    add-zsh-hook -d zshexit _prompt_tmux_for_command    # (an older ~/.zshrc ran it on exit)
    add-zsh-hook zshexit _prompt_tmux_at_exit
fi
