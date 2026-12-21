{
  stdenv,
  lib,
  fetchFromGitHub,
  buildGoModule,
  coreutils,
  libnotify,
  pcsclite,
  pkg-config,
}:

buildGoModule (finalAttrs: {
  pname = "yubikey-agent";
  # nixpkgs ships 0.1.6, which predates v0.2.0's post-quantum hybrid keys
  # (ssh-mldsa44-ed25519 / ssh-mldsa87-p384) and 256-bit-free defaults.
  version = "0.2.0";

  src = fetchFromGitHub {
    owner = "FiloSottile";
    repo = "yubikey-agent";
    rev = "v${finalAttrs.version}";
    hash = "sha256-YIIw2pqEoG1jZs9uQfhaXM5Tfj6aXTIrpQ4UrAbY/nY=";
  };

  vendorHash = "sha256-yPzy0r5ogxSE6A433OalqcGVuEvtLm+Vn2fRSXfWdk4=";

  buildInputs = lib.optional stdenv.hostPlatform.isLinux (lib.getDev pcsclite);
  nativeBuildInputs = lib.optionals stdenv.hostPlatform.isLinux [ pkg-config ];

  postPatch = lib.optionalString stdenv.hostPlatform.isLinux ''
    substituteInPlace main.go --replace-fail '"notify-send"' '"${libnotify}/bin/notify-send"'
  '';

  doCheck = false;
  subPackages = [ "." ];

  ldflags = [
    "-s"
    "-w"
  ];

  postInstall = lib.optionalString stdenv.hostPlatform.isLinux ''
    mkdir -p $out/lib/systemd/user
    substitute contrib/systemd/user/yubikey-agent.service $out/lib/systemd/user/yubikey-agent.service \
      --replace-fail 'ExecStart=yubikey-agent' "ExecStart=$out/bin/yubikey-agent" \
      --replace-fail 'ExecReload=/bin/kill' "ExecReload=${coreutils}/bin/kill"
  '';

  meta = {
    description = "Seamless ssh-agent for YubiKeys with post-quantum support";
    mainProgram = "yubikey-agent";
    license = lib.licenses.bsd3;
    homepage = "https://filippo.io/yubikey-agent";
    platforms = lib.platforms.darwin ++ lib.platforms.linux;
  };
})
