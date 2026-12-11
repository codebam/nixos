{
  lib,
  buildGoModule,
  fetchFromGitHub,
  makeBinaryWrapper,
}:

buildGoModule (finalAttrs: {
  pname = "openface";
  version = "0.3.0";

  src = fetchFromGitHub {
    owner = "openface-ai";
    repo = "openface";
    tag = "v${finalAttrs.version}";
    hash = "sha256-xK/KW9CbtBb+GGCD08FwACfYjSxpavsCM1yzede/yBU=";
  };

  vendorHash = "sha256-/+rMIUPo3AjInbQHFdF5NHHBTyF7jqGHgJLuXnxYJWg=";

  subPackages = [ "cmd/openface" ];

  env.CGO_ENABLED = 0;

  ldflags = [
    "-s"
    "-w"
  ];

  nativeBuildInputs = [ makeBinaryWrapper ];

  # The binary lives in the read-only Nix store, so self-update checks would
  # only prompt for an unusable `openface update`; default them off while still
  # allowing explicit overrides.
  postInstall = ''
    wrapProgram "$out/bin/openface" \
      --set-default OPENFACE_NO_UPDATE_CHECK 1
  '';

  meta = {
    description = "Decentralized AI archiver, verified puller, and drop-in HF_ENDPOINT proxy (openface.co)";
    homepage = "https://github.com/openface-ai/openface";
    license = lib.licenses.mit;
    mainProgram = "openface";
    platforms = lib.platforms.unix;
  };
})
