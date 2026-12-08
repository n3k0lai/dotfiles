# Windows RDP wrapper, uses sdl-freerdp (SDL3, native Wayland).
# Hyprland window rules in extras-kiss.conf / extras-blade.conf match the
# SDL window class com.freerdp.client.sdl3 plus the /title: strings.
function werk
    set -l local_mode 0
    set -l cmd ""
    for arg in $argv
        switch "$arg"
            case --local -L
                set local_mode 1
            case -k --kill
                __werk_kill
                return $status
            case -h --help
                echo "usage: werk [-l|-s|-k] [-L|--local]"
                echo "  (none)  tiled session on workspace 3 (default)"
                echo "  -l      fullscreen 2560x1440"
                echo "  -s      tiled 1920x1080"
                echo "  -k      kill all werk RDP sessions"
                echo "  -L, --local"
                echo "          use SSH host work-local (LAN) instead of Tailscale"
                return 0
            case -l -s
                set cmd $arg
            case '*'
                echo "usage: werk [-l|-s|-k] [-L|--local]" >&2
                return 1
        end
    end

    if not set -q WORK_IP
        source /run/agenix/work_creds 2>/dev/null
        or begin
            echo "creds not found, choom."
            return 1
        end
    end

    set -l target $WORK_IP
    if test $local_mode -eq 1
        set target (command ssh -G work-local 2>/dev/null | awk 'tolower($1)=="hostname" {print $2; exit}')
        if test -z "$target"; or test "$target" = work-local
            echo "work-local is not in ssh config" >&2
            return 1
        end
    end

    set -l existing (__werk_pids)
    if test (count $existing) -gt 0
        echo "killing "(count $existing)" existing werk session(s)..."
        __werk_kill --quiet
        sleep 0.5
    end

    echo "logging into $target"

    # Clipboard off: rdpclip on the work PC leaked 70+ GB of commit via clipboard redirection.
    set -l clip_opts \
        -clipboard \
        /kbd:remap:0x5B=0x0,remap:0x5C=0x0 \
        -grab-keyboard \
        /cert:tofu \
        +home-drive \
        /dynamic-resolution \
        /smartcard \
        /audio-mode:2
    # Audio: /audio-mode:2 is "none", so the client never opens the playback
    # channel. /microphone is gone for the same reason: both load FreeRDP's
    # pulse backend, and pipewire-pulse on kiss has been refusing new clients
    # ("too many client application connections"), which makes FreeRDP abort
    # with Assertion 'c' failed at ../src/pulse/context.c:1087.
    # Cert: tofu trusts the work PC on first connect and refuses it later if
    # the certificate changes.
    # Keyboard: sdl-freerdp grabs the keyboard when the mouse enters the window
    # (FreeRDP_GrabKeyboard defaults to true), which uses the Wayland
    # shortcuts-inhibit protocol and swallows Hyprland's Super binds.
    # -grab-keyboard turns that grab off so Super stays with Hyprland. The
    # /kbd:remap above still drops the Windows keys if they reach the client.

    # Seed /w /h from the focused monitor so the first framebuffer is not
    # the Windows login-dialog size (that is what letterboxes the tile).
    set -l mon_w 1920
    set -l mon_h 1080
    set -l dims (hyprctl monitors -j 2>/dev/null | jq -r '
        .[] | select(.focused == true)
        | "\(.width - .reserved[0] - .reserved[2]) \(.height - .reserved[1] - .reserved[3])"
    ')
    if test (count $dims) -eq 2
        set mon_w $dims[1]
        set mon_h $dims[2]
    end

    set -l size_opts
    switch "$cmd"
        case -l
            set size_opts /w:2560 /h:1440 /title:werk-fullscreen
        case -s
            set size_opts /w:1920 /h:1080 /title:werk-small
        case "*"
            set size_opts /w:$mon_w /h:$mon_h /title:werk-tiled
    end

    # Credentials go to sdl-freerdp over stdin, one argument per line, so the
    # password never shows up in the process list the way /p:$WORK_PWD did.
    # /args-from is used instead of /from-stdin because /from-stdin still
    # prompts for a missing domain and would eat the password line.
    printf '%s\n' $size_opts /u:$WORK_USR "/p:$WORK_PWD" /v:$target $clip_opts | sdl-freerdp /args-from:stdin &

    disown
    # Login modal keeps the small size; nudge after map + after desktop
    # so /dynamic-resolution actually fires (same as opening a terminal).
    __werk_reflow_loop &
    disown
end

function __werk_nudge --argument-names addr
    hyprctl dispatch focuswindow "address:$addr" >/dev/null
    hyprctl dispatch resizeactive 2 2 >/dev/null
    sleep 0.12
    hyprctl dispatch resizeactive -2 -2 >/dev/null
end

function __werk_reflow_loop
    set -l tries 0
    set -l seen 0
    while test $tries -lt 50
        set -l addr (hyprctl clients -j 2>/dev/null | jq -r '
            .[] | select((.class | test("freerdp"; "i")) and (.title | test("werk-"; "i")))
            | .address' | head -1)
        if test -n "$addr"
            set seen (math $seen + 1)
            if contains $seen 1 3 6 12 20
                __werk_nudge $addr
            end
        end
        sleep 0.5
        set tries (math $tries + 1)
    end
end

function __werk_pids
    # Since the args go in over stdin, the /title:werk-* string is no longer in
    # the process cmdline; the cmdline is just "sdl-freerdp /args-from:stdin".
    # Anchored so a shell or editor whose cmdline merely mentions it is skipped.
    pgrep -f -- '^(sdl-|x)?freerdp /args-from:stdin$' 2>/dev/null
end

function __werk_kill --argument-names quiet
    set -l pids (__werk_pids)
    if test (count $pids) -eq 0
        test "$quiet" != --quiet; and echo "no werk sessions running"
        return 0
    end

    for pid in $pids
        test "$quiet" != --quiet; and echo "killing werk $pid"
        kill -9 $pid 2>/dev/null
    end

    hyprctl clients -j 2>/dev/null | python3 -c "
import json, subprocess, sys
for c in json.load(sys.stdin):
    if c.get('class') in ('com.freerdp.client.sdl3', 'sdl-freerdp', 'xfreerdp'):
        subprocess.run(
            ['hyprctl', 'dispatch', 'closewindow', f\"pid:{c['pid']}\"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
" 2>/dev/null

    test "$quiet" != --quiet; and echo "done"
end