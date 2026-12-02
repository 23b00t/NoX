# dom0 base (moved unchanged from nixos-config machines/common-configuration.nix,
# NoX modules step 1): boot/kernel/VFIO from the registry's host profile,
# pkgs with the wprs overlay, desktop session (sddm, portals,
# pipewire), the VM bridges, microvm.vms from the registry and
# vmDefinitions, nix settings. The user's part (account, locale, keyboards,
# shell and tools, hardware profile) stays in the user's config.
{
  lib,
  config,
  inputs,
  vmRegistry,
  vmDefinitions,
  ...
}:
let
  system = "x86_64-linux";
  pkgs = import inputs.nixpkgs {
    inherit system;
    # Unfree only by name (dom0/unfree.nix), never allowUnfree
    config.allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) config.nox.unfree;
    overlays = [
      (_final: prev: {
        inherit (prev.lixPackageSets.latest)
          nixpkgs-review
          nix-eval-jobs
          nix-fast-build
          colmena
          ;
      })
      # wprs from our fork (flake input `wprs`), the same for dom0 and the VMs
      (import ../modules/wprs-overlay.nix { inherit inputs; })
    ];
  };
  maxVMs = 50;
  vfioPciIds = vmRegistry.hardware.pci.vfioIds or [ ];
  hostProfile = vmRegistry.hostProfile or { };
  cpuVendor = hostProfile.cpuVendor or "intel";
  dGpuVendor = hostProfile.dGpuVendor or null;
  blockedHostDrivers = hostProfile.blockedHostDrivers or { };

  iommuKernelParam =
    if cpuVendor == "intel" then
      "intel_iommu=on"
    else if cpuVendor == "amd" then
      "amd_iommu=on"
    else
      null;

  gpuBlacklistModules =
    if dGpuVendor == "nvidia" then
      [
        "nouveau"
        "nvidia"
        "nvidia_drm"
        "nvidia_modeset"
        "i2c_nvidia_gpu"
      ]
    else if dGpuVendor == "amd" then
      [ "amdgpu" ]
    else
      [ ];

  # Only with vfio ids (KVM). On Xen the dGPU goes to pciback when its VM
  # starts and only needs the blacklist below
  vfioPreSoftdeps =
    if vfioPciIds == [ ] then
      [ ]
    else if dGpuVendor == "nvidia" then
      [
        "softdep nvidia pre: vfio-pci"
        "softdep drm pre: vfio-pci"
        "softdep nouveau pre: vfio-pci"
      ]
    else if dGpuVendor == "amd" then
      [
        "softdep amdgpu pre: vfio-pci"
        "softdep drm pre: vfio-pci"
      ]
    else
      [ ];

  hostBlockedNicDrivers = blockedHostDrivers.nic or [ ];
  hostBlockedWifiDrivers = blockedHostDrivers.wifi or [ ];
  hostBlacklistedKernelModules =
    gpuBlacklistModules ++ hostBlockedNicDrivers ++ hostBlockedWifiDrivers;
