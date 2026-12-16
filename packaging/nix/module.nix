# SPDX-License-Identifier: MIT
# NixOS module: services.tb323fu -- the platform files, helper, settings app and
# GNOME extension of this repository. Built and installed on the device with
# rootfs/nixos (NixOS unstable, aarch64, 2026-10).
# Usage in a flake: modules = [ tb323fu-linux.nixosModules.default { services.tb323fu.enable = true; } ];
self:
{ config, lib, pkgs, ... }:
let
  cfg = config.services.tb323fu;
  sys = pkgs.stdenv.hostPlatform.system;
  pk = self.packages.${sys};
  platform = pk.tb323fu-platform;
  helper = pk.tb323fu-helper;
  settings = pk.tb323fu-settings;
  extension = pk.tb323fu-helper-gnome;
  # tools the platform scripts and the helper call through PATH
  toolPath = with pkgs; [ coreutils gnugrep gnused gawk findutils util-linux procps kmod bluez alsa-utils systemd gzip busybox libgpiod ];
  # the [Install] sections of packaged units are ignored by NixOS: the same targets here
  platformUnits = {
    tb323fu-gen-ids = "sysinit.target";
    tb323fu-dsp = "sysinit.target";
    tb323fu-audio = "sound.target";
    tb323fu-btaddr = "bluetooth.target";
    tb323fu-usb-port = "multi-user.target";
    tb323fu-emergency-key = "multi-user.target";
    tb323fu-kernel-confirm = "multi-user.target";
  };
  ucm2 = pkgs.symlinkJoin {
    name = "alsa-ucm2-tb323fu";
    paths = [ "${pkgs.alsa-ucm-conf}/share/alsa/ucm2" "${platform}/share/alsa/ucm2" ];
  };
  # built with the host's nixpkgs: PipeWire is linked against it
  libcamera = pkgs.callPackage ./libcamera.nix { };
  pipewire = pkgs.callPackage ./pipewire-libcamera.nix { inherit libcamera; };
  # libcamera tuning: the files for the patched libcamera have algorithms that any
  # other one refuses. The exposure time stays at a multiple of the flicker period.
  cameraTuning = "${platform}/share/libcamera/ipa";
  serviceTuning =
    if !cfg.camera.libcamera then cameraTuning
    else if cfg.camera.mainsFrequency == 60 then "${platform}/share/libcamera/ipa-patched"
    else pkgs.runCommand "tb323fu-libcamera-tuning" { } ''
      cp -r --no-preserve=mode ${platform}/share/libcamera/ipa-patched $out
      sed -i 's/flickerPeriod: 8333/flickerPeriod: 10000/' $out/softisp/*.yaml
    '';
  initialHelperToml = pkgs.writeText "helper.toml" ''
    [android]
    require_auth = ${lib.boolToString cfg.android.requireAuth}
  '';
in {
  options.services.tb323fu = {
    enable = lib.mkEnableOption "Lenovo Legion Tab Gen 5 (TB323FU) platform files and helper";
    helper.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Run tb323fu-helperd (charge limit, refresh, torch, LED ring, GPU, ...) and install tb323fu-ctl.";
    };
    settingsApp.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Install the GTK4/libadwaita settings app.";
    };
    mesa.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Use the project's Mesa build (Turnip and rusticl for the Adreno 840) for Vulkan and
        OpenCL in every session. GL keeps using the distribution's Mesa. The helper's Mesa
        channel does not apply on NixOS: the version is the one this flake pins.
      '';
    };
    gnome.enable = lib.mkOption {
      type = lib.types.bool;
      default = config.services.desktopManager.gnome.enable or false;
      defaultText = lib.literalExpression "config.services.desktopManager.gnome.enable";
      description = "Install the GNOME Shell quick-settings extension (enable it per user) and keep GNOME on integer scales.";
    };
    sensors.dataDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = lib.literalExpression "./sensors/kaanapali/Lenovo/TB323FU";
      description = ''
        The sensor hub's files for hexagonrpcd (dsp/, sensors/, socinfo/ -- built
        from the device's own dsp and persist partitions, never distributed). When
        set, hexagonrpcd serves them on the ADSP's secure fastrpc node and
        iio-sensor-proxy (libssc backend) provides rotation and light.
      '';
    };
    android.requireAuth = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Initial value of android.require_auth in /etc/tb323fu/helper.toml
        (written only when the file does not exist; the helper owns the file).
      '';
    };
    zram.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Compressed swap in RAM through NixOS's zramSwap (zstd, priority 100) with
        vm.swappiness=100 and vm.page-cluster=0, as the platform's
        tb323fu-zram.service does on other distributions.
      '';
    };
    zram.memoryPercent = lib.mkOption {
      type = lib.types.ints.between 1 400;
      default = 100;
      description = "Uncompressed size of the zram swap, in percent of the RAM.";
    };
    camera.libcamera = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Build PipeWire and WirePlumber against libcamera with the patches of
        userspace/libcamera: exposure that settles within half a second, rear
        autofocus, and a rear lens that is powered only while the camera streams.
        Programs that link libcamera themselves (GStreamer's libcamerasrc) keep
        nixpkgs' libcamera. false leaves all of them as nixpkgs has them.
      '';
    };
    camera.mainsFrequency = lib.mkOption {
      type = lib.types.enum [ 50 60 ];
      default = 60;
      description = ''
        Mains frequency of the lighting. With camera.libcamera the exposure time
        stays at a multiple of the flicker period (8.33 ms at 60 Hz, 10 ms at
        50 Hz) once it reaches one, which keeps bands out of the picture.
      '';
    };
    androidBootSha256 = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "SHA-256 of the Android boot image kept in boot_b; arms the emergency key (volume up+down 10 s).";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      # layer 1: udev rules, systemd units, audio, sensors, emergency key
      services.udev.packages = [ platform ];
      # udev RUN+= helpers (usb-port, audio-defaults) get udev's PATH
      services.udev.path = toolPath ++ [ platform ];
      systemd.packages = [ platform ];
      # systemd-sleep runs hooks only from /etc/systemd/system-sleep here
      environment.etc."systemd/system-sleep/tb323fu-sensors".source =
        "${platform}/lib/systemd/system-sleep/tb323fu-sensors";
      environment.systemPackages = [ platform pkgs.ladspaPlugins ];
      # the firmware leaves the SoC watchdog running; the initramfs feeds it until
      # the hand-over, from then on systemd does (tb323fu-watchdog.conf elsewhere)
      systemd.settings.Manager.RuntimeWatchdogSec = lib.mkDefault "30s";
      # The platform units name /run/current-system/firmware (platform.nix
      # rewrites /lib/firmware; NixOS links hardware.firmware there itself).
      # Uncompressed: tb323fu-dsp tests for adsp.mbn, remoteproc loads .bNN parts.
      hardware.firmwareCompression = lib.mkDefault "none";
      # the speaker protection filter-chain uses the swh LADSPA compressor (sc4);
      # without it the mandatory filter-chain module fails and PipeWire does not start
      # (the pipewire module puts it on the services' LADSPA_PATH)
      services.pipewire.extraLadspaPackages = [ pkgs.ladspaPlugins ];
      hardware.wirelessRegulatoryDatabase = true;
      systemd.services = lib.mapAttrs (_: target: {
        wantedBy = [ target ];
        path = toolPath ++ [ platform ];
      }) platformUnits;
      systemd.user.services.tb323fu-speaker-gain = {
        wantedBy = [ "pipewire.service" ];
        path = toolPath ++ [ pkgs.pipewire ];   # pw-cli, pw-metadata
      };
      # configuration is mutable (the helper writes it): copy the defaults once
      systemd.tmpfiles.rules = [
        "d /etc/tb323fu 0755 root root -"
        "C /etc/tb323fu/audio.conf - - - - ${platform}/share/tb323fu/etc/tb323fu/audio.conf"
        "C /etc/tb323fu/emergency-key.conf - - - - ${platform}/share/tb323fu/etc/tb323fu/emergency-key.conf"
      ] ++ lib.optional (cfg.androidBootSha256 != null)
        "f /etc/tb323fu/android-boot.sha256 0644 root root - ${cfg.androidBootSha256}";
      # audio: UCM next to alsa-ucm-conf, PipeWire/WirePlumber speaker protection
      environment.variables.ALSA_CONFIG_UCM2 = "${ucm2}";
      systemd.user.services.pipewire.environment.ALSA_CONFIG_UCM2 = "${ucm2}";
      systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = "${ucm2}";
      services.pipewire.configPackages = [ platform ];
      services.pipewire.wireplumber.configPackages = [ platform ];
      # camera tuning: for programs of the session, and for the user services
      # that run libcamera for PipeWire clients (they do not read environment.variables)
      environment.variables.LIBCAMERA_IPA_CONFIG_PATH = "${cameraTuning}";
      systemd.user.services.pipewire.environment.LIBCAMERA_IPA_CONFIG_PATH = "${serviceTuning}";
      systemd.user.services.wireplumber.environment.LIBCAMERA_IPA_CONFIG_PATH = "${serviceTuning}";
    }
    (lib.mkIf cfg.camera.libcamera {
      services.pipewire.package = lib.mkDefault pipewire;
      services.pipewire.wireplumber.package = lib.mkDefault (pkgs.wireplumber.override { inherit pipewire; });
    })
    (lib.mkIf cfg.zram.enable {
      zramSwap = {
        enable = true;
        algorithm = lib.mkDefault "zstd";
        memoryPercent = lib.mkDefault cfg.zram.memoryPercent;
        priority = lib.mkDefault 100;
      };
      boot.kernel.sysctl = {
        "vm.swappiness" = lib.mkDefault 100;
        "vm.page-cluster" = lib.mkDefault 0;
      };
    })
    (lib.mkIf (cfg.sensors.dataDir != null) {
      # hexagonrpcd (nixpkgs: hexagonrpc) answers the sensor hub's file requests;
      # the device's own files, on the ADSP's only (secure) fastrpc node
      users.users.fastrpc = { isSystemUser = true; group = "fastrpc"; description = "FastRPC (Hexagon DSP sensors)"; };
      users.groups.fastrpc = { };
      services.udev.extraRules = ''
        SUBSYSTEM=="misc", KERNEL=="fastrpc-*", OWNER="fastrpc", GROUP="fastrpc", MODE="0660"
      '';
      systemd.services.hexagonrpcd = {
        description = "Hexagon DSP sensors daemon";
        after = [ "tb323fu-dsp.service" ];
        wants = [ "tb323fu-dsp.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = "${pkgs.hexagonrpc}/bin/hexagonrpcd -f /dev/fastrpc-adsp-secure -d adsp -s -R ${cfg.sensors.dataDir}";
          User = "fastrpc";
          Group = "fastrpc";
          # started right after the ADSP comes up, it can find the sensor PD not
          # ready yet and exit 0; then no sensors appear until it is started again
          Restart = "always";
          RestartSec = 5;
        };
      };
      # iio-sensor-proxy with its libssc backend (81-tb323fu-sensors.rules starts it)
      hardware.sensor.iio.enable = true;
      # the sleep hook restarts the proxy while clients stay connected: they claim again at once
      hardware.sensor.iio.package = lib.mkDefault (pkgs.iio-sensor-proxy.overrideAttrs (o: {
        patches = (o.patches or [ ]) ++ [
          "${self}/rootfs/patches/iio-sensor-proxy/0001-start-sensors-claimed-before-they-were-opened.patch"
        ];
      }));
      systemd.services.iio-sensor-proxy.serviceConfig.TimeoutStopSec = 3;
    })
    (lib.mkIf cfg.helper.enable {
      environment.systemPackages = [ helper ];
      systemd.packages = [ helper ];
      services.dbus.packages = [ helper ];
      security.polkit.enable = true;
      # kernel updates: the daemon starts this download unit (DynamicUser, network)
      systemd.services.tb323fu-kernel-fetch.path = [ pkgs.curl pkgs.coreutils pkgs.gnused ];
      systemd.services.tb323fu-helperd = {
        wantedBy = [ "multi-user.target" ];
        path = toolPath ++ [ platform ];
        # restart after systemd has the new unit, not stop before: in between, a D-Bus
        # call (GNOME extension, settings app) would start the old version again
        stopIfChanged = false;
      };
      systemd.tmpfiles.rules = [ "C /etc/tb323fu/helper.toml - - - - ${initialHelperToml}" ];
    })
    (lib.mkIf cfg.settingsApp.enable { environment.systemPackages = [ settings ]; })
    (lib.mkIf cfg.mesa.enable {
      environment.sessionVariables = {
        VK_DRIVER_FILES = "${pk.tb323fu-mesa}/share/vulkan/icd.d/freedreno_icd.aarch64.json";
        VK_ICD_FILENAMES = "${pk.tb323fu-mesa}/share/vulkan/icd.d/freedreno_icd.aarch64.json";
        OCL_ICD_VENDORS = "${pk.tb323fu-mesa}/etc/OpenCL/vendors";
        RUSTICL_ENABLE = "freedreno";
      };
    })
    (lib.mkIf cfg.gnome.enable {
      environment.systemPackages = [ extension ];
      # userspace/desktop/gnome/90_tb323fu-integer-scale.gschema.override
      services.desktopManager.gnome.extraGSettingsOverrides = ''
        [org.gnome.mutter]
        experimental-features=['xwayland-native-scaling']
      '';
    })
  ]);
}
