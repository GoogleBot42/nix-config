# The Shaderc source tree that llama.cpp's Vulkan backend builds for its
# run-time shader compiler. Its build downloads these archives unless
# GGML_VULKAN_SHADERC_SOURCE_DIR points at them. The pins must match
# ggml/src/ggml-vulkan/cmake/shaderc/sources.json of every llama.cpp built
# with this: machines/fry/llama-server.nix and ollama-vulkan.
{ fetchurl, runCommand }:

let
  archive = repo: rev: sha256: fetchurl {
    name = "${baseNameOf repo}-${rev}.tar.gz";
    url = "https://codeload.github.com/${repo}/tar.gz/${rev}";
    inherit sha256;
  };
in
runCommand "ggml-vulkan-shaderc-sources" { } ''
  unpack() {
    mkdir -p "$2"
    tar -xzf "$1" --strip-components=1 -C "$2"
  }
  unpack ${archive "google/shaderc" "b64fd42c4a2a9d501c47aca5d3571f7673a5e9cc" "b0f73c2f50df5f24e78fae6d04f1e95131c65ea3ea13fd8998a317a5d632a51f"} "$out"
  unpack ${archive "KhronosGroup/glslang" "e1b562a8bed273a02f30b59b66a5d499793cede5" "907174a24713c6202c146f164bf81783f1fbc79c8cb821a30f18f159eb980312"} "$out/third_party/glslang"
  unpack ${archive "KhronosGroup/SPIRV-Tools" "ef96ed763b43b59b33b31b362f09a02b729fa1c9" "82c62146083fd558735a3171cf97cfc47903ca7d368482e87f94bd44883c0f00"} "$out/third_party/spirv-tools"
  unpack ${archive "KhronosGroup/SPIRV-Headers" "04fd3caa1e8267e4d95c806cad901181728e1006" "392f4801409aad9c4f1b77745f179952fd6264e4c8bd0fc1bc45dfa6807bf6d0"} "$out/third_party/spirv-headers"
''
