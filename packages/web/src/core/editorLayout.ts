import type { Size } from "./model.ts";

/** The room around the picture, on both sides together, and the heights of the editor's rows. The styles match them. */
const gap = { width: 24, height: 16 };
const header = 48;
const field = 104;
const toggle = 28;

export type EditorLayout = {
  /** Whether the header and the items sit in a column beside the picture, instead of above and below it. */
  columns: boolean;
  /** Whether the field sits under the picture. Without room there, it goes into the column. */
  fieldUnder: boolean;
  /** The column's width. */
  side: number;
  /** The scale that shows the whole part of the capture that was on screen. */
  scale: number;
};

/**
 * Lays the editor out so the picture is as large as the window allows and little is left empty around it. A capture has
 * its window's shape, so a column beside it always leaves room under it, which the field fills. The iOS package's
 * `EditorLayout` follows the same rules.
 */
export function editorLayout(
  window: Size,
  capture: { width: number; visibleHeight: number },
): EditorLayout {
  const fit = (width: number, height: number) =>
    Math.min(1, (width - gap.width) / capture.width, (height - gap.height) / capture.visibleHeight);
  const narrowest = Math.min(Math.max(Math.round(window.width * 0.28), 250), 340);
  const beside = window.width - narrowest;
  const stacked = fit(window.width, window.height - header - field - toggle);
  const alone = fit(beside, window.height);
  const above = fit(beside, window.height - field);
  // A column shows every item at once, which is worth a slightly smaller picture.
  const columns = window.width >= 600 && alone >= stacked * 0.85;
  const fieldUnder = columns && above >= alone * 0.9;
  const best = columns ? (fieldUnder ? above : alone) : stacked;
  // Below half the width, targets get too small to tap, so the picture scrolls instead.
  const pane = columns ? beside : window.width;
  const scale = Math.max(best, Math.min(1, (pane - gap.width) / capture.width) / 2, 0.05);
  // A capture taller than the window leaves room at its sides, which the column takes up to a readable width.
  const spare = Math.floor(window.width - gap.width - capture.width * scale);
  return { columns, fieldUnder, side: Math.max(narrowest, Math.min(spare, 400)), scale };
}
