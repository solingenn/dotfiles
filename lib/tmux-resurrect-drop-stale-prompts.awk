# Removes stale prompts from one pane's contents as tmux-resurrect saved them, and prints the
# rest. Run by ~/.local/bin/tmux-resurrect-drop-stale-prompts, under LC_ALL=C (it works on
# bytes):
#
#   CHECK_FILE=<temp file> awk -v state=prompt|command [-v width=N [-v below=N]] -f <this> <pane file>
#
# state: "prompt" if the pane's shell was waiting at its prompt when saved. width: the pane's
# width, given when zsh itself marked its pane as waiting at that prompt (a command typed
# there may be wider than the pane). below: then also, how many screen rows under the cursor's
# row showed something, up to the last one that did (what zle showed under the line being
# edited, or the rest of that line). CHECK_FILE: where to write text for zsh to parse.
#
# Removed, in this order:
#   1. a bar directly followed by another one, in a run of them ending in a prompt line
#      (copies zsh's resize redraw left before ~/.config/zsh/starship-bar.zsh printed the bar
#      itself);
#   2. empty prompts (with their bar, or without one: a redraw below a job notice) that are
#      followed, after any blank lines, by another prompt, and those blank lines (stacks left by
#      earlier restores and resizes). Their bar stays if that next prompt has none; and a prompt
#      line that the line directly after it repeats and continues (zsh's redraw leaves the
#      first rows of a command being typed there when the pane gets narrower than it);
#   3. if the pane's shell was waiting at its prompt (the new shell prints a fresh one): the
#      last prompt with its bar, the ">" lines of a command typed there but never run, and the
#      rows such a command wrapped onto where it was wider than the pane, and what zle showed
#      under it (a completion list, Ctrl-R's search, a message: where the cursor was in that
#      text, everything below it); or a bar printed just before saving. In a pane that was
#      running a command it stays: it shows that command;
#   4. blank lines at the end.
# It also undoes what tmux's capture adds around zsh's PROMPT_SP mark, a "%" in bold and
# standout after output that didn't end in a newline (standout is italics under
# TERM=screen-256color, reverse video under tmux-256color): the spaces after it up to the
# pane's width, and a bar joined onto its line (-J). The same padding after a bar goes too.
# A line that is only that mark goes (first of all): zsh erases a mark at the start of a line
# itself, so one is left there only where the pane got narrower than zsh knew while it printed
# it (a pane resized while its zsh starts, as at every restore), and it is never output.
# A bar is a line starting with "╭─" or "╭" and a powerline glyph (U+E0B0-U+E0BF: the current
# and an older format of ~/.config/starship.toml), a prompt line one starting with "╰─❯❯❯".
# A line that follows removed lines gets the colours that were in effect before it, and the
# pane ends with the colours reset.
#
# Whether ">" lines continue the last prompt's command or are output of it is left to zsh's
# own parser: an interactive `zsh -n`, which runs nothing, reads them and shows which prompt it
# would print before each one (bash panes too: their syntax is close enough for this). When it
# can't tell, the lines stay. Output that looks exactly like a prompt (say, `cat` of a saved
# pane) can't be told apart from one.

function plain(s) { gsub(CSI, "", s); gsub(OSC, "", s); return s }
function isbar(i)    { return P[i] ~ BAR }
function isprompt(i) { return P[i] ~ /^╰─❯❯❯/ }
function isempty(i)  { return P[i] ~ /^╰─❯❯❯[ \t\r]*$/ }
function iscont(i)   { return P[i] ~ /^>( |$)/ }
function blank(i)    { return P[i] ~ /^[ \t\r]*$/ && !visible[i] }
# the nearest line before i that is kept so far, or 0
function kept_before(i) { for (i--; i > 0 && !keep[i]; i--) ; return i }

