# SPDX-License-Identifier: MIT
# The project's Mesa build for the Adreno 840 (Turnip Vulkan, rusticl OpenCL): the
# release binaries (source: https://github.com/joonhoekim/mesa-a8xx), with their
# library paths set for NixOS. On other distributions the helper's Mesa channel
# installs the same release under /var/lib/tb323fu/mesa; that copy cannot load here
# because NixOS has no /usr/lib.
{ lib, stdenv, fetchurl, autoPatchelfHook
, zlib, zstd, libdrm, expat, wayland, libxcb, libx11, libxshmfence, systemd }:
stdenv.mkDerivation rec {
  pname = "tb323fu-mesa";
  version = "2026.12.08.2";
  src = fetchurl {
    url = "https://github.com/joonhoekim/tb323fu-linux/releases/download/mesa-${version}/tb323fu-mesa-${version}-aarch64.tar.gz";
    sha256 = "28983e7c475948fde83aa1eeb5ca088f5acf3661f173dbce567fe9e705a8c0d1";
  };
  sourceRoot = "tree";
  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ stdenv.cc.cc.lib zlib zstd libdrm expat wayland libxcb libx11 libxshmfence systemd ];
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib $out/share/vulkan/icd.d $out/etc/OpenCL/vendors
    cp lib/* $out/lib/
    cp -r share/* $out/share/
    cat > $out/share/vulkan/icd.d/freedreno_icd.aarch64.json <<ICD
    {"file_format_version": "1.0.1", "ICD": {"library_path": "$out/lib/libvulkan_freedreno.so", "api_version": "1.4.0"}}
    ICD
    echo $out/lib/libRusticlOpenCL.so.1 > $out/etc/OpenCL/vendors/rusticl.icd
    runHook postInstall
  '';
  meta = {
    description = "Mesa build for the Adreno 840 of the TB323FU: Turnip and rusticl (prebuilt release)";
    homepage = "https://github.com/joonhoekim/mesa-a8xx";
    license = with lib.licenses; [ mit ncsa asl20 ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "aarch64-linux" ];
  };
}
