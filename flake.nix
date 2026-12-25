{
  description = "ember — Steam library tooling";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    ember-core = {
      # git, not the github: tarball endpoint, whose fetches truncate here.
      url = "git+https://github.com/axioncs/ember-core?ref=ember";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      ember-core,
    }:
    let
      systems = [ "x86_64-linux" ];
      forAllSystems =
        f:
        nixpkgs.lib.genAttrs systems (
          system:
          f (import nixpkgs {
            inherit system;
            config.allowUnfreePredicate =
              pkg:
              builtins.elem (nixpkgs.lib.getName pkg) [
                "steam"
                "steam-unwrapped"
              ];
          })
        );

      # The core release a NixOS install downloads instead of compiling.
      #
      # Set this when a version is tagged, so a rebuild substitutes the
      # published artifact instead of building the core.
      #
      # null is the correct state between tagging a release and pinning its
      # artifact: the hash cannot be known until CI has built it, and a stale
      # hash fails the tag's own verify step. `nix build .#core` builds from
      # source in that window — slower, but it cannot install the wrong
      # library. Set the block immediately after each tag, with the hash the
      # release workflow printed.
      coreRelease = {
        version = "0.10.0";
        url =
          "https://github.com/axioncs/ember/releases/download/v0.10.0/ember-v0.10.0-x86_64-linux.tar.gz";
        sha256 = "cef740bf23d87503c6f09bd7789aaeebb4d8f6eb92e5cffa1a02c83705c95e09";
      };

      # Beta artifact. Kept separate from the stable pin: the module's
      # `channel` option selects it, and a beta tag never disturbs stable
      # consumers. null means build the current ember-core input.
      coreReleaseBeta = {
        version = "0.10.0-beta.2";
        url =
          "https://github.com/axioncs/ember/releases/download/v0.10.0-beta.2/ember-v0.10.0-beta.2-x86_64-linux.tar.gz";
        sha256 = "52bc2d1f6c90718a4192b4ed16ec742b98e4bc955197a5cf4a45a687552e5701";
      };
    in
    {
      packages = forAllSystems (
        pkgs:
        let
          # Source build. Used directly by `nix build .#core-source`, and as the
          # fallback when a release is not wired up.
          coreSource = pkgs.callPackage ./packages/core { src = ember-core; };

          # Prebuilt core: downloads the published artifact, no compilation.
          coreReleasePkg =
            if coreRelease == null then
              null
            else
              pkgs.callPackage ./packages/core {
                release = coreRelease;
              };

          coreBeta =
            if coreReleaseBeta == null then
              coreSource
            else
              pkgs.callPackage ./packages/core {
                release = coreReleaseBeta;
              };

          cdp = pkgs.callPackage ./packages/cdp { };
        in
        {
          inherit coreSource coreBeta cdp;

          # What the module installs by default: the prebuilt artifact, which a
          # rebuild downloads instead of compiling. Set `coreRelease` to null to
          # build from source instead.
          core =
            if coreRelease == null then
              coreSource
            else
              coreReleasePkg;

          cli = pkgs.callPackage ./packages/cli { inherit cdp; };

          # Steam with the audit library injected. Usable directly for testing
          # without a system rebuild: nix run .#steam
          steam = pkgs.steam.override {
            extraEnv.LD_AUDIT = "${self.packages.${pkgs.stdenv.hostPlatform.system}.core}/lib/ember/ember-core.so";
          };

          default = self.packages.${pkgs.stdenv.hostPlatform.system}.core;
        }
      );

      nixosModules.default = import ./modules/nixos.nix { inherit self; };

      checks = forAllSystems (pkgs: {
        # CLI and panel host-command fixtures: parsers, the save-operation
        # gate, the pre-restore snapshot safety path, and the cloud sync
        # dry-run preview (real rclone against a local-backend scratch
        # remote). No Steam and no real cloud remote.
        cliFixtures = pkgs.stdenv.mkDerivation {
          pname = "ember-test-cli-fixtures";
          version = "0.10.0";
          src = ./.;
          nativeBuildInputs = [
            pkgs.lua
            pkgs.coreutils
            pkgs.gnugrep
            pkgs.gnused
            pkgs.findutils
            pkgs.rclone
            pkgs.util-linux
          ];
          buildPhase = ''
            runHook preBuild
            EMBER_CLI_LIBRARY_ONLY=1 lua tools/test_ui.lua packages/cli/ember.lua
            sb=$(mktemp -d)
            env -u EMBER_CLOUD -u EMBER_CLOUD_REMOTE -u EMBER_CLOUD_FOLDER \
              HOME="$sb" XDG_CONFIG_HOME="$sb/config" EMBER_CLI_LIBRARY_ONLY=1 \
              lua tools/test_panel.lua packages/cli/ember.lua
            rm -rf "$sb"
            TMPDIR=$(mktemp -d) sh tools/test_save_restore.sh
            TMPDIR=$(mktemp -d) sh tools/test_cloud_dryrun.sh
            TMPDIR=$(mktemp -d) sh tools/test_sync_lock.sh
            TMPDIR=$(mktemp -d) sh tools/test_cloud_confirm.sh
            TMPDIR=$(mktemp -d) sh tools/test_cloud_conflicts.sh
            TMPDIR=$(mktemp -d) sh tools/test_cloud_planfail.sh
            runHook postBuild
          '';
          installPhase = "mkdir -p $out && touch $out/passed";
        };
        # The NixOS-generated automatic cloud-push unit: --yes belongs to the
        # explicitly enabled timer only (it has no terminal to confirm at),
        # and nothing is installed unless cloudSync is turned on. Two full
        # module evaluations, asserted on the rendered unit text.
        # The NixOS-generated automatic cloud-push unit: --yes belongs to the
        # explicitly enabled timer only (it has no terminal to confirm at),
        # and nothing is installed unless cloudSync is turned on. Two full
        # module evaluations, asserted on the rendered unit text.
        nixosCloudSyncUnit =
          let
            systemName = "x86_64-linux";
            # The supported evaluation entry point: importing the nixpkgs
            # source's nixos directory evaluates a full module set.
            evalNixos = import (nixpkgs + "/nixos");
            mkCfg = cloudSync: (evalNixos {
              system = systemName;
              configuration = {
                imports = [
                  self.nixosModules.default
                  {
                    programs.ember.enable = true;
                    programs.ember.cloudSync = cloudSync;
                    programs.steam.enable = true;
                    system.stateVersion = "24.05";
                  }
                ];
              };
            }).config;
            enabledCfg = mkCfg true;
            disabledCfg = mkCfg false;
            execStart = enabledCfg.systemd.user.services."ember-cloud-push".serviceConfig.ExecStart;
            timerOnEnabled =
              if enabledCfg.systemd.user.timers ? "ember-cloud-push" then "yes" else "no";
            serviceOffDisabled =
              if disabledCfg.systemd.user.services ? "ember-cloud-push" then "no" else "yes";
            timerOffDisabled =
              if disabledCfg.systemd.user.timers ? "ember-cloud-push" then "no" else "yes";
          in
          pkgs.stdenv.mkDerivation {
            pname = "ember-test-nixos-cloud-unit";
            version = "0.10.0";
            src = ./.;
            buildPhase = ''
              runHook preBuild
              printf '%s' '${execStart}' > execstart.txt
              grep -q 'cloud push --yes$' execstart.txt
              [ '${timerOnEnabled}' = yes ]
              [ '${serviceOffDisabled}' = yes ]
              [ '${timerOffDisabled}' = yes ]
              runHook postBuild
            '';
            installPhase = "mkdir -p $out && touch $out/passed";
          };
        cloudstorePut = pkgs.stdenv.mkDerivation {
          pname = "ember-test-cloudstore-put";
          version = "0.10.0";
          src = ember-core;
          nativeBuildInputs = [
            pkgs.gnumake
            pkgs.gcc
          ];
          buildPhase = "make test-cloudstore-put";
          installPhase = "mkdir -p $out && touch $out/passed";
        };
        # The stplug-in import domain is gated here by the core's fakeappid
        # wiring test (standalone: no openssl/curl/zlib headers, so it builds
        # with just gcc+gnumake). The behavioral presence test runs in the core
        # suite and CI. There is no standalone `test-stplugin` target.
        stplugin = pkgs.stdenv.mkDerivation {
          pname = "ember-test-stplugin";
          version = "0.10.0";
          src = ember-core;
          nativeBuildInputs = [
            pkgs.gnumake
            pkgs.gcc
          ];
          buildPhase = "make test-fakeappid-wiring";
          installPhase = "mkdir -p $out && touch $out/passed";
        };
      });
    };
}