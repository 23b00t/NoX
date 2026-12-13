# Builder VM (v2.4): evaluates and builds the host systems (incl. all MicroVMs
# and store group images) from the GitHub repo and signs the closures with its
# own key. dom0 pulls the result with `dom0-update` (modules/dom0-update.nix);
# the builder never pushes into dom0.
{
  lib,
  pkgs,
  config,
  vmRegistry,
  ...
}:
let
  stateDir = "/var/lib/builder";
  inherit (config.nox.builder) repoUrl source;
  local = source == "local";
  # The builder's registry entry (memory, memoryMax) as this machine sees it
  # (byName is the machine-independent view)
  reg = lib.findFirst (vm: vm.name == "builder") vmRegistry.byName.builder vmRegistry.vms;

  # The builders' keys for flake.lock bumps (builder-build --bump), one line
  # per machine; without the file no bump commit is built
  bumpSigners = vmRegistry.builderKeys + "/bump-signers";
  hasBumpSigners = builtins.pathExists bumpSigners;
  # The keys the new revisions of the config's own inputs must be signed
  # with on a bump, principal = flake input name; inputs it doesn't list
  # (nixpkgs …) are not checked, without the file none is
  inputSigners = vmRegistry.builderKeys + "/input-signers";
  hasInputSigners = builtins.pathExists inputSigners;

  # builder-build [--bump] <machine> [branch]: fetch, build, sign; prints the
  # toplevel. --bump first updates the flake inputs and pushes flake.lock as
  # a signed commit "update" of its own (nox update).
  # builder-build --iso <branch>: builds the config's installer-iso and
  # prints its store path, without GC root or signature: dom0-update
  # --iso <vm> streams it from here to the VM and then deletes it
  builderBuild = pkgs.writeShellScriptBin "builder-build" ''
    set -euo pipefail
    # Hand the blocks of the build directories and collected paths back to
    # dom0 (the boot's timer runs before the build). In the background, the
    # build's result doesn't wait for it; the store's content stays
    trap '/run/wrappers/bin/sudo -n ${config.systemd.package}/bin/systemctl start --no-block fstrim.service >/dev/null 2>&1 || true' EXIT
    bump=0
    # --bundle: the config comes on stdin as a git bundle (nox.builder.source
    # = "local": dom0-update fetches it from the config VM), not from repoUrl
    bundle=0
    # --max-jobs/--cores: for this build only, instead of nix.settings
    # (dom0-update --max-jobs/--cores, services.dom0-update.maxJobs/cores)
    jobs=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --bump) bump=1; shift ;;
        --bundle) bundle=1; shift ;;
        --max-jobs)
          [[ ''${2:-} =~ ^[1-9][0-9]{0,2}$ ]] || { echo "builder-build: --max-jobs needs a number 1-999" >&2; exit 2; }
          jobs+=(--max-jobs "$2"); shift 2 ;;
        --cores)
          [[ ''${2:-} =~ ^[0-9]{1,3}$ ]] || { echo "builder-build: --cores needs a number 0-999" >&2; exit 2; }
          jobs+=(--cores "$2"); shift 2 ;;
        *) break ;;
      esac
    done
    machine="''${1:?usage: builder-build [--bump] [--bundle] [--max-jobs <n>] [--cores <n>] <machine> [branch] | --iso <branch>}"
    branch="''${2:-$machine}"
    # The toplevel (system) and the store images as files (images/), one
    # build: dom0/store-images.nix
    attr="nixosConfigurations.$machine.config.system.build.builderOutputs"
    # The out-link is the GC root of the last build per machine
    link=(--out-link "${stateDir}/systems/$machine")
    if [ "$machine" = --iso ]; then
      branch="''${2:?usage: builder-build --iso <branch>}"
      machine=installer-iso
      attr=installer-iso
      link=(--no-link)
      bump=0
    fi
    repo="${stateDir}/repo"
    key="${stateDir}/signing-key"
    bumpkey="${stateDir}/bump-key"
    imagekey="${stateDir}/image-key"

    [ -r "$key" ] || { echo "builder-build: signing key $key missing" >&2; exit 1; }
    [ "$machine" = installer-iso ] || [ -r "$imagekey" ] ||
      { echo "builder-build: image key $imagekey missing" >&2; exit 1; }
    if [ "$bump" = 1 ]; then
      [ -r "$bumpkey" ] || { echo "builder-build: bump key $bumpkey missing" >&2; exit 1; }
      ${lib.optionalString (!hasBumpSigners) ''
        echo "builder-build: vms/builder/bump-signers is missing, a bump commit would not be built (README \"Builder\")" >&2
        exit 1
      ''}
      ${lib.optionalString (!hasInputSigners) ''
        echo "builder-build: warning: vms/builder/input-signers is missing, the new revisions of the inputs are not checked (README \"A config\")" >&2
      ''}
    fi

    # SSH URLs (a private config): the builder's own read-only deploy key
    # and GitHub's pinned host key (programs.ssh.knownHosts below), no agent.
    # The push of a bump goes with the bump key (write access)
    git_ssh() {
      echo "${pkgs.openssh}/bin/ssh -i $1 -o IdentitiesOnly=yes -o IdentityAgent=none -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/dev/null"
    }
    GIT_SSH_COMMAND="$(git_ssh ${stateDir}/deploy-key)"
    export GIT_SSH_COMMAND

    if [ "$bundle" = 1 ]; then
      # A bundle (any content) on stdin: git checks its format, the signature
      # check below decides whether it gets built
      [ -d "$repo/.git" ] || ${pkgs.git}/bin/git init --quiet "$repo" >&2
      cat >"${stateDir}/incoming.bundle"
      ${pkgs.git}/bin/git -C "$repo" bundle verify --quiet "${stateDir}/incoming.bundle" >&2
      ${pkgs.git}/bin/git -C "$repo" fetch --quiet "${stateDir}/incoming.bundle" "refs/heads/$branch" >&2
    else
      ${
        if local then
          ''
            echo "builder-build: nox.builder.source = \"local\": the config comes from dom0 (--bundle)" >&2
            exit 1
          ''
        else
          ''
            if [ ! -d "$repo/.git" ]; then
              ${pkgs.git}/bin/git clone --quiet ${lib.escapeShellArg repoUrl} "$repo" >&2
            fi
            # A changed repoUrl (e.g. https -> ssh when the config went private)
            # applies to the existing checkout too
            ${pkgs.git}/bin/git -C "$repo" remote set-url origin ${lib.escapeShellArg repoUrl}
            ${pkgs.git}/bin/git -C "$repo" fetch --quiet origin "$branch" >&2
          ''
      }
    fi
    # --force: every run starts at exactly the fetched commit (the one the
    # signature check below covers); a flake.lock left in the working tree by
    # a killed bump would otherwise be built along (nix uses the working tree)
    ${pkgs.git}/bin/git -C "$repo" checkout --quiet --force --detach FETCH_HEAD >&2
    echo "builder-build: $machine from $branch @ $(${pkgs.git}/bin/git -C "$repo" rev-parse --short HEAD)" >&2

    # Only commits signed by an allowed key get built: a compromised GitHub
    # account or repo alone cannot push a system into dom0. Either signed by
    # the user (allowed-signers), or a builder's flake.lock bump
    # (bump-signers): one parent, nothing but flake.lock changed, on top of
    # a commit trusted the same way (bumps in a row end at a user's commit).
    # The builder is fully trusted anyway (it signs the closure), and the
    # inputs it locks come from the user's flake.nix
    signed_by() {
      ${pkgs.git}/bin/git -C "$repo" \
        -c gpg.ssh.program=${pkgs.openssh}/bin/ssh-keygen \
        -c gpg.ssh.allowedSignersFile="$2" \
        verify-commit "$1" 2>/dev/null
    }
    trusted() {
      local c=$1 _
      for _ in $(seq 50); do
        signed_by "$c" ${vmRegistry.builderKeys + "/allowed-signers"} && return 0
        ${
          if hasBumpSigners then
            ''
              signed_by "$c" ${bumpSigners} || return 1
              [ "$(${pkgs.git}/bin/git -C "$repo" rev-list --no-walk --parents "$c" | wc -w)" = 2 ] || return 1
              [ "$(${pkgs.git}/bin/git -C "$repo" diff --name-only "$c^" "$c")" = flake.lock ] || return 1
              echo "builder-build: $(${pkgs.git}/bin/git -C "$repo" rev-parse --short "$c") is a builder's flake.lock bump" >&2
              c="$c^"
            ''
          else
            "return 1"
        }
      done
      return 1
    }
    if ! trusted HEAD; then
      echo "builder-build: HEAD of $branch is not signed by a key in vms/builder/allowed-signers (nor a builder's flake.lock bump, bump-signers), not building" >&2
      exit 1
    fi

    # nox update: new inputs as a commit of their own, pushed before the
    # build so that GitHub has what dom0 runs; signed and pushed with the
    # bump key. Nothing new: build anyway
    ${lib.optionalString hasInputSigners ''
      # A changed input that input-signers lists must have its new rev signed
      # by a key listed for that very input: a commit pushed through a
      # compromised GitHub account doesn't get locked. Each input is checked
      # against only its own lines of the file, so a key listed for one
      # input doesn't vouch for another. The rev is fetched by its hash,
      # which git checks against the content, so the source doesn't matter
      input_signed() {
        local d rc=1
        d="$(mktemp -d)"
        ${pkgs.gawk}/bin/awk -v i="$1" '!/^[[:space:]]*(#|$)/ {
          n = split($1, p, ",")
          for (k = 1; k <= n; k++) if (p[k] == i) { sub(/^[[:space:]]*[^[:space:]]+/, i); print; next }
        }' ${inputSigners} >"$d/signers"
        if ${pkgs.git}/bin/git init --quiet --bare "$d/repo" &&
          ${pkgs.git}/bin/git -C "$d/repo" fetch --quiet --depth=1 "$2" "$3" >&2 &&
          ${pkgs.git}/bin/git -C "$d/repo" \
            -c gpg.ssh.program=${pkgs.openssh}/bin/ssh-keygen \
            -c gpg.ssh.allowedSignersFile="$d/signers" \
            verify-commit "$3" 2>/dev/null; then
          rc=0
        fi
        rm -rf "$d"
        return "$rc"
      }
      # Every input input-signers names, old and new lock compared: type,
      # owner, repo and rev of its node (root.inputs maps the name to it)
      check_inputs() {
        local old i o n t owner name rev bad=0 inputs
        # shellcheck disable=SC2016 # jq's variables
        local q='(.nodes.root.inputs[$i] // null) as $n
          | if $n == null then "missing"
            elif ($n | type) != "string" then "follows"
            else (.nodes[$n].locked // {}) | "\(.type // "-") \(.owner // "-") \(.repo // "-") \(.rev // "-")" end'
        old="$(${pkgs.git}/bin/git -C "$repo" show HEAD:flake.lock 2>/dev/null || echo '{}')"
        mapfile -t inputs < <(${pkgs.gawk}/bin/awk '!/^[[:space:]]*(#|$)/ { n = split($1, p, ","); for (k = 1; k <= n; k++) print p[k] }' ${inputSigners} | sort -u)
        for i in "''${inputs[@]}"; do
          n="$(${pkgs.jq}/bin/jq -r --arg i "$i" "$q" "$repo/flake.lock")" || n=
          case "$n" in
            "")
              echo "builder-build: cannot read \"$i\" from the new flake.lock, no bump" >&2
              bad=1; continue ;;
            missing)
              echo "builder-build: input-signers lists \"$i\", which is not an input of flake.nix, no bump" >&2
              bad=1; continue ;;
            follows)
              echo "builder-build: input \"$i\" follows another input, input-signers checks only inputs locked on their own, no bump" >&2
              bad=1; continue ;;
          esac
          o="$(${pkgs.jq}/bin/jq -r --arg i "$i" "$q" <<<"$old")"
          [ "$o" != "$n" ] || continue
          read -r t owner name rev <<<"$n"
          if [ "$t" != github ]; then
            echo "builder-build: input \"$i\" is of type $t, input-signers checks only github inputs, no bump" >&2
            bad=1
          elif ! [[ $rev =~ ^[0-9a-f]{40}$ ]] ||
            ! input_signed "$i" "https://github.com/$owner/$name" "$rev"; then
            echo "builder-build: $i $rev is not signed by a key for \"$i\" in vms/builder/input-signers, no bump" >&2
            bad=1
          else
            echo "builder-build: $i ''${rev:0:12} is signed by a key for \"$i\" (input-signers)" >&2
          fi
        done
        return "$bad"
      }
    ''}
    rm -f "${stateDir}/bump.bundle"
    if [ "$bump" = 1 ]; then
      (cd "$repo" && ${config.nix.package}/bin/nix flake update) >&2
      if ${pkgs.git}/bin/git -C "$repo" diff --quiet flake.lock; then
        echo "builder-build: inputs already up to date" >&2
      else
        ${lib.optionalString hasInputSigners ''
          if ! check_inputs; then
            # The rejected lock must not stay in the checkout: a later
            # build would take it (nix uses the working tree)
            ${pkgs.git}/bin/git -C "$repo" checkout --quiet HEAD -- flake.lock
            exit 1
          fi
        ''}
        ${pkgs.git}/bin/git -C "$repo" \
          -c user.name=builder-${vmRegistry.host or "vm"} \
          -c user.email=builder@nox \
          -c gpg.format=ssh \
          -c gpg.ssh.program=${pkgs.openssh}/bin/ssh-keygen \
          -c user.signingkey="$bumpkey" \
          commit --quiet -S -m update flake.lock >&2
        if [ "$bundle" = 1 ]; then
          # Back to the config VM through dom0 (dom0-update fetches it)
          ${pkgs.git}/bin/git -C "$repo" branch --quiet -f "$branch" HEAD
          ${pkgs.git}/bin/git -C "$repo" bundle create --quiet "${stateDir}/bump.bundle" "refs/heads/$branch" >&2
          echo "builder-build: flake.lock committed on $branch @ $(${pkgs.git}/bin/git -C "$repo" rev-parse --short HEAD), dom0 takes it to the config VM" >&2
        else
          if ! GIT_SSH_COMMAND="$(git_ssh "$bumpkey")" \
            ${pkgs.git}/bin/git -C "$repo" push --quiet origin "HEAD:refs/heads/$branch" >&2; then
            echo "builder-build: push to $branch failed (bump-key.pub a deploy key with write access at GitHub? SSH repoUrl? $branch moved meanwhile: run again)" >&2
            exit 1
          fi
          echo "builder-build: pushed flake.lock to $branch @ $(${pkgs.git}/bin/git -C "$repo" rev-parse --short HEAD)" >&2
        fi
        trusted HEAD || { echo "builder-build: the bump commit does not verify (bump-signers), not building" >&2; exit 1; }
      fi
    fi

    # The previous system of this machine stops being a GC root before the
    # build (dom0 keeps it as a generation): otherwise old and new closure
    # have to fit side by side, and the store overlay ran full
    # (2026-10-29). Nix collects its paths during the build only when space
    # runs low (min-free below); paths the new system shares stay
    if [ "$machine" != installer-iso ]; then
      rm -f "${stateDir}/systems/$machine"
    fi

    # Duration of each step on stderr and in the builder's journal
    # (journalctl -t builder-build), to measure the build time
    timing() {
      local now=$SECONDS
      echo "builder-build: timing $1 $((now - t0)) s" >&2
      ${pkgs.util-linux}/bin/logger -t builder-build "timing $machine $1 $((now - t0)) s" || true
      t0=$now
    }
    t0=$SECONDS
    t_start=$SECONDS

    # Evaluation first, in its own process: its heap is freed before the
    # build, and the eval time is measured on its own
    drv="$(${config.nix.package}/bin/nix eval --raw "$repo#$attr.drvPath")"
    timing eval
    # Store images this build creates (not yet in the store): their
    # mkfs.erofs time is read from the build log afterwards
    new_images=()
    for d in $(${config.nix.package}/bin/nix-store -qR "$drv" | grep -E -- '-microvm-store-disk\.(erofs|squashfs)\.drv$' || true); do
      ${config.nix.package}/bin/nix-store --check-validity "$(${config.nix.package}/bin/nix-store -q --outputs "$d")" 2>/dev/null ||
        new_images+=("$d")
    done

    # Progress through nom (nix-output-monitor) on stderr, which ssh brings
    # to dom0's terminal; the store path stays on stdout for dom0-update.
    # pipefail: a failed build fails here although nom exits 0
    out="$( {
      ${config.nix.package}/bin/nix build --print-out-paths \
        "''${link[@]}" "''${jobs[@]}" \
        --log-format internal-json -v \
        "$drv^*" \
        2>&1 1>&3 | ${pkgs.nix-output-monitor}/bin/nom --json >&2
    } 3>&1 )"
    # Group images' .drv files are only referenced (builderOutputs drvs/):
    # their group builder builds them, they have no output here
    built_images=()
    for d in "''${new_images[@]}"; do
      if [ -e "$(${config.nix.package}/bin/nix-store -q --outputs "$d")" ]; then
        built_images+=("$d")
      fi
    done
    new_images=("''${built_images[@]}")
    timing "build (''${#new_images[@]} new store images)"
    # store-disk.nix runs mkfs.erofs under GNU time: "… 1:48.12elapsed …"
    for d in "''${new_images[@]}"; do
      img="$(${config.nix.package}/bin/nix-store -q --outputs "$d")"
      el="$(${config.nix.package}/bin/nix log "$d" 2>/dev/null | grep -o '[0-9:.]*elapsed' | tail -n 1 || true)"
      sz="$(du -m --apparent-size "$img" | cut -f1)"
      echo "builder-build: timing mkfs ''${img##*/} ''${el:-?} ''${sz} MB" >&2
      ${pkgs.util-linux}/bin/logger -t builder-build "timing $machine mkfs ''${img##*/} ''${el:-?} ''${sz} MB" || true
    done

    # The ISO leaves as a file stream, not into a store: no signature
    if [ "$machine" = installer-iso ]; then
      echo "$out"
      exit 0
    fi
    bundle="$out"
    out="$(readlink -f "$bundle/system")"

    # Sign what Hydra didn't: own builds, Cachix paths (dom0 trusts no
    # Cachix key). Hydra paths keep only their own signature, so dom0 sees
    # what the builder alone vouches for (builder-trust.md 3.3)
    mapfile -t unsigned < <(${config.nix.package}/bin/nix path-info -r --sigs "$out" |
      ${pkgs.gawk}/bin/awk '!/cache\.nixos\.org-1:/ { print $1 }')
    ${config.nix.package}/bin/nix store sign --key-file "$key" "''${unsigned[@]}"
    timing "sign (''${#unsigned[@]} paths)"

    # The derivations of the group builders' images (and their sources):
    # dom0-update hands them from here through dom0 to those builders, both
    # copies check this signature. They carry no CA field here: the store
    # overlay's DB comes back at boot through nix-store --load-db, which
    # keeps neither CA fields nor signatures (builder-trust.md 14.2)
    mapfile -t gdrvs < <(${pkgs.gawk}/bin/awk '$3 != "builder" { print $4 }' "$out/etc/nox/images" 2>/dev/null || true)
    if [ "''${#gdrvs[@]}" -gt 0 ]; then
      ${config.nix.package}/bin/nix-store -qR "''${gdrvs[@]}" |
        xargs -r ${config.nix.package}/bin/nix store sign --key-file "$key"
      timing "sign (derivations of ''${#gdrvs[@]} group images)"
    fi

    # The store images leave as files, not through Nix (dom0/store-images.nix):
    # a manifest "<dir> <store path> <sha256> <size>" per image, signed with the
    # image key (ssh-keygen -Y, namespace nox-image). The sha256 of an image
    # is computed once (image-sha/<name>)
    mkdir -p ${stateDir}/images ${stateDir}/image-sha
    manifest="${stateDir}/images/$machine.manifest"
    : > "$manifest.new"
    for l in "$bundle"/images/*/*; do
      [ -e "$l" ] || continue
      p="$(readlink -f "$l")"
      d="''${l%/*}"
      d="''${d##*/}"
      c="${stateDir}/image-sha/''${p##*/}"
      [ -s "$c" ] || sha256sum "$p" | cut -d' ' -f1 > "$c"
      echo "$d $p $(cat "$c") $(stat -L -c %s "$p")" >> "$manifest.new"
    done
    mv -f "$manifest.new" "$manifest"
    rm -f "$manifest.sig"
    ${pkgs.openssh}/bin/ssh-keygen -q -Y sign -n nox-image -f "$imagekey" "$manifest"
    timing "manifest ($(wc -l < "$manifest") store images)"

    # Store images the new system doesn't use are dead weight (several GB
    # each; GC by min-free alone kept 17 old ones, 23 GiB, 2026-11-05):
    # delete them now. The new system's images stay, so an unchanged one
    # isn't rebuilt next time
    mapfile -t dead < <(${config.nix.package}/bin/nix-store --gc --print-dead 2>/dev/null |
      grep -E -- '-microvm-store-disk\.(erofs|squashfs)$' || true)
    if [ "''${#dead[@]}" -gt 0 ]; then
      ${config.nix.package}/bin/nix-store --delete "''${dead[@]}" >/dev/null 2>&1 ||
        echo "builder-build: could not delete all old store images, the min-free GC takes them" >&2
    fi
    for c in ${stateDir}/image-sha/*; do
      [ ! -e "$c" ] || [ -e "/nix/store/''${c##*/}" ] || rm -f "$c"
    done
    timing "delete (''${#dead[@]} old store images)"
    t0=$t_start
    timing total

    echo "$out"
  '';
