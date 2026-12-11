_:

{
  networking = {
    hostName = "nixos-laptop";
    # Overrides hardware-configuration.nix mkDefault true: networkd and
    # NetworkManager are both enabled (modules/system/networking.nix), so let
    # NetworkManager alone own per-connection DHCP instead of racing networkd.
    useDHCP = false;
    # Client-only host; Tailscale Grants restrict non-admin users from reaching
    # this node, so keeping tailscale0 trusted preserves admin SSH/tools.
    firewall.trustedInterfaces = [ "tailscale0" ];
  };

  # Opportunistic rather than the strict "true" the other hosts get from
  # modules/services/default.nix. This is the machine that leaves the house,
  # and a captive portal hijacks port 53 by design: with strict DoT resolved
  # refuses the hijacked answer, so name resolution fails outright and the
  # portal's own sign-in page cannot be reached to fix it. Opportunistic still
  # uses DoT to 1.1.1.1/9.9.9.9 whenever the network lets it, and falls back
  # to plaintext instead of failing closed when it does not.
  services.resolved.settings.Resolve.DNSOverTLS = "opportunistic";
}
