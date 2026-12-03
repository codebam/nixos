# Qwen Code (`qwen`) pinned to QwenLM/qwen-code main. The nixpkgs pin carries
# 0.26.7; this rebuilds the same derivation from main rather than waiting for
# the pin to catch up. The build recipe is unchanged across the 0.27-0.29 line
# (pnpm workspaces, patch-package, `--cli-only` bundle, the cli-entry.js bin
# wrapper), so only version, src and the pnpm deps hash move.
{
  base,
  fetchFromGitHub,
  fetchPnpmDeps,
  pnpm_11,
}:
base.overrideAttrs (
  finalAttrs: _old: {
    version = "0.29.2-unstable-2026-12-03";

    src = fetchFromGitHub {
      owner = "QwenLM";
      repo = "qwen-code";
      rev = "31335d9c02845300cced27ae37117c794e5d9174";
      hash = "sha256-xblLI4OEko4nsIAfe4g7+mjgkEBzPIAy75VUA++nO10=";
    };

    pnpmDeps = fetchPnpmDeps {
      inherit (finalAttrs)
        pname
        version
        src
        ;
      pnpm = pnpm_11;
      fetcherVersion = 4;
      hash = "sha256-LkV2zf+rKHBWGiXkqd6/7RvXG5OVMy0hA5O94oeufHE=";
    };

    # Upstream main's package.json carries the release version ("0.29.2")
    # rather than the Nix -unstable-<date> suffix, so nixpkgs' versionCheckHook
    # rejects the `--version` output. Check the base version directly instead.
    nativeInstallCheckInputs = [ ];
    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      versionOutput="$($out/bin/qwen --version)"
      if [ "$versionOutput" != "0.29.2" ]; then
        echo "qwen --version printed '$versionOutput', expected '0.29.2'" >&2
        exit 1
      fi
      runHook postInstallCheck
    '';
  }
)
