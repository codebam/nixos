{
  pkgs,
  lib,
  osConfig,
  ...
}:

let
  # Which screen the user is on, as "name x y scale", or nothing.
  #
  # The sway config gets this from `swaymsg -t get_outputs`; Viewport has no
  # such command, so this asks the control socket directly. `output.query` is
  # answered with the whole layout and the active output flagged -- the shell
  # tracks which that is, because it follows the pointer and the keyboard.
  #
  # Prints nothing when the compositor does not report an active output, which
  # is what a session older than that field does. Every caller has to cope.
  # Read rather than piped through socat: the socket is a broadcast stream that
  # stays open after the answer, so a pipeline can only stop on an idle timeout
  # -- a second of waiting before the screen is frozen, which is a second of the
  # screen changing.
  activeOutput = pkgs.writeScript "viewport-active-output" ''
    #!${pkgs.python3}/bin/python3
    import json, os, socket, sys

    runtime = os.environ.get("XDG_RUNTIME_DIR") or "/run/user/%d" % os.getuid()
    display = os.environ.get("WAYLAND_DISPLAY") or "wayland-0"
    path = os.path.join(runtime, "viewport-%s.sock" % display)

    # Any failure at all means "no active output": the caller has a path for
    # that, and a screenshot binding that raises a traceback is worse than one
    # that falls back.
    try:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(1.0)
        sock.connect(path)
        sock.sendall(b'{"type":"output.query"}\n')
        buffered = b""
        while True:
            chunk = sock.recv(65536)
            if not chunk:
                break
            buffered += chunk
            while b"\n" in buffered:
                line, buffered = buffered.split(b"\n", 1)
                if not line.strip():
                    continue
                try:
                    message = json.loads(line)
                except ValueError:
                    continue
                if message.get("type") != "output.layout":
                    continue
                # The layout has arrived; there is no second answer to wait for.
                for output in message.get("outputs", []):
                    if output.get("active"):
                        print("%s %d %d %s" % (output["name"], output["x"],
                                               output["y"], output["scale"]))
                        sys.exit(0)
                sys.exit(0)
    except Exception:
        pass
  '';

  # The notification sound: a dog bark, one of the four alert sounds GNOME 2
  # shipped. GNOME dropped the chooser and the files with it; MATE, being that
  # desktop's fork, is what still carries them. The freedesktop sound theme --
  # the one every distribution installs -- has no equivalent, which is why this
  # is not simply a `sound_name`.
  #
  # The file alone, not the package holding it. mate-media is a mixer
  # application: 1.3G of closure, GTK and all, to carry 13kB of ogg. Copying it
  # out means the sound is in the runtime closure and the mixer is not.
  bark = pkgs.runCommand "bark.ogg" { } ''
    cp ${pkgs.mate-media}/share/sounds/mate/default/alerts/bark.ogg $out
  '';

  screenshot = pkgs.writeShellScript "screenshot" ''
    set -euo pipefail
    shots="$HOME/Pictures/Screenshots"
    mkdir -p "$shots"
    out="$shots/screenshot-$(date +%Y%m%d%H%M%S).png"
    # The screen being looked at, not every screen joined into one wide image
    # -- which is what a bare `grim` writes on two monitors.
    read -r focused _ _ _ < <(${activeOutput}) || true
    if [ -n "''${focused:-}" ]; then
      ${pkgs.grim}/bin/grim -o "$focused" "$out"
    else
      ${pkgs.grim}/bin/grim "$out"
    fi
    ${pkgs.wl-clipboard}/bin/wl-copy --type image/png < "$out"
  '';

  # Freeze the screen, then crop the frozen copy: a menu that closes when it
  # loses the pointer is still in the picture, which is the whole point of
  # grabbing before selecting.
  #
  # The freeze has to be one output. `grim` with no `-o` writes the entire
  # layout, so on two monitors `imv -f` was showing both of them shrunk into
  # one fullscreen window on one screen -- and the coordinates slurp reported
  # described the desktop, not that picture.
  #
  # The crop then discarded the selection anyway: slurp prints "X,Y WxH" and
  # ImageMagick's -crop wants "WxH+X+Y". It does not reject the other
  # spelling, it ignores it, so every selection saved and copied the untouched
  # two-monitor grab.
  screenshotSelect = pkgs.writeShellScript "screenshot-select" ''
    set -euo pipefail
    shots="$HOME/Pictures/Screenshots"
    mkdir -p "$shots"

    read -r focused ox oy scale < <(${activeOutput}) || true
    if [ -z "''${focused:-}" ]; then
      # No active output to freeze. Selecting on the live desktop and letting
      # grim cut the region out of the layout is still right, it just cannot
      # hold the screen still while the selection is made.
      region=$(${pkgs.slurp}/bin/slurp) || exit 0
      [ -n "$region" ] || exit 0
      out="$shots/screenshot-$(date +%Y%m%d%H%M%S).png"
      ${pkgs.grim}/bin/grim -g "$region" "$out"
      ${pkgs.wl-clipboard}/bin/wl-copy --type image/png < "$out"
      exit 0
    fi

    temp_file=$(mktemp -t screenshot-XXXXXX.png)
    imv_pid=""
    cleanup() {
      [ -n "$imv_pid" ] && kill "$imv_pid" 2>/dev/null || true
      rm -f "$temp_file"
    }
    trap cleanup EXIT

    ${pkgs.grim}/bin/grim -o "$focused" "$temp_file"
    ${pkgs.imv}/bin/imv -f "$temp_file" &
    imv_pid=$!
    sleep 0.2
    # Bare, deliberately. `slurp -o "$focused"` reads as "select on this
    # output" and is nothing of the kind: -o takes no argument -- it adds a
    # snap rectangle for every output -- and the name was a positional
    # argument slurp ignores. The selection was never held to the frozen
    # output while the crop below assumed it was, so a drag on the other
    # monitor cropped a region that is not in the file: ImageMagick warns
    # "geometry does not contain image", writes a 1x1 PNG, and exits 0, which
    # `set -e` cannot see. A selection spanning both monitors was truncated at
    # the edge just as quietly.
    region=$(${pkgs.slurp}/bin/slurp) || exit 0
    [ -n "$region" ] || exit 0

    # The frozen file's own size, which is what the selection has to fall
    # inside. Read from the file rather than assumed from the mode: the output
    # is captured at its transform and scale, and this is the picture that
    # exists.
    # The newline is not decoration: `identify` writes the format string and
    # nothing else, and `read` reports failure at an EOF it did not reach
    # through one -- which under `set -e` is the whole script, two lines after
    # the screen was frozen.
    read -r fw fh < <(
      ${pkgs.imagemagick}/bin/magick identify -format "%w %h\n" "$temp_file"
    )

    # slurp answers in the layout's own coordinates and the frozen file is one
    # output's pixels: shift by the output's origin, and multiply by its scale,
    # which is the factor between the two. A 1.5x monitor selected 400 wide is
    # 600 pixels of the file.
    #
    # Unless the selection is not on that output at all, or hangs over its
    # edge -- both of which are ordinary on two monitors, because only the
    # focused one is frozen and the other is still live and still selectable.
    # Then there is no crop of this file that answers, and awk says so.
    pos=''${region%% *}
    size=''${region##* }
    read -r mode cx cy cw ch < <(
      ${pkgs.gawk}/bin/awk -v x="''${pos%%,*}" -v y="''${pos##*,}" \
        -v w="''${size%%x*}" -v h="''${size##*x}" \
        -v ox="$ox" -v oy="$oy" -v s="$scale" -v fw="$fw" -v fh="$fh" \
        'BEGIN {
           inside = (x >= ox && y >= oy &&
                     (x + w) <= ox + fw / s && (y + h) <= oy + fh / s)
           if (!inside) { print "live 0 0 0 0"; exit }
           printf "crop %d %d %d %d\n",
                    int((x - ox) * s + 0.5), int((y - oy) * s + 0.5),
                    int(w * s + 0.5), int(h * s + 0.5) }'
    )

    out="$shots/screenshot-$(date +%Y%m%d%H%M%S).png"
    if [ "$mode" = crop ]; then
      ${pkgs.imagemagick}/bin/magick "$temp_file" \
        -crop "''${cw}x''${ch}+''${cx}+''${cy}" +repage "$out"
    else
      # Off the frozen output, so cut it out of the live desktop instead: the
      # pixels are right, they were simply not held still while the selection
      # was made. Better than a screenshot of one pixel.
      ${pkgs.grim}/bin/grim -g "$region" "$out"
    fi
    ${pkgs.wl-clipboard}/bin/wl-copy --type image/png < "$out"
  '';

  # True on the Steam Deck, which runs the same session the desktop does.
  # Its sway config (steamdeck/home.nix) used Mod1 as the modifier -- a
  # handheld has no Super key of its own -- so the bindings below give its
  # keyboard Alt mirrors of the built-ins that matter there, alongside the
  # F-key chords it carried under sway.
  isDeck = osConfig.networking.hostName == "nixos-steamdeck";

  # What Mod4+Return opens, and what the deck's Alt+Return mirrors. One
  # definition, so the two cannot drift.
  terminalCommand = "ghostty";

  playerctl = "${pkgs.playerctl}/bin/playerctl";
  wpctl = "${pkgs.wireplumber}/bin/wpctl";
  brightnessctl = "${pkgs.brightnessctl}/bin/brightnessctl";

  # The microphone mute binding, shared by the Mod4 chord, XF86AudioMicMute,
  # and the deck's Alt mirror so all three agree on one mute state.
  micMute = "exec ${wpctl} set-mute @DEFAULT_AUDIO_SOURCE@ toggle";

  # The deck's session `startup`, wrapped.
  #
  # The compositor runs `startup` before Xwayland has reported a display:
  # `xdisplay` is recorded when Xwayland's Ready event arrives on the event
  # loop, and the startup command is spawned before that loop first turns.
  # So an X11 client started here gets no DISPLAY and dies with "unable to
  # open a connection to X" -- steam is one. Xwayland is already spawned and
  # says Ready moments later, so wait for its display and hand it over.
  deckStartup = pkgs.writeShellScript "viewport-deck-startup" ''
    export PATH=${
      lib.makeBinPath [
        pkgs.procps
        pkgs.gnugrep
        pkgs.coreutils
      ]
    }:/run/current-system/sw/bin:$PATH
    for _ in $(seq 1 30); do
      display=$(pgrep -af 'Xwayland :[0-9]' | grep -oE ':[0-9]+' | head -n1)
      if [ -n "$display" ]; then
        export DISPLAY="$display"
        exec steam -silent -desktop
      fi
      sleep 1
    done
    echo "viewport-deck-startup: no Xwayland display after 30s; start steam from the launcher" >&2
    exit 1
  '';
