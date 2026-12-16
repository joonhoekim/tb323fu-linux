# SPDX-License-Identifier: MIT
# PipeWire whose libcamera plugin is built against the given libcamera 0.8. Older
# PipeWire 1.6 releases are written for libcamera 0.7: 0.8.0 renamed the enumerators
# of properties::Location and replaced libcamera::Span with std::span. Where the
# sources are already adapted the substitutions find nothing.
{ pipewire, libcamera }:
(pipewire.override { inherit libcamera; }).overrideAttrs (old: {
  postPatch = (old.postPatch or "") + ''
    sed -i 's/properties::CameraLocation\(Front\|Back\|External\)/properties::Location\1/' \
      spa/plugins/libcamera/libcamera-device.cpp
    if grep -q 'libcamera::Span<' spa/plugins/libcamera/libcamera-source.cpp; then
      sed -i 's/libcamera::Span</std::span</g; 0,/^#include </s//#include <span>\n#include </' \
        spa/plugins/libcamera/libcamera-source.cpp
    fi
  '';
})
