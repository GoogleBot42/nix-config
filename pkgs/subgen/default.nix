{ lib
, stdenvNoCC
, fetchFromGitHub
, makeWrapper
, python3
, whisper-cpp
, ffmpeg
}:

let
  python = python3.withPackages (ps: with ps; [
    fastapi
    uvicorn
    requests
    python-multipart
    ffmpeg-python
    watchdog
    av
    huggingface-hub
    numpy
    opentelemetry-api
  ]);
in
stdenvNoCC.mkDerivation {
  pname = "subgen";
  version = "0-unstable-2026-12-24";

  src = fetchFromGitHub {
    owner = "McCloudS";
    repo = "subgen";
    rev = "d7e0c39891fdea057940bbb9769ec2e122f979d9";
    hash = "sha256-QhQQeGd9/VBj2OF36uiJQAyklftJYuEbe9RhXDmF+mc=";
  };

  nativeBuildInputs = [ makeWrapper ];

  # Upstream listens on every interface and has no setting for it; nothing
  # here authenticates callers, so keep it on loopback.
  postPatch = ''
    substituteInPlace subgen.py \
      --replace-fail 'host="0.0.0.0"' 'host="127.0.0.1"'
  '';

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -D -m644 -t $out/share/subgen subgen.py language_code.py
    makeWrapper ${python}/bin/python3 $out/bin/subgen \
      --add-flags $out/share/subgen/subgen.py \
      --prefix PATH : ${lib.makeBinPath [ whisper-cpp ffmpeg ]}
    runHook postInstall
  '';

  meta = with lib; {
    description = "Whisper speech-to-subtitle server, whisper.cpp backend";
    homepage = "https://github.com/McCloudS/subgen";
    license = licenses.mit;
    mainProgram = "subgen";
    platforms = platforms.linux;
  };
}