in
{
  # Viewport's bootstrap config: the tier that has to keep working when the web
  # shell does not. The shell is fetched at startup, and if it fails to load
  # anything it owned dies with it — a binding defined here still works in that
  # state, which is the difference between a broken desktop and a machine you
  # cannot quit without switching to a TTY.
  xdg.configFile."viewport/config.json".text = builtins.toJSON (
    {
      layout = "scrolling";
      # Switching to the workspace already focused returns to the one before
      # it instead -- sway's workspace_auto_back_and_forth, which the deck's
      # Alt+<n> mirrors depend on just as much as the built-in Mod4 chords.
      workspace_auto_back_and_forth = true;
      rules = [
        # Don't capture OBS Studio
        {
          app_id = "com.obsproject.Studio";
          capture = false;
        }
      ];

      # What Mod4+Return opens. Without it the compositor falls back to its
      # built-in default, which is foot.
      terminal = terminalCommand;

      # The desktop background, taken from stylix so that the picture the rest of
      # the session is themed against is the one the compositor draws. Stylix has
      # no target for this compositor and never will set it by itself, so this is
      # the wiring: without these two lines the shell paints its own gradient and
      # `stylix.image` reaches nothing.
      #
      # The fitting names are stylix's own -- viewport takes `fill`, `fit`,
      # `stretch`, `center` and `tile`, which is `imageScalingMode` exactly -- so
      # this is handed across rather than translated.
      wallpaper = "${osConfig.stylix.image}";
      wallpaper_mode = osConfig.stylix.imageScalingMode;

      outputs = {
        "*" = {
          max_refresh = true;
        };
      }
      # The deck's panel is mounted portrait; rotation is a per-output key, so
      # the wildcard above cannot carry it. The value is NOT the sway line's:
      # sway's `output eDP-1 { transform = "90"; }` (steamdeck/home.nix) and
      # Viewport's "90" do not turn the same way -- "90" here leaves the panel
      # upside down, "270" is upright (verified on the deck, 2026-10-02).
      // lib.optionalAttrs isDeck {
        "eDP-1" = {
          transform = "270";
        };
      };

      # What a notification sounds like when the program sending it does not ask
      # for something else. Viewport holds org.freedesktop.Notifications itself,
      # so this is the setting a mako or dunst config would carry -- there is no
      # notification daemon here to configure instead. A sender's own `sound-file`
      # or `sound-name` hint wins over this, and `suppress-sound` silences it.
      notifications = {
        sound_file = "${bark}";
      };

      adaptive_sync = true;
      bar = "auto";
      logo = false;
      tutorial = false;

      # Startup for the deck: the Steam client in desktop mode, wrapped so it
      # finds Xwayland's display (see deckStartup above -- a bare
      # `steam -silent -desktop` here starts before Xwayland has reported one
      # and dies with "unable to open a connection to X"). One shot; the
      # client supervises itself. `null` is the absent key on the other hosts.
      startup = if isDeck then "${deckStartup}" else null;

      # Override the whole right side of the bar with an explicit, ordered list.
      # A bare string is a built-in module (net, disk, cpu, load, memory, panel,
      # clock, mode); an object is a widget, as bar_widgets used to take. The
      # layout: volume far left, then the Pickering weather, network, the root
      # disk with the /games watcher right after it, and the rest of the modules.
      # The live OLED mean-drive "panel" widget is deliberately left out of the
      # bar: it rasterises every output's wallpaper on a 5s timer
      # (PANEL_WIDGET_INTERVAL in data/shell/panel.js), which stalls the shell's
      # main thread and visibly freezes animated wallpapers like oled-snake.
      bar_items = [
        { type = "volume"; }
        { type = "mic"; }
        {
          type = "weather";
          location = "Pickering, ON, Canada";
        }
        "net"
        "disk"
        {
          type = "disk";
          path = "/games";
        }
        "cpu"
        "load"
        "memory"
      ]
      ++ [
        "mode"
        "clock"
      ];

      # Space around and between windows, in pixels. `inner` is the gap between
      # adjacent windows; `outer` is extra space around the edge of the output,
      # added on top of the inner gap. `smart` drops the inner gap on a single
      # window. Every layout model reads the same values, so a few numbers space
      # the whole desktop.
      gaps = {
        inner = 15;
        smart = true;
      };

      # The frame around a window. `radius` is the corner in pixels, on the
      # outside of the border, and `width` is how thick that border is. Both are
      # read by the compositor as well as the shell: a window's contents are a
      # surface the compositor draws, so it crops each client to the same corner
      # the page drew — square here, which costs it nothing.
      border = {
        radius = 0;
        width = 2;
      }
      # OLED: the focused border drifts through dim, low-saturation hues so no
      # subpixel carries a static bright load (the stock focus blue runs its
      # blue channel at ~93% drive). Dim + moving, not a bright loop — the same
      # reasoning as the gradient wallpaper above. Desktop only, like the
      # wallpaper: the deck's LCD has no burn-in to manage.
      // lib.optionalAttrs (!isDeck) {
        animated = true;
      };

      # Inactive window dimming: compositor-side opacity multipliers.
      # `inactive` dims every unfocused window to 85% so the focused one
      # reads at a glance in the scrolling layout; `active` and
      # `fullscreen` stay at 1 so a fullscreen window never dims itself.
      # All three default to 1 (no dimming) when absent.
      opacity = {
        active = 1;
        inactive = 0.85;
        fullscreen = 1;
      };

      # A deliberately minimal theme block: only the focus hue. Every key here is
      # written straight onto the document as a CSS custom property (`applyTheme`,
      # data/shell/windows.js), so overriding them replaces whatever shell.css
      # does with those tokens. Flattening bg and the glows to black and
      # transparent meant the wallpaper vignette, the elevation shadows and the
      # workspace-pill glow all resolved to black-on-black or nothing at all — so
      # those are left alone. The one key set is border-focus, the Kanagawa Dragon
      # teal (base0C), so the OLED border drift wanders around the same teal/sage
      # family as the gradient wallpaper rather than the stock Tokyo Night blue.
      # The drift dims and desaturates it regardless; this only chooses the hue.
      theme = {
        "border-focus" = "#8ea4a2";
      };

      # Takes the pointer image off the screen once it has been still that long
      # — the arrow parked in the middle of a film. Any use of the pointer brings
      # it back at once; typing does not, deliberately. Only the drawn image
      # goes: focus and position are unchanged, so no client is told the mouse
      # left. Milliseconds, not the seconds the idle block uses, because the
      # useful values here are not whole seconds. Zero or absent is off.
      cursor = {
        hide_after_ms = 2000;
      };

      idle = {
        # The deck does not lock: a handheld has nothing to hide from and the
        # lock interrupts use. `lock_after = 0` is "off" (idle.rs arms only a
        # positive value). Blanking stays on for battery.
        lock_after = if isDeck then 0 else 120;
        # Ten seconds black before the lock lands; any key or pointer activity
        # in that window cancels the lock and brings the desk back. Zero or
        # absent would lock immediately, as before.
        lock_delay = 10;
        # No lock_command: the shell's own lock screen draws (clock, password box,
        # on-screen keyboard) as a translucent scrim over the wallpaper
        # (lock_transparent below). An idle lock leaves the screen blanked until
        # input rather than flashing bright with the locker.
        #
        # The deck blanks at fifteen minutes for battery. The desktop blanks at
        # the same two minutes the lock fires — the lock delay turns the outputs
        # off at lock_after anyway, and this is the end of the dim ramp below,
        # so the panel reaches the floor exactly as it goes off.
        blank_after = if isDeck then 900 else 120;
      }
      // lib.optionalAttrs (!isDeck) {
        # Ramp the OLED brightness down from 1.5 minutes of inactivity to the
        # 2-minute off, so the idle window is spent at falling drive rather
        # than full-brightness-then-off. Any input brightens it again. The deck's
        # LCD has no burn-in to manage, so the dim is desktop-only.
        dim_after = 90;
        dim_floor = 0.0;
      };

      # The built-in lock screen draws as a translucent scrim over the wallpaper
      # rather than an opaque cover; the desktop furniture is hidden while locked
      # so only the wallpaper shows through. See docs/configuration.md.
      lock_transparent = true;

      # binds_override appends/overrides keybindings on top of built-in defaults
      # without suppressing the default keymap.
      binds_override = {
        # Media playback keys (and Sway-matching Y/U/I + Macro1 chords).
        "XF86AudioPlay" = "exec ${playerctl} play-pause";
        "XF86AudioPause" = "exec ${playerctl} play-pause";
        "XF86AudioPrev" = "exec ${playerctl} previous";
        "XF86AudioNext" = "exec ${playerctl} next";
        "XF86AudioStop" = "exec ${playerctl} stop";
        "XF86Macro1" = "exec ${playerctl} next";
        "Shift+XF86Macro1" = "exec ${playerctl} previous";
        "Mod4+Shift+u" = "exec ${playerctl} play-pause";
        "Mod4+Shift+y" = "exec ${playerctl} previous";
        "Mod4+Shift+i" = "exec ${playerctl} next";
        # Audio volume, mute, and backlight keys (matching home/sway.nix 1%
        # steps with explicit store paths so every host resolves them).
        "XF86AudioRaiseVolume" = "exec ${wpctl} set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 1%+";
        "XF86AudioLowerVolume" = "exec ${wpctl} set-volume @DEFAULT_AUDIO_SINK@ 1%-";
        "XF86AudioMute" = "exec ${wpctl} set-mute @DEFAULT_AUDIO_SINK@ toggle";
        "XF86AudioMicMute" = micMute;
        "XF86MonBrightnessUp" = "exec ${brightnessctl} set +1%";
        "XF86MonBrightnessDown" = "exec ${brightnessctl} set 1%-";
        # Mute or unmute the microphone. wpctl talks to wireplumber, which is
        # what the bar's mic module and sway's push-to-talk binding already use,
        # so all three agree on one mute state.
        "Mod4+space" = micMute;
        "Mod4+x" = "exec ${screenshotSelect}";
        "Mod4+Shift+x" = "exec ${screenshot}";
        "Print" = "exec ${screenshot}";
        # Toggle game mode: strip shell animations, hide the bar and pause the
        # wallpaper drift while gaming; press again to restore them.
        "Mod4+g" = "game-mode";
        # Push-to-talk dictation (standalone tinyasr-dictate, VoxType's old
        # chord): press to start recording, again to stop, transcribe and
        # type. Mod4+c is otherwise unused by the built-in keymap.
        "Mod4+c" = "exec tinyasr-dictate toggle";
        # "Mod4+Shift+p" = "shell power";
      }
      # Same chord as in home/sway.nix. Throttles builds.slice down to a tenth of
      # the machine (and off the reserved cores) so a rebuild cannot stutter an
      # OBS capture; press again to give the CPU back. Only bound where the host
      # enables the module -- the Steam Deck imports this file too.
      // lib.optionalAttrs (osConfig.streamingMode.enable or false) {
        "Mod4+Shift+o" = "exec ${lib.getExe osConfig.streamingMode.package} toggle";
      }
      # The deck's chords, ported from its sway config (steamdeck/home.nix),
      # whose modifier was Mod1: the built-in keymap keeps its Mod4 chords, and
      # these are the Alt mirrors a handheld keyboard can press, beside the
      # F-keys sway bound:
      #
      # * F8 was a swaynag exit confirmation. The power picker is that
      #   confirmation now -- quit is one of its rows, beside suspend, power
      #   off and reboot -- and Ctrl+Alt+Backspace ends the session with no
      #   keymap involved, so the deck cannot end up with no way out.
      # * F9/F10 cycled workspaces under sway; F11 raised wvkbd, which the
      #   shell's own on-screen keyboard replaces (it also comes up on its own
      #   for the lock screen and focused text fields); F12 opened wmenu, which
      #   the built-in launcher answers.
      # * Alt+Tab copies what `defaults` installs for this session's layout:
      #   the scrolling strip keeps windows outside the view, so that chord is
      #   the shell's cycle, not the compositor's.
      // lib.optionalAttrs isDeck {
        "F8" = "shell power";
        "F9" = "shell workspace.prev";
        "F10" = "shell workspace.next";
        "F11" = "shell osk";
        "F12" = "shell launcher";
        "Alt+k" = "shell osk";
        "Alt+Return" = "exec ${terminalCommand}";
        # The built-in chords a keyboard without a Super key cannot type.
        "Alt+d" = "shell launcher";
        # Scrolling mode's resize: `defaults` binds Mod4+r to cycling the
        # focused column through niri's preset widths (1/3, 1/2, 2/3, full).
        # A Super key is one the deck's own controls cannot send, so the chord
        # has to be reachable without one -- it was the one built-in the Alt
        # list below was still missing.
        "Alt+r" = "shell layout.column.width";
        "Alt+Shift+q" = "close";
        "Alt+Tab" = "shell layout.focus next";
        "Alt+Shift+Tab" = "shell layout.focus prev";
        "Alt+space" = micMute;
        "Alt+x" = "exec ${screenshotSelect}";
        "Alt+Shift+x" = "exec ${screenshot}";
        "Alt+1" = "shell workspace.switch 1";
        "Alt+2" = "shell workspace.switch 2";
        "Alt+3" = "shell workspace.switch 3";
        "Alt+4" = "shell workspace.switch 4";
        "Alt+5" = "shell workspace.switch 5";
        "Alt+6" = "shell workspace.switch 6";
        "Alt+7" = "shell workspace.switch 7";
        "Alt+8" = "shell workspace.switch 8";
        "Alt+9" = "shell workspace.switch 9";
        # The physical power button, which sway bound to suspend.
        "XF86PowerOff" = "exec systemctl suspend";
      };
    }
    # The OLED desk draws its background with an animated WebGL2 fractal
    # extension (wallpapers/oled/fractal.js) that cycles smoothly through five
    # burn-in-safe fractal scenes (julia, buddhabrot, kleinian, kali, flame) on
    # a true #000000 ground, with oled-snake and oled-gradient kept registered
    # as alternates. Extensions render in the shell, so they work under the
    # Vulkan renderer; all scenes stay well inside the burn-in budgets in
    # wallpapers/oled/README.md. The stylix picture above stays as the final
    # fallback: clearing wallpaper_extension returns to it. Desktop only — the
    # deck's LCD has no burn-in to manage.
    // lib.optionalAttrs (!isDeck) {
      wallpaper_extensions = {
        oled-fractal = "wallpapers/oled-fractal.js";
        oled-gradient = "wallpapers/oled-gradient.js";
        oled-snake = "wallpapers/oled-snake.js";
      };
      wallpaper_extension = "oled-fractal";
      wallpaper_options = {
        mode = "cycle";
        palette = "ember";
        cycle_sec = 180;
        speed = 1.0;
        intensity = 1.0;
        zoom = 1.0;
        fps = 60;
        scale = 0.75;
      };
      # Sample the applied extension against the panel-drive budgets and log any
      # frame that blows them. "warn" keeps it up; "refuse" would take a bad
      # wallpaper down.
      wallpaper_oled_guard = "warn";
    }
  );

  # The extension scripts themselves, beside the config so the relative paths
  # above resolve to them. Authored with the rest of the OLED art in
  # wallpapers/oled/.
  xdg.configFile = {
    "viewport/wallpapers/oled-fractal.js".source = ../wallpapers/oled/fractal.js;
    "viewport/wallpapers/oled-gradient.js".source = ../wallpapers/oled/gradient.js;
    "viewport/wallpapers/oled-snake.js".source = ../wallpapers/oled/snake.js;
  };
}
