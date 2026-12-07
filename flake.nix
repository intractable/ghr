{
  description = "ghr: a terminal dashboard for GitHub pull requests, issues, and notifications";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        cargoToml = builtins.fromTOML (builtins.readFile ./Cargo.toml);
      in
      {
        packages.default = pkgs.rustPlatform.buildRustPackage {
          pname = "ghr";
          inherit (cargoToml.package) version;
          src = pkgs.lib.cleanSource ./.;
          cargoLock.lockFile = ./Cargo.lock;
          # The sandbox build links -lsqlite3 even with rusqlite's bundled feature.
          buildInputs = [ pkgs.sqlite ];
          # Checkout, PR-create and range-diff tests drive a real git.
          nativeCheckInputs = [ pkgs.git ];
          meta = {
            inherit (cargoToml.package) description homepage;
            license = pkgs.lib.licenses.mit;
            mainProgram = "ghr";
          };
        };

        devShells.default = pkgs.mkShell {
          packages = with pkgs; [
            cargo
            rustc
            clippy
            rustfmt
            rust-analyzer
            gh
            git
            jq
          ];
          RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}";
        };

        formatter = pkgs.nixfmt-rfc-style;
      }
    );
}
