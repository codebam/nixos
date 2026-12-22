{
  inputs,
  config,
  pkgs,
  ...
}:
let
  emberDictate = import ../../home/ember-dictate-package.nix {
    inherit inputs pkgs;
    openrouterKeyFile = config.sops.secrets.openrouter-api-key.path;
  };
  # Run the pure-userspace chord state-machine tests while building the exact
  # script systemd executes, so a logic regression fails the build.
  daemonPy =
    pkgs.runCommandLocal "ember-dictate-mouse.py"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python3 ${./ember-dictate-mouse.py} --self-test
        cp ${./ember-dictate-mouse.py} $out
      '';
in
{
  # Push-to-talk dictation with both mouse side buttons held down: records
  # while BTN_SIDE and BTN_EXTRA are held, stops and transcribes on the first
  # release. Individual side buttons still click normally (Back/Forward on
  # release); clicks are only suppressed for a two-button PTT chord. All other
  # mouse events pass through a uinput virtual mouse. Hotplug uses inotify on
  # /dev/input (never periodic full-directory scans, which stalled 1000 Hz
  # pointer forwarding for ~200ms every second).
  #
  # Runs as a root system service because /dev/input/event* is root:input 0660
  # without user ACLs on mice. Each spawned ember-dictate drops to codebam in
  # his graphical session (XDG_RUNTIME_DIR, Wayland, PipeWire/Pulse, D-Bus and
  # codebam-owned sops key), so recording/typing behaves like Mod4+c.
  systemd.services.ember-dictate-mouse = {
    description = "Mouse side-button push-to-talk for ember-dictate";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-udevd.service" ];
    serviceConfig = {
      ExecStart = "${pkgs.python3}/bin/python3 ${daemonPy} --user codebam --ember-dictate ${emberDictate}/bin/ember-dictate";
      Restart = "always";
      RestartSec = 2;
      # Let the SIGTERM handler cancel any active capture and release
      # EVIOCGRAB before systemd escalates to SIGKILL.
      TimeoutStopSec = 20;
    };
  };
}
