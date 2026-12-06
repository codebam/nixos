# ExLlamaV3 (ROCm / RDNA3 gfx1100) + OpenAI-compatible HTTP server (`exl3-server`).
#
# Built from codebam/rocm_exl3 (`qwen4-rocm-server`), which tracks upstream
# turboderp-org/exllamav3 v1.7.0 (native ROCm/RDNA3 kernels + Qwen4MoE support)
# with Pablo-Aguiar's single-file `exl3_server` and a PreTrainedTokenizerFast
# fallback for Qwen4Tokenizer on transformers 5.22.
#
# Uses the official PyTorch rocm7.2 cp314 binary wheel instead of nixpkgs'
# source-built torchWithRocm (which compiles PyTorch + AOTriton for all 16 ROCm
# targets), while compiling `exllamav3_ext` natively against nixpkgs ROCm 7.2.4
# for `gfx1100` only.
{
  lib,
  fetchFromGitHub,
  fetchurl,
  symlinkJoin,
  writeShellApplication,
  autoPatchelfHook,
  stdenv,
  clang,
  ninja,
  which,
  zlib,
  libdrm,
  numactl,
  elfutils,
  ncurses,
  libxcrypt-legacy,
  rocmPackages,
  python3,
  python3Packages,
}:
let
  rocmToolkit = symlinkJoin {
    name = "rocm-toolkit-exl3";
    paths = [
      rocmPackages.clr
      rocmPackages.hipblas
      rocmPackages.hipblas-common
      rocmPackages.hipblaslt
      rocmPackages.rocblas
      rocmPackages.miopen
      rocmPackages.rccl
      rocmPackages.rocthrust
      rocmPackages.rocprim
      rocmPackages.hipcub
      rocmPackages.hiprand
      rocmPackages.rocrand
      rocmPackages.hipsparse
      rocmPackages.rocsparse
      rocmPackages.hipfft
      rocmPackages.rocsolver
      rocmPackages.hipsolver
      rocmPackages.rocm-device-libs
      rocmPackages.rocm-runtime
      rocmPackages.rocm-comgr
      rocmPackages.llvm.clang
      rocmPackages.llvm.lld
    ];
  };

  torch-rocm-bin = python3Packages.buildPythonPackage {
    pname = "torch";
    version = "2.14.1+rocm7.2";
    format = "wheel";

    src = fetchurl {
      url = "https://download-r2.pytorch.org/whl/rocm7.2/torch-2.14.1%2Brocm7.2-cp314-cp314-manylinux_2_28_x86_64.whl";
      hash = "sha256-43i6+QugbJiOI0RJeHpv2drGDc2Gnu81z8yVRs0/HxQ=";
    };

    nativeBuildInputs = [ autoPatchelfHook ];
    buildInputs = [
      stdenv.cc.cc.lib
      zlib
      libdrm
      numactl
      elfutils
      ncurses
      libxcrypt-legacy
      rocmPackages.clr
      rocmPackages.rocm-runtime
      rocmPackages.rocm-comgr
      rocmPackages.rocm-smi
      rocmPackages.amdsmi
    ];

    # Optional MPI / NVTX / CUDA / legacy ROCm profiler libraries that the
    # manylinux wheel links weakly or never loads on single-GPU ROCm inference.
    autoPatchelfIgnoreMissingDeps = [
      "libcuda.so.1"
      "libnvidia-ml.so.1"
      "libmpi*.so*"
      "libopen-rte*.so*"
      "libopen-pal*.so*"
      "libibverbs.so.*"
      "libnuma.so.1"
      "libtinfo.so.5"
      "libncurses.so.5"
      "libbz2.so.1"
    ];

    propagatedBuildInputs = with python3Packages; [
      filelock
      typing-extensions
      sympy
      networkx
      jinja2
      fsspec
      triton
    ];

    # Never strip GPU fatbins embedded in torch/lib/*.so.
    dontStrip = true;
    # Wheel metadata names `pytorch-triton-rocm`; nixpkgs provides `triton`
    # with AMD codegen under the `triton` dist name.
    dontCheckRuntimeDeps = true;
    doCheck = false;
  };

  # Override `torch` across this private Python package set so deps like
  # safetensors, transformers, and llguidance do not pull in nixpkgs'
  # source-built torchWithRocm + aotriton (which compile for all 16 targets).
  exl3Python = python3.override {
    self = exl3Python;
    packageOverrides = _pyFinal: pyPrev: {
      torch = torch-rocm-bin;
      torchWithRocm = torch-rocm-bin;
      safetensors = pyPrev.safetensors.overridePythonAttrs { doCheck = false; };
      transformers = pyPrev.transformers.overridePythonAttrs { doCheck = false; };
      llguidance = pyPrev.llguidance.overridePythonAttrs { doCheck = false; };
    };
  };

  exllamav3 = exl3Python.pkgs.buildPythonPackage {
    pname = "exllamav3";
    version = "1.7.0-unstable-2026-12-06";
    pyproject = true;

    src = fetchFromGitHub {
      owner = "codebam";
      repo = "rocm_exl3";
      rev = "3cd2f976b358c8e6b6a89d918ec9c196a4bd8f5f";
      hash = "sha256-vfVRjxhpSY0lwbbpOMLzAI/mseXmkdD/OR/6P3mafFk=";
    };

    build-system = with exl3Python.pkgs; [
      setuptools
      wheel
    ];

    nativeBuildInputs = [
      clang
      ninja
      which
      rocmToolkit
      torch-rocm-bin
    ];

    buildInputs = [ rocmToolkit ];

    dependencies = with exl3Python.pkgs; [
      torch
      triton
      tokenizers
      numpy
      rich
      typing-extensions
      safetensors
      pillow
      pyyaml
      marisa-trie
      pydantic
      llguidance
    ];

    # nixpkgs' `ninja` provides the CLI binary without Python dist-info, so
    # remove the pip `ninja` requirement from pyproject.toml.
    postPatch = ''
      substituteInPlace pyproject.toml \
        --replace-fail ', "ninja"' "" \
        --replace-fail '"ninja",' ""
    '';

    env = {
      ROCM_HOME = "${rocmToolkit}";
      ROCM_PATH = "${rocmToolkit}";
      HIP_PATH = "${rocmToolkit}";
      PYTORCH_ROCM_ARCH = "gfx1100";
      TORCH_NO_COMPILER_WRAPPER = "1";
    };

    preBuild = ''
      export CC="${clang}/bin/clang"
      export CXX="${clang}/bin/clang++"
      export MAX_JOBS="$NIX_BUILD_CORES"
    '';

    postInstall = ''
      mkdir -p "$out/share"
      cp -r rocm_tools/exl3_server "$out/share/exl3_server"
    '';

    # Never strip HIP device code objects from exllamav3_ext*.so.
    dontStrip = true;
    dontCheckRuntimeDeps = true;
    doCheck = false;
  };

  pythonEnv = exl3Python.withPackages (
    ps:
    [ exllamav3 ]
    ++ (with ps; [
      torch
      triton
      fastapi
      uvicorn
      sse-starlette
      transformers
      jinja2
    ])
  );
  exl3Entrypoint = writeShellApplication {
    name = "exl3-server";
    runtimeEnv = {
      ROCM_HOME = "${rocmToolkit}";
      ROCM_PATH = "${rocmToolkit}";
      HIP_PATH = "${rocmToolkit}";
    };
    # Bootstrap `server.py` with a non-interactive PreTrainedTokenizerFast
    # fallback (matches fork commit f333f60e without recompiling exllamav3_ext)
    # so checkpoints naming unregistered tokenizer classes like Qwen4Tokenizer
    # never block a headless systemd service on a trust_remote_code prompt.
    text = ''
      exec ${lib.getExe pythonEnv} - "$@" <<'PY'
      import os, runpy, sys
      from exllamav3.tokenizer.tokenizer import Tokenizer

      def _load_hf_tokenizer(self):
          if self.hf_tokenizer is None:
              from transformers import AutoTokenizer, PreTrainedTokenizerFast
              try:
                  self.hf_tokenizer = AutoTokenizer.from_pretrained(
                      self.config.directory,
                      trust_remote_code=False,
                  )
              except (ValueError, KeyError):
                  tok_file = os.path.join(self.config.directory, "tokenizer.json")
                  tok = PreTrainedTokenizerFast(tokenizer_file=tok_file)
                  ct_file = os.path.join(self.config.directory, "chat_template.jinja")
                  if os.path.isfile(ct_file):
                      with open(ct_file, encoding="utf-8") as f:
                          tok.chat_template = f.read()
                  self.hf_tokenizer = tok
          return self.hf_tokenizer

      Tokenizer._load_hf_tokenizer = _load_hf_tokenizer
      server_dir = "${exllamav3}/share/exl3_server"
      sys.path.insert(0, server_dir)
      sys.argv[0] = os.path.join(server_dir, "server.py")
      runpy.run_path(sys.argv[0], run_name="__main__")
      PY
    '';
  };
in
exl3Entrypoint
