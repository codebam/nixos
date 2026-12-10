{ pkgs, ... }:

{
  home.packages = [ pkgs.discord ];

  programs = {
    git = {
      signing = {
        key = "DB0CAD73BB7E10A4A1B9E164E2FB8762DAD3136746F2E2B66CC0DF9394882087";
      };
    };
  };
}