in
{
  boot = {
    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
      # No boot menu: the default entry boots at once; hold Space right after
      # the firmware logo to get the menu
      timeout = lib.mkDefault 0;
    };
    plymouth.enable = true;
    initrd = {
      kernelModules = lib.mkAfter (
        [
          "nvme"
          "sd_mod"
          "dm-crypt"
          "dm-mod"
        ]
        ++ lib.optionals (vfioPciIds != [ ]) [
          "vfio_pci"
          "vfio"
          "vfio_iommu_type1"
        ]
      );
      services.lvm.enable = true;
    };
    # Mainline kernel, no zen: dom0 gains little from its patches under Xen
    # (2026-10-14); 6.18 LTS could not drive an internal panel plus two
    # monitors, latest could (2026-10-15)
    kernelPackages = pkgs.linuxPackages_latest;

    kernelParams =
      (lib.optionals (iommuKernelParam != null) [ iommuKernelParam ])
      ++ (lib.optionals (vfioPciIds != [ ]) [
        "iommu=pt"
        "vfio-pci.ids=${lib.concatStringsSep "," vfioPciIds}"
        "vfio-pci.disable_idle_d3=1"
      ]);

    extraModprobeConfig = lib.optionalString (vfioPciIds != [ ] || vfioPreSoftdeps != [ ]) ''
      ${lib.optionalString (vfioPciIds != [ ]) "options vfio-pci disable_idle_d3=1"}
      ${lib.optionalString (vfioPciIds != [ ] && vfioPreSoftdeps != [ ]) "\n"}
      ${lib.concatStringsSep "\n" vfioPreSoftdeps}
    '';

    blacklistedKernelModules = hostBlacklistedKernelModules;

    kernel.sysctl = {
      # All VM disks go through dom0's page cache: with the default ratios a
      # big write fills it and a sync stalls everything on the same disk
      # (2026-10-30: dom0 hung up to 15 s, now up to 9.5 s)
      "vm.dirty_bytes" = 536870912; # 512 MB
      "vm.dirty_background_bytes" = 134217728; # 128 MB

      # see: https://github.com/wayland-transpositor/wprs?tab=readme-ov-file#system-tuning
      # and: https://wiki.archlinux.org/title/Sysctl#Increase_the_memory_dedicated_to_the_network_interfaces
      # Increase maximum and default socket buffer sizes for better network throughput
      "net.core.rmem_max" = 33554432; # Max receive buffer: 32 MB
      "net.core.wmem_max" = 33554432; # Max send buffer: 32 MB
      "net.core.rmem_default" = 2097152; # Default receive buffer: 2 MB
      "net.core.wmem_default" = 2097152; # Default send buffer: 2 MB
      "net.core.optmem_max" = 65536; # Max ancillary buffer: 64 KB

      # UDP minimum buffer sizes for receive and send
      "net.ipv4.udp_rmem_min" = 16384; # Min UDP receive buffer: 16 KB
      "net.ipv4.udp_wmem_min" = 16384; # Min UDP send buffer: 16 KB
    };
  };

  # dom0 has fixed RAM (the balancer never touches it) and no swap partition:
  # zram takes the rare peaks (evaluations, many VMs starting) instead of the
  # OOM killer, and lets dom0 shrink later. Size from the boot RAM
  zramSwap = {
    enable = lib.mkDefault true;
    memoryPercent = lib.mkDefault 50;
  };

  nixpkgs.pkgs = pkgs;

  # Index, short alias and uplink of the registry (registry/rules.nix)
  assertions = import ../registry/rules.nix { inherit lib; } vmRegistry;

  imports = [
    inputs.microvm.nixosModules.host
    ./unfree.nix
    ./store-images.nix
    ./user.nix
    # Desktop (niri, waybar, …) without home-manager
    ../desktop
    # nox.dev (debugging aids; the desktop reads nox.dev.timing). Also
    # imported by xen-dom0.nix, the module system loads it once
    ../development
    # ../modules/steam-vm-image.nix
    # inputs.flatpaks.nixosModules.default
    ../modules/dbus-proxy.nix
    # dom0 tools (nox run|start|…, nox backup, …), out of home-manager
    ./tools
  ];

  # For proper XDG desktop integration; the compositor's portal config
  # comes with its module (desktop/niri.nix)
  xdg.portal = lib.mkIf config.nox.desktop.enable {
    enable = true;
    extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
  };

  environment = {
    # Without the desktop (GUI domain, nox.desktop.enable) dom0 keeps only
    # what its shell, wprsc and the GUI domain's verbs need
    systemPackages =
      let
        desktop = config.nox.desktop.enable;
      in
      with pkgs;
      [
        wl-clipboard
        wprs

        libnotify # Desktop notification library
      ]
      ++ lib.optional desktop wl-clip-persist # Keep Wayland clipboard even after programs close (avoids crashes)
      ++ [
        xdg-utils # Collection of XDG desktop integration tools
        desktop-file-utils # for updating desktop database
      ]
      # sddm
      ++ lib.optional desktop sddm-astronaut
      ++ [
        # Hardware
        brightnessctl # screen brightness control
      ]
      # Audio
      ++ lib.optional desktop pavucontrol
      # playerctl
      ++ [ fzf ];

    variables = {
      NIXOS_OZONE_WL = "1";
    };
  };

  programs = {
    nix-ld.enable = true;
    dconf.enable = true;
    # No nano: vim is the editor in dom0 too ($EDITOR), like in the VMs
    nano.enable = false;
    vim = {
      enable = true;
      defaultEditor = true;
    };
    ssh.startAgent = true;
  };

  # For polkit authentication
  security = {
    polkit.enable = true;
    pam.services.swaylock = { };
    rtkit.enable = true;
  };

  systemd = {
    user.services.polkit-gnome-authentication-agent-1 = lib.mkIf config.nox.desktop.enable {
      description = "polkit-gnome-authentication-agent-1";
      wantedBy = [ "graphical-session.target" ];
      wants = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1";
        Restart = "on-failure";
        RestartSec = 1;
        TimeoutStopSec = 10;
      };
    };

    # Host provides the internal L2 fabric; sys-net provides routing/NAT.
    network = {
      enable = true;
      netdevs = {
        "20-vm-internal" = {
          netdevConfig = {
            Name = "vm-internal";
            Kind = "bridge";
          };
        };
      };

      networks =
        (builtins.listToAttrs (
          map (index: {
            name = "30-vm${toString index}";
            value = {
              matchConfig.Name = "vm${toString index}";
              networkConfig = {
                Bridge = "vm-internal";
                ConfigureWithoutCarrier = true;
              };
              linkConfig.RequiredForOnline = "no";
            };
          }) (lib.genList (i: i + 1) maxVMs)
        ))
        // {
          "31-vm-router" = {
            matchConfig.Name = "vm-router";
            networkConfig = {
              Bridge = "vm-internal";
              ConfigureWithoutCarrier = true;
            };
            linkConfig.RequiredForOnline = "no";
          };

          "32-vm-internal" = {
            matchConfig.Name = "vm-internal";
            address = [ "10.0.0.254/24" ];
            routes = [
              {
                Destination = "0.0.0.0/0";
                Gateway = "10.0.0.253";
              }
            ];
            networkConfig.ConfigureWithoutCarrier = true;
            linkConfig.RequiredForOnline = "no";
          };

          "38-vnet-libvirt-ignore" = {
            matchConfig.Name = "vnet*";
            linkConfig.Unmanaged = "yes";
          };
        };
    };

    services.systemd-networkd-wait-online.enable = lib.mkForce false;
  };

  services = {
    # Text to speech (graphical-desktop.nix turns it on by default): a
    # socket-activated user daemon with python, espeak and mbrola that
    # nothing in dom0 uses
    speechd.enable = false;

    # dom0 has no cpufreq under Xen (the hypervisor sets the clock): no
    # power-profiles-daemon/governor. Without ppd, nixos-hardware's
    # common-pc-laptop turns on TLP, which would touch runtime PM/ASPM of
    # devices, also passed-through ones (2026-10-14)
    tlp.enable = false;

    # gnome-keyring (programs.niri enables it for the Secret portal) brings
    # a gcr SSH agent that would take over SSH_AUTH_SOCK from
    # programs.ssh.startAgent (above)
    gnome.gcr-ssh-agent.enable = false;

    dbus.enable = true;
    upower.enable = true;
    libinput.enable = true;

    displayManager.sddm = lib.mkIf config.nox.desktop.enable {
      enable = true;
      theme = "sddm-astronaut-theme";
      wayland = {
        enable = true;
      };
      extraPackages = with pkgs.kdePackages; [
        qtsvg
        qtmultimedia
        qtvirtualkeyboard
      ];
      settings = {
        Theme = {
          # nox.theme.cursor (desktop/gtk-qt.nix installs the package)
          CursorTheme = config.nox.desktop.theme.cursor.name;
          CursorSize = toString config.nox.desktop.theme.cursor.size;
        };
        Wayland = {
          EnableHiDPI = true;
        };
      };
    };

    # Sound
    pulseaudio.enable = false;
    pipewire = {
      enable = true;
      alsa = {
        enable = true;
        support32Bit = true;
      };
      pulse.enable = true;
      wireplumber.enable = true;
      # If you want to use JACK applications, uncomment this
      # jack.enable = true;
      # No network audio: the VMs' pipewire tunnels to pulse servers of
      # their own over the vchan relay (dom0/vm-audio.nix: playback only,
      # microphone only while `nox mic on`)
    };
  };

  # MicroVM Configuration
  microvm.host.enable = true;

  microvm.vms =
    let
      autostartFor = name: (vmRegistry.byName.${name}.autostart or false);
      selectedVms = vmRegistry.vms;
      # Group store images from the evaluated VMs below (registry `storeGroup`)
      storeGroups = import ../vms/store-groups.nix {
        inherit lib vmRegistry;
        inherit (inputs.microvm.lib) buildStoreDisk;
        vmSystems = builtins.mapAttrs (_: vm: vm.config) config.microvm.vms;
      };
    in
    builtins.listToAttrs (
      map (vm: {
        inherit (vm) name;
        value = {
          pkgs = null;
          config = {
            imports = [
              vmDefinitions.${vm.name}.module
              (storeGroups.moduleFor vm.name)
              # Boot from a copy outside the store (dom0/store-images.nix)
              (storeGroups.imageFileModuleFor config.nox.storeImages.asFiles vm.name)
            ];
          };
          specialArgs = {
            inherit inputs vmRegistry;
          }
          // (vmDefinitions.${vm.name}.specialArgs or { });
          autostart = autostartFor vm.name;
          restartIfChanged = false;
        };
      }) selectedVms
    );

  # use cache
  nix = {
    package = pkgs.lixPackageSets.latest.lix;
    settings = {
      auto-optimise-store = true;
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      # Hydra only: Cachix paths come through the builder, signed with its
      # key (builder-trust.md 3.3); the builders keep the Cachix caches
      substituters = [ "https://cache.nixos.org" ];
      trusted-public-keys = [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      ];
    };
  };

  fonts.packages = with pkgs; [
    nerd-fonts.fira-code
    (import ../desktop/symbols-font.nix { inherit pkgs; })
    noto-fonts-color-emoji
  ];

  # No DHCP in dom0: every network card belongs to sys-net; without this
  # (NetworkManager used to turn it off) dhcpcd would configure any
  # interface that shows up, e.g. a USB or Thunderbolt NIC
  networking.useDHCP = false;

  # dom0 runs no 32-bit programs (games and Windows run in VMs);
  # nixos-hardware's common/gpu profiles turn the 32-bit drivers on
  hardware.graphics.enable32Bit = false;
}
