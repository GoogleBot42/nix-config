{ lib
, rustPlatform
, llvmPackages
, pkg-config
, libbpf
, elfutils
, zlib
}:

rustPlatform.buildRustPackage {
  pname = "siri-remote";
  version = "0.1.0";

  src = ./daemon;
  cargoLock.lockFile = ./daemon/Cargo.lock;

  nativeBuildInputs = [ pkg-config llvmPackages.clang-unwrapped ];
  buildInputs = [ libbpf elfutils zlib ];

  # The HID-BPF object the daemon embeds. It needs no headers, and the
  # unwrapped compiler because the cc wrapper adds flags the BPF target
  # rejects.
  preBuild = ''
    clang -O2 -g -Wall -Werror -target bpf -c bpf/rdesc.bpf.c -o rdesc.bpf.o
    export SIRI_REMOTE_BPF=$PWD/rdesc.bpf.o
  '';

  meta = {
    description = "Apple TV Siri Remote (A2854) as a keyboard";
    license = lib.licenses.gpl2Only;
    mainProgram = "siri-remote";
    platforms = lib.platforms.linux;
  };
}