# The columns plain text s takes on the screen: one per character, two for wide ones (WIDE).
function cols(s,    t, n) {
    t = s
    gsub(/[\200-\277]/, "", t)                              # UTF-8 continuation bytes
    n = length(t)
    t = s
    return n + gsub(WIDE, "", t)
}
# The screen rows line k takes at the pane's width.
function rows(k,    c) { c = cols(P[k]); return c > width ? int((c + width - 1) / width) : 1 }
# whether line k continues a typed command that wrapped: the row before it was full (at most
# one column short, where a wide character didn't fit). Only with the pane's width.
function wraps(k) { return width > 0 && k > 1 && keep[k - 1] && cols(P[k - 1]) >= width - 1 }
# The last prompt line, if the cursor was in the text typed there when saved, else 0: then the
# lines after that text are what zle showed under it. The cursor's row is "below" rows above
# the end (the last line that shows something), counted at the pane's width; the text is the
# prompt line with the rows it wrapped onto and its ">" lines.
function edited(    q, k, r, e) {
    if (width <= 0 || below <= 0) return 0
    for (q = n; q > 0 && !isprompt(q); q--) ;
    if (q == 0 || !keep[q]) return 0
    for (k = q; k <= n; k++) r += rows(k)
    e = rows(q)
    for (k = q + 1; k <= n && (wraps(k) || iscont(k)); k++) e += rows(k)
    r -= below + 1                                              # the cursor's row, from q's first
    return r >= 0 && r < e ? q : 0
}

