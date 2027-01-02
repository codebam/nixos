{
  lib,
  stdenv,
  python3,
  libsecret,
  makeWrapper,
}:

stdenv.mkDerivation {
  pname = "ytlive";
  version = "0.1.0";

  # Source mirrored from the private repo github:codebam/ytlive (the Nix
  # access token cannot read that private repo), so this derivation is offline
  # and self-contained.
  src = ./ytlive;

  nativeBuildInputs = [
    makeWrapper
    python3
  ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib/ytlive $out/bin
    cp -r ytlive $out/lib/ytlive/
    makeWrapper ${python3}/bin/python3 $out/bin/ytlive \
      --prefix PYTHONPATH : "$out/lib/ytlive" \
      --prefix PATH : "${libsecret}/bin" \
      --add-flags "-m ytlive"
    runHook postInstall
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    PYTHONPATH=$PWD python3 -m unittest discover -s tests -v
    runHook postCheck
  '';

  meta = {
    description = "YouTube live chat in the terminal (YouTube Data API + InnerTube, read + send)";
    homepage = "https://github.com/codebam/ytlive";
    mainProgram = "ytlive";
    platforms = lib.platforms.unix;
  };
}
