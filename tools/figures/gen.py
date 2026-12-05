#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 Joonhoe Kim
"""Writes the documentation's figures as SVG into docs/figures/.

Every figure is a function in a module under figs/ (FIGURES = {name: function}). The look
(colours, line widths, fonts) lives only in STYLE below, so changing it changes every figure.
Documents use a figure as an image (![...](figures/NAME.svg)); the website inlines it.

Usage: tools/figures/gen.py            write every figure
       tools/figures/gen.py NAME...    write only these
"""
import importlib
from contextlib import contextmanager
import pkgutil
import sys
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
OUT = HERE.parent.parent / "docs" / "figures"

# Light colours by default, dark under prefers-color-scheme (GitHub). The website overrides the
# variables with its own theme's (site/app/globals.css, svg.fig), so its light/dark toggle applies too.
STYLE = """
svg.fig{--f-ink:#1b1f24;--f-muted:#57606a;--f-line:#8c959f;--f-fill:#eaeef2;--f-paper:#ffffff;--f-accent:#0b5cd5;--f-accent-fill:#cfe0fb;--f-warm:#b45309;--f-warm-fill:#f6dfc4}
@media (prefers-color-scheme:dark){svg.fig{--f-ink:#e6edf3;--f-muted:#9aa5b1;--f-line:#56606c;--f-fill:#1f252d;--f-paper:#0d1117;--f-accent:#6ea8ff;--f-accent-fill:#1a3152;--f-warm:#f0a35e;--f-warm-fill:#3d2b1a}}
svg.fig .f-line{fill:none;stroke:var(--f-line);stroke-width:1.2}
svg.fig .f-fill{fill:var(--f-fill)}
svg.fig .f-paper{fill:var(--f-paper)}
svg.fig .f-accent-line{fill:none;stroke:var(--f-accent);stroke-width:1.6}
svg.fig .f-accent-fill{fill:var(--f-accent-fill)}
svg.fig .f-warm-line{fill:none;stroke:var(--f-warm);stroke-width:1.6}
svg.fig .f-warm-fill{fill:var(--f-warm-fill)}
svg.fig .f-dash{fill:none;stroke:var(--f-line);stroke-width:1.2;stroke-dasharray:2.5 2}
svg.fig .f-arrow{fill:none;stroke:var(--f-accent);stroke-width:1.4;stroke-linecap:round;stroke-linejoin:round}
svg.fig .f-arrow-head{fill:var(--f-accent)}
svg.fig .f-text{font:600 6.5px system-ui,-apple-system,"Segoe UI","Noto Sans",sans-serif;fill:var(--f-ink)}
svg.fig .f-note{font:400 5.5px system-ui,-apple-system,"Segoe UI","Noto Sans",sans-serif;fill:var(--f-muted)}
""".strip()


def num(v):
    return f"{v:.2f}".rstrip("0").rstrip(".")


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


class Fig:
    """A drawing in a viewBox of width x height units. Methods append SVG elements."""

    def __init__(self, name, width=120, height=84):
        self.name, self.width, self.height = name, width, height
        self.parts = []
        self.used_arrow = False

    def size(self, width, height):
        self.width, self.height = width, height

    def raw(self, svg):
        self.parts.append(svg)

    def rect(self, x, y, w, h, cls="f-line", rx=2):
        self.parts.append(f'<rect x="{num(x)}" y="{num(y)}" width="{num(w)}" height="{num(h)}" rx="{num(rx)}" class="{cls}"/>')

    def circle(self, cx, cy, r, cls="f-fill"):
        self.parts.append(f'<circle cx="{num(cx)}" cy="{num(cy)}" r="{num(r)}" class="{cls}"/>')

    def path(self, d, cls="f-line"):
        self.parts.append(f'<path d="{d}" class="{cls}"/>')

    def line(self, x1, y1, x2, y2, cls="f-line"):
        self.path(f"M{num(x1)} {num(y1)} L{num(x2)} {num(y2)}", cls)

    def arrow(self, d, cls="f-arrow"):
        """A path with an arrowhead at its end (d is SVG path data)."""
        self.used_arrow = True
        self.parts.append(f'<path d="{d}" class="{cls}" marker-end="url(#{self.name}-arrow)"/>')

    @contextmanager
    def clipped(self, x, y, w, h, rx=3):
        """Draw what is inside the with-block cut to a rounded rect."""
        self.clips = getattr(self, "clips", 0) + 1
        cid = f"{self.name}-clip{self.clips}"
        self.parts.append(
            f'<defs><clipPath id="{cid}"><rect x="{num(x)}" y="{num(y)}" width="{num(w)}" height="{num(h)}" rx="{num(rx)}"/></clipPath></defs>'
            f'<g clip-path="url(#{cid})">'
        )
        yield
        self.parts.append("</g>")

    def text(self, x, y, s, cls="f-text", anchor="middle"):
        self.parts.append(f'<text x="{num(x)}" y="{num(y)}" class="{cls}" text-anchor="{anchor}">{esc(s)}</text>')

    def box(self, x, y, w, h, name, note="", fill="f-fill", outline=None):
        """A labelled box: a name and an optional note under it, centred."""
        self.rect(x, y, w, h, fill, 2.5)
        if outline:
            self.rect(x, y, w, h, outline, 2.5)
        mid = y + h / 2
        if note:
            self.text(x + w / 2, mid - 1, name)
            self.text(x + w / 2, mid + 6.5, note, "f-note")
        else:
            self.text(x + w / 2, mid + 2.3, name)

    def svg(self):
        defs = ""
        if self.used_arrow:
            defs = (
                f'<defs><marker id="{self.name}-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="5" markerHeight="5" orient="auto-start-reverse">'
                '<path d="M0 0 L10 5 L0 10 z" class="f-arrow-head"/></marker></defs>'
            )
        return (
            f'<svg xmlns="http://www.w3.org/2000/svg" class="fig" viewBox="0 0 {num(self.width)} {num(self.height)}" '
            f'width="{num(self.width * 4)}" height="{num(self.height * 4)}" role="img">'
            f"<style>{STYLE}</style>{defs}" + "".join(self.parts) + "</svg>\n"
        )


def figures():
    sys.path.insert(0, str(HERE))
    found = {}
    for m in sorted(pkgutil.iter_modules([str(HERE / "figs")]), key=lambda m: m.name):
        module = importlib.import_module(f"figs.{m.name}")
        for name, fn in module.FIGURES.items():
            assert name not in found, f"{name} is defined twice"
            found[name] = fn
    return found


def write(name, fn):
    fig = Fig(name)
    fn(fig)
    file = OUT / f"{name}.svg"
    file.write_text(fig.svg(), encoding="utf-8", newline="\n")
    print(file)
    return file.name


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    all_figs = figures()
    wanted = sys.argv[1:] or list(all_figs)
    written = {write(name, all_figs[name]) for name in wanted}
    if not sys.argv[1:]:
        for stale in OUT.glob("*.svg"):
            if stale.name not in written:
                stale.unlink()
                print("removed", stale)
