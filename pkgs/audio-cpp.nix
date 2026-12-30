# audio.cpp (github:0xShug0/audio.cpp): C++/ggml audio inference runtime.
# Only the tinyasr family is compiled in -- the GGUF-backed ASR that replaces
# the cloud ember-stt backend -- instead of upstream's default "full"
# composite, which links 190+ model families and takes far longer to build.
# Upstream's TinyASR support is only on main since 2026-12-26 (v0.9.9 predates
# it), so the source is pinned to an explicit commit.
{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  ninja,
}:

stdenv.mkDerivation {
  pname = "audio-cpp";
  version = "unstable-2026-12-28";

  src = fetchFromGitHub {
    owner = "0xShug0";
    repo = "audio.cpp";
    rev = "49f2663213202f8da20abb9eb240670689bc756f";
    hash = "sha256-ASfLC79kVpVoGDTVnM0aDhd4xQHSN+x141eIfeVtRx4=";
  };

  nativeBuildInputs = [
    cmake
    ninja
  ];

  cmakeFlags = [
    "-DCMAKE_BUILD_TYPE=RelWithDebInfo"
    "-DENGINE_ENABLE_NATIVE_CPU=ON"
    "-DENGINE_ENABLE_LLAMAFILE=ON"
    "-DAUDIOCPP_MODEL_SET=custom"
    "-DAUDIOCPP_MODELS=tinyasr"
  ];

  # The CLI and HTTP server are the runtime entry points. model_specs/ stays
  # beside them: normal (non-deployment) builds read the family spec from
  # ../model_specs relative to the executable.
  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin
    cp bin/audiocpp_cli bin/audiocpp_server $out/bin/
    cp -R $src/model_specs $out/model_specs
    runHook postInstall
  '';

  meta = with lib; {
    description = "High-performance C++ audio inference framework built on ggml";
    homepage = "https://github.com/0xShug0/audio.cpp";
    license = licenses.mit;
    platforms = platforms.unix;
    mainProgram = "audiocpp_cli";
  };
}
