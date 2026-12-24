{ config, pkgs, lib, ... }:

let
  # llama.cpp compiles its Vulkan shaders at run time with a Shaderc it builds
  # from these pinned sources: ggml/src/ggml-vulkan/cmake/shaderc/sources.json.
  shadercSources =
    let
      archive = repo: rev: sha256: pkgs.fetchurl {
        name = "${baseNameOf repo}-${rev}.tar.gz";
        url = "https://codeload.github.com/${repo}/tar.gz/${rev}";
        inherit sha256;
      };
    in
    pkgs.runCommand "ggml-vulkan-shaderc-sources" { } ''
      unpack() {
        mkdir -p "$2"
        tar -xzf "$1" --strip-components=1 -C "$2"
      }
      unpack ${archive "google/shaderc" "b64fd42c4a2a9d501c47aca5d3571f7673a5e9cc" "b0f73c2f50df5f24e78fae6d04f1e95131c65ea3ea13fd8998a317a5d632a51f"} "$out"
      unpack ${archive "KhronosGroup/glslang" "e1b562a8bed273a02f30b59b66a5d499793cede5" "907174a24713c6202c146f164bf81783f1fbc79c8cb821a30f18f159eb980312"} "$out/third_party/glslang"
      unpack ${archive "KhronosGroup/SPIRV-Tools" "ef96ed763b43b59b33b31b362f09a02b729fa1c9" "82c62146083fd558735a3171cf97cfc47903ca7d368482e87f94bd44883c0f00"} "$out/third_party/spirv-tools"
      unpack ${archive "KhronosGroup/SPIRV-Headers" "04fd3caa1e8267e4d95c806cad901181728e1006" "392f4801409aad9c4f1b77745f179952fd6264e4c8bd0fc1bc45dfa6807bf6d0"} "$out/third_party/spirv-headers"
    '';

  # The NemoChonk architecture (Mistral 5) needs a llama.cpp newer than nixpkgs carries.
  llamaCpp = (pkgs.llama-cpp.override { vulkanSupport = true; }).overrideAttrs (old: rec {
    version = "0-b${buildNumber}";
    buildNumber = "13705";
    src = pkgs.fetchFromGitHub {
      owner = "ggml-org";
      repo = "llama.cpp";
      tag = "b${buildNumber}";
      hash = "sha256-L7OAPVYDmtJ85EBIdgr3ZX9IdSB8bA2O1hQ8ZD6nJiA=";
    };
    npmDepsHash = "sha256-DTRhawes52okfj8z8F5fhrU7KeAOUoxyAcb1xaaRyiw=";
    # Asserts that reads from the build directory stay in direct I/O mode,
    # which depends on the builder's filesystem (fails on bcachefs).
    disabledTests = old.disabledTests ++ [ "test-llama-mmap" ];
    cmakeFlags = old.cmakeFlags ++ [
      (lib.cmakeFeature "LLAMA_BUILD_NUMBER" buildNumber)
      (lib.cmakeFeature "LLAMA_BUILD_COMMIT" "b3c4781")
      (lib.cmakeFeature "GGML_VULKAN_SHADERC_SOURCE_DIR" "${shadercSources}")
    ];
  });
in
{
  # The integrated GPU takes model memory from system RAM on demand (GTT), up
  # to this many 4 KiB pages: 80 GiB.
  boot.kernelParams = [ "ttm.pages_limit=20971520" ];

  services.llama-cpp = {
    enable = true;
    package = llamaCpp;
    settings = {
      host = "127.0.0.1"; # nginx proxy
      port = 12832;
      hf-repo = "ggml-org/NemoChonk-Nano-95B-A7B-Preview-GGUF:MXFP4";
      alias = "mistral-5-nano";
      n-gpu-layers = 99;
      flash-attn = "on";
      # The model's own window is 1M tokens, far more than fits in memory.
      ctx-size = 65536;
      parallel = 1;
      spec-type = "draft-mtp";
      spec-draft-n-max = 2;
      temp = 1.0;
      top-p = 1.0;
      min-p = 0.005;
      api-key-file = "/run/credentials/llama-cpp.service/api-key";
    };
  };

  age.secrets.llama-api-key.file = "${config.inputs.secrets}/llama-api-key.age";

  systemd.services.llama-cpp = {
    environment.XDG_CACHE_HOME = "/var/cache/llama-cpp";
    # The service runs as a dynamic user, which cannot read /run/agenix.
    serviceConfig.LoadCredential = "api-key:${config.age.secrets.llama-api-key.path}";
  };
}
