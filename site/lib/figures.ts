// SPDX-License-Identifier: MIT
// The documentation's figures (docs/figures/, written by tools/figures/gen.py). Pages inline them
// instead of using <img>, so the site's light/dark toggle reaches their colours (svg.fig in globals.css).
import fs from "node:fs";
import path from "node:path";
import { REPO_ROOT } from "./config";

export const FIGURES_DIR = "docs/figures/";

// Rem per viewBox unit: every figure is drawn with the same units, so sizing by the viewBox keeps
// text and strokes the same size from figure to figure (wide ones stop at the column).
const REM_PER_UNIT = 0.25;

/** A figure file read by its repository path ("docs/figures/x.svg"), or null when it is not one. */
export function figureFile(repoPath: string): string | null {
  if (!repoPath.startsWith(FIGURES_DIR) || !repoPath.endsWith(".svg")) return null;
  const file = path.join(REPO_ROOT, repoPath);
  if (!fs.existsSync(file)) return null;
  return fs.readFileSync(file, "utf8").replace(/<svg [^>]*>/, (tag) => {
    const width = Number(/viewBox="[\d.]+ [\d.]+ ([\d.]+)/.exec(tag)?.[1] ?? 0);
    const style = width ? ` style="max-width:${width * REM_PER_UNIT}rem"` : "";
    return tag
      .replace(/\s(?:width|height)="[\d.]+"/g, "")
      .replace(' role="img"', ` aria-hidden="true" focusable="false"${style}`);
  });
}
