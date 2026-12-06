# SPDX-License-Identifier: MIT
# crosvm with its Gunyah backend (`crosvm run --hypervisor gunyah`), for VMs
# started from Linux on the kernel's /dev/gunyah (docs/uses-vms.md).
{ crosvm }:
crosvm.overrideAttrs (o: {
  pname = "crosvm-gunyah";
  cargoBuildFeatures = (o.cargoBuildFeatures or [ ]) ++ [ "gunyah" ];
  doCheck = false;
})
