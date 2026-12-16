# SPDX-License-Identifier: MIT
# libcamera 0.8.0 with userspace/libcamera/*.patch: exposure regulation, GPU
# debayering and rear autofocus for the two cameras (userspace/libcamera/README.md).
# nixpkgs' recipe with a pinned source, so that the patches apply whatever
# version nixpkgs has. The tuning files are not in here but in the platform files.
{ lib, libcamera, fetchgit }:
let
  patchDir = ../../userspace/libcamera;
in
libcamera.overrideAttrs (old: rec {
  version = "0.8.0";
  src = fetchgit {
    url = "https://git.libcamera.org/libcamera/libcamera.git";
    rev = "v${version}";
    hash = "sha256-HPQZEzxH1QqmNpMVvKeYl2o7rxfNNP+npCyzYHYyFP8=";
  };
  patches = (old.patches or [ ]) ++ map (n: patchDir + "/${n}")
    (builtins.filter (lib.hasSuffix ".patch") (builtins.attrNames (builtins.readDir patchDir)));
})
