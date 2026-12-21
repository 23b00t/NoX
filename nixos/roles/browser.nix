# Role browser: a VM for browsing (desktop role plus the browser as the
# default handler). The browser itself comes from the VM's `apps` or module;
# the default handler is its first app (by id) with the category WebBrowser,
# the VM's module sets services.common-config.browser to pick another.
{
  lib,
  noxVm,
  vmRegistry,
  ...
}:
let
  # The registry's entry: its apps carry the catalog fields
  entry = lib.findFirst (v: v.name == noxVm.name) { } vmRegistry.vms;
  browsers = lib.filter (a: lib.elem "WebBrowser" (lib.defaultTo [ ] (a.categories or null))) (
    lib.defaultTo [ ] (entry.apps or null)
  );
  # Desktop files not named after the app's id
  desktopFile = {
    chromium = "chromium-browser.desktop";
  };
  id = (lib.head browsers).id;
in
{
  imports = [ ./desktop.nix ];

  services.common-config.browser = lib.mkIf (browsers != [ ]) (
    lib.mkDefault (desktopFile.${id} or "${id}.desktop")
  );
}
