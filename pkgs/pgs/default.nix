{ lib
, buildGoModule
, fetchFromGitHub
, makeWrapper
}:

buildGoModule rec {
  pname = "pgs";
  version = "0-unstable-2026-12-30";

  src = fetchFromGitHub {
    owner = "picosh";
    repo = "pico";
    rev = "2a605e1e861e08cf7094df1301c2f1362c6cebe6";
    hash = "sha256-IswCKkOa03Se29b4gozSFyWPrtXYkVkF9erwAULvHxU=";
  };

  vendorHash = "sha256-Ekp0W5Zcgihd7V6YdSEKtDwAtkdIGxmJGu9UKNboBiw=";

  patches = [ ./configurable-limits.patch ];

  subPackages = [ "cmd/pgs/standalone" ];

  nativeBuildInputs = [ makeWrapper ];

  ldflags = [ "-s" "-w" ];

  postInstall = ''
    install -D -m755 $GOPATH/bin/standalone $out/share/pgs/pgs
    mkdir -p $out/share/pgs/pkg/apps/pgs
    cp -r pkg/apps/pgs/html pkg/apps/pgs/public $out/share/pgs/pkg/apps/pgs/
    makeWrapper $out/share/pgs/pgs $out/bin/pgs
  '';

  meta = with lib; {
    description = "Self-hostable static site hosting service using SSH";
    homepage = "https://github.com/picosh/pico";
    license = licenses.mit;
    mainProgram = "pgs";
    platforms = platforms.linux;
  };
}
