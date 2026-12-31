# Local TinyASR CLI (pkgs/tinyasr/tinyasr.py) backed by audio.cpp's
# audiocpp_cli and the Pirate Face-fetched TinyASR GGUF. Used by the standalone
# tinyasr-dictate app for batch and live dictation; the Hermes `tinyasr` plugin
# talks to audiocpp_cli directly.
{
  lib,
  stdenv,
  makeWrapper,
  python3,
  audio-cpp,
}:

stdenv.mkDerivation {
  pname = "tinyasr";
  version = "0.1.0";

  dontUnpack = true;

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin $out/libexec
    install -Dm644 ${./tinyasr/tinyasr.py} $out/libexec/tinyasr.py
    makeWrapper ${python3}/bin/python3 $out/bin/tinyasr \
      --add-flags "$out/libexec/tinyasr.py" \
      --set TINYASR_BINARY ${lib.getExe' audio-cpp "audiocpp_cli"}
    runHook postInstall
  '';

  meta = {
    description = "TinyASR (audio.cpp GGUF) speech-to-text with live dictation";
    mainProgram = "tinyasr";
    platforms = lib.platforms.unix;
  };
}