in
{
  imports = [
    ../modules/net-config.nix
    ../modules/common-config.nix
    ../modules/persistent-store-overlay.nix
    {
      options.nox.builder.source = lib.mkOption {
        type = lib.types.enum [
          "git"
          "local"
        ];
        default = "git";
        description = "Where the builder gets the config: `git` fetches `repoUrl`; `local` takes it from dom0 as a git bundle (dom0-update fetches ~/outbox/config.bundle from the config VM, role `config`), and a flake.lock bump goes back the same way instead of a push.";
      };
      options.nox.builder.repoUrl = lib.mkOption {
        type = lib.types.str;
        example = "https://github.com/<you>/<your-nox-config>";
        description = "Git URL of the config the builder builds (`nox.vms.builder.module` in the user's vms.nix). HTTPS for a public repo; for a private one the SSH URL (git@github.com:<you>/<config>.git) with the builder's own read-only deploy key (/var/lib/builder/deploy-key.pub, registered at GitHub as the repo's deploy key).";
      };
    }
  ];

  networking.hostName = "builder-vm";

  # GitHub's host key (api.github.com/meta, 2026-10-27) for the deploy key's
  # SSH fetches: checked strictly, never learned on first use
  programs.ssh.knownHosts."github.com".publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

  services = {
    net-config = {
      enable = true;
      index = 25;
      # internet via the sys-net uplink (registry `nat = true`)
    };

    common-config = {
      enable = true;
      withDefaultPkgs = false;
    };

    persistentStoreOverlay = {
      enable = true;
      # registry `store.size` (registry/infra.nix, vms.nix may change it)
      overlaySize = reg.storeSize;
      # GC only by min-free: build tools and old paths stay for fast rebuilds
      gcTimer = false;
    };
  };

  microvm = {
    # The own closure (lower store disk) must be valid in the Nix DB. Otherwise
    # building a system that contains it (dom0's, which includes the builder)
    # makes Nix delete those paths as invalid; the overlay keeps that as
    # whiteouts and hides them on the next boot (lost sshd-keygen, 2026-10-06)
    registerClosure = true;
    hypervisor = "xen";
    volumes = [
      {
        # Repo checkout, out-links, signing key and the build directories
        image = "builder.img";
        mountPoint = stateDir;
        size = 40000;
      }
      {
        # Persistent journal (e.g. to see OOM kills after a restart)
        image = "log.img";
        mountPoint = "/var/log";
        size = 2048;
      }
    ];
    # Boots with registry `memory`, the RAM balancer grows it up to
    # `memoryMax` (defaults in registry/infra.nix, vms.nix may raise them),
    # by memory hotplug (roles/vm.nix)
    mem = reg.memory;
    hotplugMem = reg.memoryMax - reg.memory;
    hotpluggedMem = 0;
    vcpu = 8;
  };

  systemd = {
    tmpfiles.rules = [
      "d ${stateDir} 0755 user users -"
      "d ${stateDir}/systems 0755 user users -"
      "d ${stateDir}/build 0755 root root -"
    ]
    # Out-links survive reboots, /nix/var does not: re-register this
    # machine's as GC root so the persistent store overlay keeps its last
    # build (a build for another machine keeps its root until a reboot)
    ++
      lib.optional (vmRegistry.host or null != null)
        "L+ /nix/var/nix/gcroots/builder-${vmRegistry.host} - - - - ${stateDir}/systems/${vmRegistry.host}";

    services = {
      # Signing key, generated in the VM on first boot; only the public part
      # leaves it (vms/builder/signing-key-<machine>.pub, trusted by that dom0).
      # Same for the deploy key: an SSH key for a private config repo, read
      # only, registered at GitHub as that repo's deploy key (README "Builder"),
      # and the bump key: signs and pushes flake.lock (nox update), a deploy
      # key with write access, its public part in vms/builder/bump-signers;
      # and the image key: signs the store image manifest (ssh-keygen -Y,
      # namespace nox-image), its public part trusted by dom0-update (imageKey)
      builder-signing-key = {
        description = "Generate the builder's Nix signing key, deploy, bump and image key";
        wantedBy = [ "multi-user.target" ];
        after = [ "local-fs.target" ];
        unitConfig.RequiresMountsFor = [ stateDir ];
        serviceConfig = {
          Type = "oneshot";
          User = "user";
          UMask = "0077";
        };
        path = [
          config.nix.package
          pkgs.openssh
        ];
        script = ''
          if [ ! -e ${stateDir}/signing-key ]; then
            nix key generate-secret --key-name builder-vm-1 > ${stateDir}/signing-key
            nix key convert-secret-to-public < ${stateDir}/signing-key > ${stateDir}/signing-key.pub
            chmod 644 ${stateDir}/signing-key.pub
          fi
          for k in deploy bump image; do
            if [ ! -e ${stateDir}/$k-key ]; then
              ssh-keygen -q -t ed25519 -N "" -C builder-vm-$k -f ${stateDir}/$k-key
              chmod 644 ${stateDir}/$k-key.pub
            fi
          done
        '';
      };
    };
  };

  # nix.package (Lix, like dom0) comes from common-config
  nix.settings = {
    # RAM, not CPU, is the limit: the evaluator keeps its heap for the whole
    # build, and parallel mkfs.erofs runs (store images) ran out of memory
    # with "auto" (8). Each job still uses all cores. One job per 8 GB of
    # memoryMax: 16 GB → 2, 32 GB → 4
    max-jobs = lib.max 2 (reg.memoryMax / 8192);
    # Build directories on the volume instead of the RAM-backed root
    # (default /nix/var/nix/b is on the 2 GB tmpfs). Lix uses build-dir, not
    # the daemon's TMPDIR (the daemon is socket-activated per connection).
    build-dir = "${stateDir}/build";
    # Evaluation runs no build steps (import from derivation): code from the
    # flake inputs only runs in the sandboxed builds (builder-trust.md 3.2)
    allow-import-from-derivation = false;
    # min-free/max-free: persistent-store-overlay (15/30 % of the overlay).
    # The store overlay holds this machine's last closure; builder-build
    # unroots it before the next build, so GC during builds when space runs
    # low frees its paths
    # Over HTTP/2 the many .narinfo queries share a few connections; once
    # (2026-10-11) one stalled connection hung all of them for 300 s each
    # ("Operation too slow"). Separate HTTP/1.1 connections don't.
    http2 = false;
    # A build or download that prints nothing for an hour is killed instead
    # of blocking the update forever (no overall timeout: big builds like
    # the kernel may take longer)
    max-silent-time = 3600;
  };
  systemd.sockets.nix-daemon.unitConfig.RequiresMountsFor = [ stateDir ];
  # time-sync.target only after the first NTP sync: no clock step back mid-build
  systemd.additionalUpstreamSystemUnits = [ "systemd-time-wait-sync.service" ];
  systemd.services.systemd-time-wait-sync = {
    wantedBy = [ "sysinit.target" ];
    serviceConfig.TimeoutStartSec = "90s";
  };

  # The balancer can only grow the VM as far as free Xen RAM allows; zram
  # absorbs eval peaks beyond that instead of the OOM killer. The size is
  # taken from the boot RAM (4096 MB), so 200 % = ~8 GB uncompressed.
  zramSwap = {
    enable = true;
    memoryPercent = 200;
  };

  environment.systemPackages = [
    builderBuild
    pkgs.git
  ];

  system.stateVersion = "26.05";
}
