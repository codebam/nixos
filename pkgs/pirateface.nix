# Pirate Face CLI (github:pirateface/pirateface_cli), the `pf` command:
# BitTorrent download and seeding of Hugging Face models, and the replacement
# for the openface-seed daemon (see desktop/configuration/services.nix).
# Upstream requires Python >=3.12,<3.14, so it builds against python313 rather
# than nixpkgs' default python3 3.14.
{
  lib,
  python313Packages,
  fetchFromGitHub,
}:

python313Packages.buildPythonApplication (finalAttrs: {
  pname = "pirateface";
  version = "0.4.1";
  pyproject = true;

  src = fetchFromGitHub {
    owner = "pirateface";
    repo = "pirateface_cli";
    tag = "v${finalAttrs.version}";
    hash = "sha256-NAlCZRoEIQ5zblyvYAJ3W+scWES+c71mXY5jCstgYaA=";
  };

  build-system = [ python313Packages.hatchling ];

  dependencies = with python313Packages; [
    huggingface-hub
    libtorrent-rasterbar
    tqdm
    # resumablesha256 is an optional dependency (work/resumable_hash.py imports
    # it in a try/except) and is not packaged in nixpkgs. Without it, pf work
    # saves its hash checkpoint only at file boundaries.
  ];

  # libtorrent-rasterbar's python output ships only the compiled libtorrent
  # module (no .dist-info), and resumablesha256 is an optional upstream
  # dependency not packaged in nixpkgs, so the wheel's Requires-Dist cannot be
  # matched against installed distributions; pythonImportsCheck covers both
  # imports instead.
  dontCheckRuntimeDeps = true;

  # nixpkgs' libtorrent-rasterbar is built with TORRENT_ABI_VERSION=2, which
  # omits the deprecated session settings (cache_size, cache_size_volatile)
  # that the PyPI wheels keep; pf passes them to lt.session() and would raise
  # KeyError("unknown name in settings_pack: cache_size"). Use only the
  # settings this build's libtorrent actually exposes.
  postPatch = ''
    substituteInPlace src/pirateface/client/torrent/session.py \
      --replace-fail \
        'settings = _session_settings(debug)' \
        'settings = {k: v for k, v in _session_settings(debug).items() if k in lt.default_settings()}'
  '';

  # Upstream's tests are not in the released tarball's import path and its
  # pytest suite needs the network; the package is checked by importing it.
  doCheck = false;

  pythonImportsCheck = [
    "pirateface"
    "libtorrent"
  ];

  meta = {
    description = "Download and seed Hugging Face models over BitTorrent from Pirate Face";
    homepage = "https://github.com/pirateface/pirateface_cli";
    license = lib.licenses.mit;
    mainProgram = "pf";
    platforms = lib.platforms.unix;
  };
})
