{
  writeShellApplication,
  sequoia-sq,
  coreutils,
  gnugrep,
  gnused,
}:

# Minimal gpg.program shim so Git can sign and verify commits/tags using
# sequoia-sq (OpenPGP v6 / ML-DSA-65+Ed25519) directly without gpg-agent.
# sequoia-chameleon-gnupg (0.13.1) is still on sequoia-openpgp 2.0.0 and
# delegates secret-key operations to GnuPG 2.4's gpg-agent, neither of which
# supports ML-DSA.
writeShellApplication {
  name = "sq-git-gpg";
  runtimeInputs = [
    sequoia-sq
    coreutils
    gnugrep
    gnused
  ];
  text = ''
    set -euo pipefail

    mode=""
    status_fd=""
    signer=""
    sig_file=""

    while [ $# -gt 0 ]; do
      case "$1" in
        --status-fd=*)
          status_fd="''${1#--status-fd=}"
          ;;
        --status-fd)
          shift
          status_fd="''${1:-}"
          ;;
        --verify)
          mode="verify"
          ;;
        -u|--local-user)
          shift
          signer="''${1:-}"
          ;;
        -u*)
          signer="''${1#-u}"
          ;;
        -bsau)
          mode="sign"
          shift
          signer="''${1:-}"
          ;;
        -bsa|-sab|-ab|-ba|-s|-b|--sign|--detach-sign)
          mode="sign"
          ;;
        --armor|-a|--batch|--no-tty|--keyid-format=*|--keyid-format)
          if [ "$1" = "--keyid-format" ]; then
            shift
          fi
          ;;
        --)
          shift
          break
          ;;
        -*)
          # Ignore other gpg compatibility flags passed by git
          ;;
        *)
          if [ "$mode" = "verify" ] && [ -z "$sig_file" ]; then
            sig_file="$1"
          fi
          ;;
      esac
      shift
    done

    emit_status() {
      if [ -n "$status_fd" ]; then
        printf '%s\n' "$1" >&"$status_fd"
      fi
    }

    if [ "$mode" = "sign" ]; then
      if [ -z "$signer" ]; then
        echo "sq-git-gpg: missing signing key (-u)" >&2
        exit 1
      fi
      emit_status "[GNUPG:] BEGIN_SIGNING"
      sq sign --signature-file - --signer "$signer"
      emit_status "[GNUPG:] SIG_CREATED D 22 8 00 $(date +%s) $signer"
      exit 0
    fi

    if [ "$mode" = "verify" ]; then
      if [ -z "$sig_file" ]; then
        echo "sq-git-gpg: missing signature file for --verify" >&2
        exit 1
      fi
      out_file=$(mktemp)
      trap 'rm -f "$out_file"' EXIT
      if sq verify --signature-file "$sig_file" >"$out_file" 2>&1; then
        cat "$out_file" >&2
        fp=$(sed -nE 's/.*Authenticated signature made by ([0-9A-F]{40,64}).*/\1/p' "$out_file" | sed -n '1p')
        uid=$(sed -nE 's/.*Authenticated signature made by [0-9A-F]{40,64} \((.*)\)$/\1/p' "$out_file" | sed -n '1p')
        if [ -z "$fp" ]; then
          fp=$(grep -Eo '[0-9A-F]{40,64}' "$out_file" | sed -n '1p' || true)
        fi
        [ -z "$fp" ] && fp="0000000000000000000000000000000000000000"
        [ -z "$uid" ] && uid="$fp"
        emit_status "[GNUPG:] NEWSIG"
        emit_status "[GNUPG:] GOODSIG $fp $uid"
        emit_status "[GNUPG:] VALIDSIG $fp $(date -u +%Y-%m-%d) $(date +%s) 0 6 0 22 8 00 $fp"
        emit_status "[GNUPG:] TRUST_ULTIMATE 0 pgp"
        exit 0
      else
        cat "$out_file" >&2
        emit_status "[GNUPG:] BADSIG 0000000000000000 unknown"
        exit 1
      fi
    fi

    echo "sq-git-gpg: unsupported invocation" >&2
    exit 1
  '';
}
