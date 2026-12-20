{ pkgs ? import (builtins.getFlake "nixpkgs") { } }:
pkgs.mkShell {
  packages = [
    pkgs.beamPackages.elixir
    # pgvector is for searching by meaning.
    (pkgs.postgresql.withPackages (ps: [ ps.pgvector ]))
    # For the projects that agents work on.
    pkgs.git
    # For the tests of the mock-up.
    pkgs.zsh
  ]
    # The sandbox for agents. It only exists for Linux.
    ++ pkgs.lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.bubblewrap
    # Reloads the page when a file changes. Other systems have this built in.
    ++ pkgs.lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.inotify-tools
    # For the browser tests. Nix has it for Linux only. Elsewhere, set CHROMIUM to one.
    ++ pkgs.lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.chromium;

  shellHook = ''
    # Keeps Elixir's own tools in the project instead of the home folder.
    export MIX_HOME=$PWD/.mix HEX_HOME=$PWD/.mix/hex
    export ELIXIR_MAKE_CACHE_DIR=$PWD/.mix/cache
    # What runs the model for searching by meaning. GCC refuses its code.
    export XLA_CACHE_DIR=$PWD/.mix/xla CXX=${pkgs.clang}/bin/clang++
    # The development database lives in the project too. psql, initdb and pg_ctl read these.
    export PGDATA=$PWD/.postgres PGHOST=127.0.0.1 PGUSER=postgres
  '';
}
