{
  description = "Run Blood programs from Elixir in separate processes";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    blood-nix = {
      url = "github:grisetio/blood-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, flake-utils, blood-nix, ... }:
    flake-utils.lib.eachSystem [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ] (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        beam = pkgs.beamMinimal29Packages;

        # The version that workspace.blood pins (`just update-blood`).
        blood = blood-nix.lib.${system}.selectBlood { src = ./.; };

        # The Blood packages that the terminal program needs.
        blood-deps = (blood-nix.lib.${system}.buildBloodPackage {
          pname = "bloodline";
          version = "0.1.0";
          src = ./blood;
          emit = "source";
        }).bloodDeps;

        basePackages = with pkgs; [
          git
          just
          curl
          nixpkgs-fmt
          beam.erlang
          beam.elixir_1_20

          blood
        ];

        devPackages = [
          beam.elixir-ls
        ];

        env = {
          LANG = "C.UTF-8";
        };

        # Mix and Hex keep their archives and caches in the repository, so
        # they match this shell's Elixir and OTP. `just deps` installs them.
        shellHook = ''
          export MIX_HOME="$PWD/.nix-mix"
          export HEX_HOME="$PWD/.nix-hex"
          export PATH="$MIX_HOME/bin:$MIX_HOME/escripts:$PATH"
        '';

      in
      {
        packages = { inherit blood blood-deps; };

        # The recipe in README.md, "Building with Nix". It runs the Mix compiler
        # without network access, and then the program.
        checks.nix-build =
          pkgs.stdenv.mkDerivation {
            name = "bloodline-nix-build";
            src = ./.;
            nativeBuildInputs = [
              beam.erlang
              beam.elixir_1_20
              blood
            ];
            LANG = "C.UTF-8";
            MIX_ENV = "prod";
            # Mix only needs Hex to read the list of dependencies.
            MIX_PATH = "${beam.hex}/lib/erlang/lib/hex-${beam.hex.version}/ebin";
            BLOOD_OFFLINE = "1";
            BLOOD_TOOLCHAIN = "local";
            preConfigure = ''
              export HOME=$TMPDIR BLOOD_PKG_CACHE=$TMPDIR/blood-deps
              cp -r ${blood-deps} $BLOOD_PKG_CACHE
              chmod -R u+w $BLOOD_PKG_CACHE
            '';
            # The Elixir dependencies aren't needed to compile.
            buildPhase = ''
              runHook preBuild
              mix compile --no-deps-check
              runHook postBuild
            '';
            # With no input, the program sends only its ready message, [5, 1], and exits. The
            # last byte is the protocol version.
            installPhase = ''
              terminal=_build/prod/lib/bloodline/priv/bloodline/terminal
              [ "$($terminal < /dev/null | od -An -tx1 | tr -d ' \n')" = 00000003920501 ]
              install -Dm755 $terminal $out/bin/terminal
            '';
          };

        devShells = {

          ci = pkgs.mkShell {
            packages = basePackages;
            inherit env shellHook;
          };

          default = pkgs.mkShell {
            packages = basePackages ++ devPackages
              ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux
              (with pkgs; [ inotify-tools libnotify ])
              ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin [ pkgs.terminal-notifier ];

            inherit env shellHook;
          };

        };
      });
}
