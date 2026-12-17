{ pkgs, ... }:
let
  # Trigger on-demand remote Nix builds on Google Cloud Build (`E2_HIGHCPU_32`
  # by default) with results signed (`gcp-nix-cache-1`) and uploaded to the
  # private `us-central1` GCS binary cache (`gs://codebam-nix-cloudbuild-cache`).
  #
  # Accepts either remote flake installables (`github:codebam/nixos#ripwire`,
  # zero local upload via `--no-source`) or local installables (`.#ripwire`,
  # staged into `gs://codebam-nix-cloudbuild-source` in `us-central1`).
  nix-cloud-build = pkgs.writeShellApplication {
    name = "nix-cloud-build";
    runtimeInputs = [
      pkgs.google-cloud-sdk
      pkgs.gnused
    ];
    text = ''
      set -euo pipefail

      PROJECT_ID="''${NIX_CLOUDBUILD_PROJECT:-codebam-nix-cloudbuild}"
      SOURCE_BUCKET="''${NIX_CLOUDBUILD_SOURCE_BUCKET:-codebam-nix-cloudbuild-source}"
      DEFAULT_CONFIG="${../cloudbuild.yaml}"

      MACHINE_TYPE=""
      TIMEOUT=""
      MAX_JOBS=""
      CORES=""
      NIX_BUILD_ARGS=""
      LOCAL_DIR=""
      ASYNC=0
      CONFIG_FILE="$DEFAULT_CONFIG"
      TARGET=""

      usage() {
        cat <<'EOF'
      Usage: nix-cloud-build [options] <flake-installable>

      Examples:
        nix-cloud-build github:codebam/nixos#ripwire
        nix-cloud-build .#packages.x86_64-linux.ripwire
        nix-cloud-build --machine-type default nixpkgs#hello
        nix-cloud-build --async github:codebam/nixos#nixosConfigurations.nixos-desktop.config.system.build.toplevel

      Options:
        --machine-type TYPE   Override worker machineType:
                                e2-highcpu-32 (default in cloudbuild.yaml)
                                e2-highcpu-8
                                default / unspecified (cheap 1-vCPU worker for smoke tests)
        --local DIR           Submit DIR as build source (auto-enabled when target starts with `.#` or `./`)
        --timeout DUR         Override Cloud Build timeout (e.g. 3600s)
        --max-jobs N          Override Nix max-jobs on worker
        --cores N             Override Nix cores per job on worker
        --extra-args STR      Extra arguments passed to `nix build` (e.g. "--impure")
        --config PATH         Path to cloudbuild.yaml (defaults to flake's cloudbuild.yaml)
        --async               Submit build and return immediately without streaming logs
        -h, --help            Show this help
      EOF
      }

      while [ $# -gt 0 ]; do
        case "$1" in
          --machine-type)
            MACHINE_TYPE="$2"
            shift 2
            ;;
          --local)
            LOCAL_DIR="$2"
            shift 2
            ;;
          --timeout)
            TIMEOUT="$2"
            shift 2
            ;;
          --max-jobs)
            MAX_JOBS="$2"
            shift 2
            ;;
          --cores)
            CORES="$2"
            shift 2
            ;;
          --extra-args)
            NIX_BUILD_ARGS="$2"
            shift 2
            ;;
          --config)
            CONFIG_FILE="$2"
            shift 2
            ;;
          --async)
            ASYNC=1
            shift
            ;;
          -h|--help)
            usage
            exit 0
            ;;
          -*)
            echo "nix-cloud-build: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
          *)
            if [ -n "$TARGET" ]; then
              echo "nix-cloud-build: unexpected extra positional argument: $1" >&2
              usage >&2
              exit 2
            fi
            TARGET="$1"
            shift
            ;;
        esac
      done

      if [ -z "$TARGET" ]; then
        echo "nix-cloud-build: missing <flake-installable>" >&2
        usage >&2
        exit 2
      fi

      if [[ "$TARGET" != *"#"* ]]; then
        echo "nix-cloud-build: target must include '#' (e.g. github:codebam/nixos#ripwire or .#ripwire)" >&2
        exit 2
      fi

      FLAKE_REF="''${TARGET%%#*}"
      FLAKE_ATTR="''${TARGET#*#}"

      # Detect local source refs (`.#attr` or `./sub#attr` or explicit --local).
      if [ -z "$LOCAL_DIR" ]; then
        case "$FLAKE_REF" in
          "."|"./"*|"/"*)
            LOCAL_DIR="$FLAKE_REF"
            FLAKE_REF="."
            ;;
        esac
      else
        FLAKE_REF="."
      fi

      TMPDIR="$(mktemp -d)"
      trap 'rm -rf "$TMPDIR"' EXIT

      EFFECTIVE_CONFIG="$CONFIG_FILE"
      if [ -n "$MACHINE_TYPE" ] || [ -n "$TIMEOUT" ]; then
        EFFECTIVE_CONFIG="$TMPDIR/cloudbuild.yaml"
        cp "$CONFIG_FILE" "$EFFECTIVE_CONFIG"

        if [ -n "$MACHINE_TYPE" ]; then
          case "''${MACHINE_TYPE,,}" in
            default|unspecified)
              # Drop machineType so Cloud Build uses its default low-cost worker.
              sed -i "/^[[:space:]]*machineType:/d" "$EFFECTIVE_CONFIG"
              sed -i "s/diskSizeGb: 200/diskSizeGb: 100/" "$EFFECTIVE_CONFIG"
              ;;
            e2-highcpu-32|e2_highcpu_32)
              sed -i "s/machineType: .*/machineType: 'E2_HIGHCPU_32'/" "$EFFECTIVE_CONFIG"
              ;;
            e2-highcpu-8|e2_highcpu_8)
              sed -i "s/machineType: .*/machineType: 'E2_HIGHCPU_8'/" "$EFFECTIVE_CONFIG"
              ;;
            *)
              UPPER_MT="$(printf '%s' "$MACHINE_TYPE" | tr '[:lower:]-' '[:upper:]_')"
              sed -i "s/machineType: .*/machineType: '$UPPER_MT'/" "$EFFECTIVE_CONFIG"
              ;;
          esac
        fi

        if [ -n "$TIMEOUT" ]; then
          sed -i "s/^timeout: .*/timeout: '$TIMEOUT'/" "$EFFECTIVE_CONFIG"
        fi
      fi

      # Use `^::^` delimiter in --substitutions so commas inside flake refs
      # or extra args are never misinterpreted as substitution separators.
      SUBS="^::^_FLAKE_REF=''${FLAKE_REF}::_FLAKE_ATTR=''${FLAKE_ATTR}"
      if [ -n "$MAX_JOBS" ]; then
        SUBS="''${SUBS}::_MAX_JOBS=''${MAX_JOBS}"
      fi
      if [ -n "$CORES" ]; then
        SUBS="''${SUBS}::_CORES=''${CORES}"
      fi
      if [ -n "$NIX_BUILD_ARGS" ]; then
        SUBS="''${SUBS}::_NIX_BUILD_ARGS=''${NIX_BUILD_ARGS}"
      fi

      ARGS=(
        beta builds submit
        --project="$PROJECT_ID"
        --config="$EFFECTIVE_CONFIG"
        --substitutions="$SUBS"
      )

      if [ "$ASYNC" -eq 1 ]; then
        ARGS+=(--async)
      fi

      if [ -n "$LOCAL_DIR" ]; then
        ARGS+=(--gcs-source-staging-dir="gs://''${SOURCE_BUCKET}/staging" "$LOCAL_DIR")
      else
        ARGS+=(--no-source)
      fi

      exec gcloud "''${ARGS[@]}"
    '';
  };
in
{
  home = {
    packages = [ nix-cloud-build ];

    # Expose the skill across every agent harness on this machine from one
    # source file so instructions cannot drift.
    file = {
      ".agents/skills/gcp-nix-build/SKILL.md".source = ./skills/gcp-nix-build/SKILL.md;
      ".claude/skills/gcp-nix-build/SKILL.md".source = ./skills/gcp-nix-build/SKILL.md;
      ".dsh/skills/gcp-nix-build/SKILL.md".source = ./skills/gcp-nix-build/SKILL.md;
      ".qwen/skills/gcp-nix-build/SKILL.md".source = ./skills/gcp-nix-build/SKILL.md;
    };
  };

  xdg.configFile = {
    "opencode/skills/gcp-nix-build/SKILL.md".source = ./skills/gcp-nix-build/SKILL.md;
  };
}
