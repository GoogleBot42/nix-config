{ lib
, stdenv
, fetchFromGitHub
, fetchurl
, cmake
, pkg-config
, makeWrapper
, ffmpeg
, fftw
, zlib
, onnxruntime
}:

let
  # Not in nixpkgs. The build compiles these sources itself, so the checkout
  # is all it needs.
  libfvad = fetchFromGitHub {
    owner = "dpirch";
    repo = "libfvad";
    rev = "532ab666c20d3cfda38bca63abbb0f152706c369";
    hash = "sha256-TS/2ywq88AAPJEfYD5b0H7tzpAoigynsctzZodvPFzU=";
  };

  # The speech detector. Without it lapse falls back to libfvad, which is
  # much less accurate.
  sileroVad = fetchurl {
    url = "https://github.com/snakers4/silero-vad/raw/v6.2.1/src/silero_vad/data/silero_vad.onnx";
    sha256 = "1a153a22f4509e292a94e67d6f9b85e8deb25b4988682b7e174c65279d8788e3";
  };
in
stdenv.mkDerivation rec {
  pname = "lapse";
  version = "2.6.1";

  src = fetchFromGitHub {
    owner = "Schwponaco-org";
    repo = "lapse";
    rev = "v${version}";
    hash = "sha256-Pqvu/KwQtgE6TzJ3RyvpXwlAzkutfrXkX+5dcew/Ffs=";
  };

  nativeBuildInputs = [ cmake pkg-config makeWrapper ];
  buildInputs = [ ffmpeg fftw zlib ];

  cmakeFlags = [
    "-DFETCHCONTENT_FULLY_DISCONNECTED=ON"
    "-DFETCHCONTENT_SOURCE_DIR_LIBFVAD=${libfvad}"
  ];

  # onnxruntime is loaded at run time, not linked.
  postInstall = ''
    wrapProgram $out/bin/lapse \
      --set-default LAPSE_ONNXRUNTIME ${onnxruntime}/lib/libonnxruntime.so \
      --set-default LAPSE_VAD_MODEL ${sileroVad}
  '';

  # Exits non-zero unless the Silero detector loads.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    $out/bin/lapse --vad
    runHook postInstallCheck
  '';

  meta = with lib; {
    description = "Subtitle synchronisation against a video's speech";
    homepage = "https://github.com/Schwponaco-org/lapse";
    license = licenses.gpl3Only;
    mainProgram = "lapse";
    platforms = platforms.linux;
  };
}
