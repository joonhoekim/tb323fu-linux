# SPDX-License-Identifier: MIT
# Copyright (C) 2026 Joonhoe Kim
"""Gunyah and the systems on it (docs/uses-vms.md)."""


def layers(f):
    """Linux and its guests side by side on Gunyah, Gunyah on the hardware."""
    f.size(240, 96)
    m, gap = 6, 4
    w = (240 - 2 * m - 2 * gap) / 3
    top = [
        ("Linux or Android", "your system", "f-fill", None),
        ("Guest VM", "its own kernel", "f-accent-fill", None),
        ("Protected VM", "hidden from the host", "f-accent-fill", "f-accent-line"),
    ]
    for i, (name, note, fill, outline) in enumerate(top):
        f.box(m + i * (w + gap), 6, w, 26, name, note, fill, outline)
    f.box(m, 38, 240 - 2 * m, 26, "Gunyah", "Qualcomm's hypervisor, started by the firmware", "f-warm-fill")
    f.box(m, 70, 240 - 2 * m, 20, "SM8850", "CPU cores, memory, GPU", "f-paper", "f-line")


FIGURES = {"gunyah-layers": layers}