# The colour state: S[slot] holds the SGR parameters that set that attribute, or "" while it
# is off. Keeping one value per attribute keeps it small however many sequences a pane has.
function reset(    k) { for (k = 1; k <= nslots; k++) S[slot[k]] = "" }
function apply(params,    a, na, k, c, code, v) {
    na = split(params == "" ? "0" : params, a, ";")
    for (k = 1; k <= na; k++) {
        c = a[k]
        code = c; sub(/:.*/, "", code); code += 0               # "4:3" -> 4
        if (code == 38 || code == 48 || code == 58) {           # extended colours
            if (c ~ /:/) v = c                                  # 38:5:n, 38:2::r:g:b
            else if (a[k + 1] == 5 && k + 2 <= na) { v = c ";5;" a[k + 2]; k += 2 }
            else if (a[k + 1] == 2 && k + 4 <= na) {
                v = c ";2;" a[k + 2] ";" a[k + 3] ";" a[k + 4]; k += 4
            } else break                                        # malformed: ignore the rest
            S[code == 38 ? "fg" : code == 48 ? "bg" : "ulc"] = v
        }
        else if (code == 0)  reset()
        else if (code == 1)  S["bold"] = "1"
        else if (code == 2)  S["dim"] = "2"
        else if (code == 22) S["bold"] = S["dim"] = ""
        else if (code == 3)  S["italic"] = "3"
        else if (code == 23) S["italic"] = ""
        else if (code == 4)  S["under"] = c == "4:0" ? "" : c
        else if (code == 21) S["under"] = "21"
        else if (code == 24) S["under"] = ""
        else if (code == 5 || code == 6) S["blink"] = code ""
        else if (code == 25) S["blink"] = ""
        else if (code == 7)  S["reverse"] = "7"
        else if (code == 27) S["reverse"] = ""
        else if (code == 8)  S["hidden"] = "8"
        else if (code == 28) S["hidden"] = ""
        else if (code == 9)  S["strike"] = "9"
        else if (code == 29) S["strike"] = ""
        else if (code == 53) S["over"] = "53"
        else if (code == 55) S["over"] = ""
        else if (code >= 30 && code <= 37 || code >= 90 && code <= 97) S["fg"] = code ""
        else if (code == 39) S["fg"] = ""
        else if (code >= 40 && code <= 47 || code >= 100 && code <= 107) S["bg"] = code ""
        else if (code == 49) S["bg"] = ""
        else if (code == 59) S["ulc"] = ""
        # (other codes, such as fonts, are not kept: tmux never writes them)
    }
}
# the state as one SGR sequence ("" for none)
function sgr(    k, v) {
    v = ""
    for (k = 1; k <= nslots; k++) if (S[slot[k]] != "") v = v (v == "" ? "" : ";") S[slot[k]]
    return v == "" ? "" : esc "[" v "m"
}
# whether the state makes spaces visible: a background, reverse video or a line
function shows() {
    return S["bg"] != "" || S["reverse"] != "" || S["under"] != "" || S["strike"] != "" ||
           S["over"] != ""
}
# Apply the escape sequences of s to the state, in one pass. Returns whether any of its text is
# drawn while the state makes spaces visible.
function scan(s,    part, np, k, seg, b, vis, in_osc) {
    if (!index(s, esc)) return s != "" && shows()
    np = split(s, part, esc)
    vis = part[1] != "" && shows()
    for (k = 2; k <= np; k++) {
        seg = part[k]
        if (in_osc && substr(seg, 1, 1) == "\\") seg = substr(seg, 2)      # its ST
        else if (match(seg, /^\[[0-9;:]*m/)) {
            apply(substr(seg, 2, RLENGTH - 2))
            seg = substr(seg, RLENGTH + 1)
        }
        else if (match(seg, /^\[[0-9;:?]*[ -\/]*[@-~]/)) seg = substr(seg, RLENGTH + 1)
        else if (substr(seg, 1, 1) == "]") {                    # OSC, ended by BEL or ST
            if ((b = index(seg, bel))) seg = substr(seg, b + 1)
            else { in_osc = 1; continue }
        }
        in_osc = 0
        if (seg != "" && shows()) vis = 1
    }
    return vis
}
# whether the end of s, which follows the lines read so far, is drawn as zsh draws the
# PROMPT_SP mark: bold and in standout (italics or reverse video)
function mark_after(s,    saved, k, r) {
    for (k = 1; k <= nslots; k++) saved[slot[k]] = S[slot[k]]
    scan(s)
    r = S["bold"] != "" && (S["italic"] != "" || S["reverse"] != "")
    for (k = 1; k <= nslots; k++) S[slot[k]] = saved[slot[k]]
    return r
}
# Where in line s a bar starts that tmux joined onto zsh's PROMPT_SP mark (output that did not
# end in a newline, then spaces to the end of the row), or 0. The bar is the rest of the line,
# so only the last "%" that spaces and a bar's start follow can be the mark.
function joined_bar(s,    p, part, np, k, off) {
    p = plain(s)
    if (p ~ BAR || p !~ PCT_BAR) return 0
    np = split(s, part, "%")
    for (k = np - 1; k > 0 && !match(part[k + 1], AFTER_MARK); k--) ;
    if (k == 0) return 0
    for (off = 0; k > 0; k--) off += length(part[k]) + 1      # through that "%"
    if (!mark_after(substr(s, 1, off))) return 0
    match(substr(s, off + 1), BAR_START)                        # with the sequences that start it
    return off + RSTART
}
# whether s, which follows the lines read so far, is only zsh's PROMPT_SP mark (with or
# without its padding)
function alone(s) { return plain(s) ~ /^%[ ]*$/ && mark_after(substr(s, 1, index(s, "%"))) }
function add(s) {
    L[++n] = s; P[n] = plain(s)
    before[n] = sgr(); visible[n] = scan(s)
}

function shq(s) { gsub(/\047/, "\047\\\047\047", s); return "\047" s "\047" }
# 1 if zsh reads lines q (a prompt line) to e as one command still being typed (so none of it
# ran), 0 if a line after the first is output (the command was complete before it), -1 if zsh
# cannot tell. A line and the rows it wrapped onto (wraps()) are one line for zsh; the last
# one is not fed: it is still being typed. With prompt escapes off, zsh prints PS1 as "%m%# "
# and PS2 as "%_> " before reading each line; setsid keeps it off the terminal.
function unfinished(q, e,    k, m, start, line, cmd, seq, p) {
    m = 1
    for (k = q + 1; k <= e; k++) if (!wraps(k)) start[++m] = k
    if (m == 1) return 1
    line = P[q]; sub(/^╰─❯❯❯ ?/, "", line)
    printf "%s", line > CHECK
    for (k = q + 1; k < start[m]; k++) {
        line = P[k]
        if (wraps(k)) printf "%s", line > CHECK
        else { sub(/^> ?/, "", line); printf "\n%s", line > CHECK }
    }
    printf "\n" > CHECK
    close(CHECK)
    cmd = "HISTFILE=/dev/null setsid -w zsh -f -i -n -o interactivecomments" \
          " +o promptpercent +o promptsp +o promptcr +o banghist < " shq(CHECK) " 2>&1"
    seq = ""
    while ((cmd | getline line) > 0)        # prompts, then maybe an error message
        if (match(line, /^(%m%# |%_> )+/)) {
            p = substr(line, 1, RLENGTH)
            gsub(/%m%# /, "1", p); gsub(/%_> /, "2", p)
            seq = seq p
        }
    close(cmd)
    if (length(seq) < m) return -1
    return substr(seq, 2, m - 1) !~ /1/
}

BEGIN {
    esc = sprintf("%c", 27); bel = sprintf("%c", 7)
    CSI = esc "\\[[0-9;:?]*[ -/]*[@-~]"
    OSC = esc "\\][^" bel esc "]*(" bel "|" esc "\\\\)"
    GLYPH = "\356\202[\260-\277]"                               # U+E0B0-U+E0BF
    BAR = "^╭(─)?" GLYPH
    BAR_START = "(" CSI ")*╭(─)?(" CSI ")*" GLYPH
    PCT_BAR = "%[ ]*╭(─)?" GLYPH
    AFTER_MARK = "^(" CSI "| )*" BAR_START                     # what follows the mark: a bar
    PCT_PAD = "%(" CSI ")*  *$"                                 # or only padding
    # The characters tmux draws two columns wide (as UTF-8 bytes): below U+10000 the ones
    # glibc's wcwidth gives 2 (tmux takes its widths from there): CJK, Hangul, fullwidth forms
    # and the symbols shown as emoji (U+231A ...); beyond, all of them (most are emoji or CJK).
    WIDE = "[\360-\364]|[\344-\351]|[\353-\354]|\341\204|\341\205[\200-\237]|\342[\274-\276]|" \
        "\342\214[\232-\233\251-\252]|\342\217[\251-\254\260\263]|\342\227[\275-\276]|" \
        "\342\230[\224-\225]|\342\231[\210-\223\277]|\342\232[\223\241\252-\253\275-\276]|" \
        "\342\233[\204-\205\216\224\252\262-\263\265\272\275]|\342\234[\205\212-\213\250]|" \
        "\342\235[\214\216\223-\225\227]|\342\236[\225-\227\260\277]|\342\254[\233-\234]|" \
        "\342\255[\220\225]|\342\272[\200-\231\233-\277]|\342\273[\200-\263]|" \
        "\342\277[\200-\225\260-\277]|\343\203|\343\205|\343[\211-\277]|" \
        "\343\200[\200-\251\256-\276]|\343\201[\201-\277]|\343\202[\200-\226\233-\277]|" \
        "\343\204[\205-\257\261-\277]|\343\206[\200-\216\220-\277]|\343\207[\200-\243\257-\277]|" \
        "\343\210[\200-\236\240-\277]|\352[\200-\221]|\352[\260-\277]|\352\222[\200-\214\220-\277]|" \
        "\352\223[\200-\206]|\352\245[\240-\274]|\355[\200-\235]|\355\236[\200-\243]|" \
        "\357[\244-\250]|\357\252|\357\251[\200-\255\260-\277]|\357\253[\200-\231]|" \
        "\357\270[\220-\231\260-\277]|\357\271[\200-\222\224-\246\250-\253]|\357\274[\201-\277]|" \
        "\357\275[\200-\240]|\357\277[\240-\246]"
    CHECK = ENVIRON["CHECK_FILE"]
    width += 0; below += 0
    nslots = split("bold dim italic under blink reverse hidden strike over fg bg ulc", slot, " ")
    reset()
}
{
    s = $0
    if (index(s, "%") && (k = joined_bar(s))) {
        head = substr(s, 1, k - 1); sub(/ +$/, "", head)
        m = alone(head)
        add(head); lone[n] = m
        s = substr(s, k)
    }
    # the PROMPT_SP mark with its padding, which is drawn invisibly (checked after add())
    pad = index(s, "%") && match(s, PCT_PAD) && mark_after(substr(s, 1, RSTART))
    m = index(s, "%") && alone(s)
    add(s); lone[n] = m
    if (isbar(n) || pad && !shows()) {                          # padding up to the pane width
        sub(/ +$/, "", L[n]); sub(/ +$/, "", P[n])
    }
}
END {
    before[n + 1] = sgr()
    for (i = 1; i <= n; i++) keep[i] = !lone[i]                 # lines that are only the mark
    # 1. runs of bars ending in a prompt line: all but the last
    for (i = 1; i <= n; i++) {
        if (!isbar(i) || !isbar(i + 1)) continue
        for (j = i + 1; j <= n && isbar(j); j++) ;
        if (j <= n && isprompt(j)) for (k = i; k < j - 1; k++) keep[k] = 0
        i = j - 1
    }
    # 2. empty prompts followed by another prompt (after any blank lines)
    for (i = 1; i <= n; i++) {
        if (!keep[i] || !isempty(i)) continue
        for (j = i + 1; j <= n && (!keep[j] || blank(j)); j++) ;
        if (j > n || !(isbar(j) || isprompt(j))) continue
        for (k = i; k < j; k++) keep[k] = 0
        # the bar of the stack goes too, unless that next prompt has none
        if (isbar(j) && (b = kept_before(i)) && isbar(b)) keep[b] = 0
    }
    # and prompt lines that the next kept line repeats and continues (the bar above them stays:
    # it is that line's)
    for (i = 1; i <= n; i++) {
        if (!keep[i] || !isprompt(i) || isempty(i)) continue
        for (j = i + 1; j <= n && !keep[j]; j++) ;
        if (j > n || !isprompt(j)) continue
        s = P[i]; sub(/[ \t]+$/, "", s)
        if (length(P[j]) > length(s) && substr(P[j], 1, length(s)) == s) keep[i] = 0
    }
    # 3. the last prompt, if the shell was waiting at it: where the cursor was in the text typed
    # there, from its prompt line to the end; else from the last line up through ">" lines and
    # wrapped rows to the prompt line
    for (last = n; last > 0 && (!keep[last] || blank(last)); last--) ;
    if (last > 0 && state == "prompt" && (top = edited())) {
        for (k = top; k <= n; k++) keep[k] = 0
        if ((b = kept_before(top)) && isbar(b)) keep[b] = 0
    } else if (last > 0 && state == "prompt") {
        top = last
        if (!isbar(last))
            while (top > 0 && keep[top] && !isprompt(top) && (wraps(top) || iscont(top))) top--
        if (top > 0 && keep[top] && isprompt(top) && unfinished(top, last) == 1) {
            for (k = top; k <= last; k++) keep[k] = 0
            if ((b = kept_before(top)) && isbar(b)) keep[b] = 0
        } else if (top == last && isbar(last)) keep[last] = 0      # printed just before saving
    }
    # 4. print the kept lines up to the last one that is not blank; a line after removed ones
    # starts with the colours that were in effect before it
    for (last = n; last > 0 && (!keep[last] || blank(last)); last--) ;
    printed = ""                                                # the colours after the lines printed
    for (i = 1; i <= last; i++) {
        if (!keep[i]) continue
        s = L[i]
        if (printed != before[i]) s = esc "[0m" before[i] s
        printed = before[i + 1]
        if (i == last && printed != "") s = s esc "[0m"
        print s
    }
}
