{ lib
, rustPlatform
, fetchgit
}:

rustPlatform.buildRustPackage rec {
  pname = "kiln-relay";
  version = "0-unstable-2026-12-30";

  src = fetchgit {
    url = "https://git.neet.dev/zuckerberg/kiln.git";
    rev = "f01549fec0027f6fdb8678ac7c8d7407e1ca6949";
    sparseCheckout = [ "crates/kiln-td-relay" ];
    hash = "sha256-7S28ZF766GDMqrS9nUcEQjdj9RnGOJKqMcX1j0pCjs0=";
  };
  sourceRoot = "${src.name}/crates/kiln-td-relay";

  cargoLock.lockFile = ./Cargo.lock;
  postPatch = ''
    cp ${./Cargo.toml} Cargo.toml
    cp ${./Cargo.lock} Cargo.lock
  '';

  # They measure time against a real clock, which a busy builder stretches.
  # kiln runs them.
  doCheck = false;

  meta = {
    description = "WebSocket relay where two players of a kiln game meet";
    homepage = "https://git.neet.dev/zuckerberg/kiln";
    license = with lib.licenses; [ mit asl20 ];
    mainProgram = "kiln-td-relay";
    platforms = lib.platforms.linux;
  };
}
