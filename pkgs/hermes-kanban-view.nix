{
  lib,
  python3Packages,
  fetchFromGitHub,
}:

python3Packages.buildPythonApplication {
  pname = "hermes-kanban-view";
  version = "0.1.0-unstable-2026-12-26";
  pyproject = true;

  src = fetchFromGitHub {
    owner = "codebam";
    repo = "hermes-kanban-view";
    rev = "c3b10053d31b75bd74c54dd907daa157c6198b25";
    hash = "sha256-Z5zib5ke8bcI+lVF2B/8UlfCnIZYnRd3wo1UWlXUs/0=";
  };

  build-system = [ python3Packages.setuptools ];

  # The stdlib unittest suite exercises read-only WAL contention, immutable
  # fallback, layout width invariants, and PTY live mode; patch the launcher
  # shebang before running it so the Nix sandbox resolves the store python3.
  checkPhase = ''
    runHook preCheck
    patchShebangs hermes-kanban-view
    python3 -m unittest discover -s tests -v
    runHook postCheck
  '';

  pythonImportsCheck = [ "hermes_kanban_view" ];

  meta = {
    description = "Minimal, read-only terminal Kanban board viewer for Hermes";
    homepage = "https://github.com/codebam/hermes-kanban-view";
    mainProgram = "hermes-kanban-view";
    platforms = lib.platforms.unix;
  };
}
