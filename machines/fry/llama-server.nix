{ config, pkgs, lib, ... }:

let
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
      (lib.cmakeFeature "GGML_VULKAN_SHADERC_SOURCE_DIR" "${pkgs.ggml-vulkan-shaderc-sources}")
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
