{ lib
, stdenv
, rustc
, agenix
, git-credential-keepassxc
  # URL of the KeePassXC entry whose password is the age identity.
, entryUrl ? "https://agenix.nix-config.internal"
}:

stdenv.mkDerivation {
  pname = "agenix-keepassxc";
  version = "1";

  src = ./agenix-keepassxc.rs;
  dontUnpack = true;

  nativeBuildInputs = [ rustc ];

  # Read by env!() at compile time.
  env = {
    AGENIX = lib.getExe' agenix "agenix";
    GIT_CREDENTIAL_KEEPASSXC = lib.getExe' git-credential-keepassxc "git-credential-keepassxc";
    ENTRY_URL = entryUrl;
  };

  buildPhase = ''
    runHook preBuild
    rustc --edition 2021 -C opt-level=2 -D warnings -o agenix-keepassxc $src
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 agenix-keepassxc $out/bin/agenix-keepassxc
    runHook postInstall
  '';

  meta = {
    description = "agenix with the age identity fetched on demand from KeePassXC";
    mainProgram = "agenix-keepassxc";
    platforms = lib.platforms.linux;
  };
}
