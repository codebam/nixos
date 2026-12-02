{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  python3,
}:

stdenvNoCC.mkDerivation {
  pname = "usplit";
  version = "0.1.0-unstable-2026-12-02";

  src = fetchFromGitHub {
    owner = "codebam";
    repo = "usplit";
    rev = "0235ad7ff62ac208d9407e719a52e158697c6914";
    hash = "sha256-56jHD3NIxQts2nhseR1+q6OV9Z/b+5rxvb7+tKhw+7k=";
  };

  # python3 in buildInputs lets patchShebangs pin #!/usr/bin/env python3 to the
  # store interpreter so usplit works even in minimal environments.
  buildInputs = [ python3 ];

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 usplit "$out/bin/usplit"
    runHook postInstall
  '';

  meta = {
    description = "Personal quantum Universe Splitter CLI backed by quflip.codebam.ca";
    homepage = "https://github.com/codebam/usplit";
    mainProgram = "usplit";
    platforms = lib.platforms.unix;
  };
}
