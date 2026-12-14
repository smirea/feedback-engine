import type { Node } from "./model.ts";
import { cloneStrokes, type Stroke } from "./strokes.ts";

export type FeedbackItem = {
  id: string;
  number: number;
  target: number;
  text: string;
  strokes: Stroke[];
};

/**
 * What feedback text points at with a token such as `@1_Dialog`: a node, or a freehand drawing such as `@2_Drawing`,
 * which sits on node 0 and carries its strokes.
 */
export type Reference = { number: number; target: number; token: string; strokes: Stroke[] };

export type Segment = { text: string; reference?: Reference };

export const tag = (reference: Reference) => `@${reference.number}`;

/**
 * Everything a share exports besides the capture. Items and references share one count: a node takes the next number
 * and color the first time it is flagged or referenced, and keeps them for the capture, so no two boxes show the same
 * number. Each Screen-level item (including pure drawings) takes its own slot so multiple drawings can coexist on the
 * same screen. A new item that references other nodes or has draft strokes holds its number before theirs. Removing an
 * item leaves its number unused, since tokens in other texts may still name it.
 */
export class Annotations {
  items: FeedbackItem[] = [];
  references: Reference[] = [];
  /**
   * Occupied number slots in order: a node id (`number`) for component/element targets and references, an id
   * (`string`) for Screen-level items and drawing references, or `undefined` for the slot held by a draft in progress.
   */
  private marked: (number | string | undefined)[] = [];

  colorIndex(node: number) {
    const index = this.marked.indexOf(node);
    return index === -1 ? this.marked.length : index;
  }

  /** The color index a new draft on `target` would take, honoring any reserved slot. */
  draftColorIndex(target: number) {
    if (target > 0) {
      const existing = this.marked.indexOf(target);
      if (existing !== -1) return existing;
    }
    const held = this.marked.indexOf(undefined);
    return held !== -1 ? held : this.marked.length;
  }

  /** The color index the next new slot takes, after the reservation a new item makes first when `reserving`. */
  nextColorIndex(reserving: boolean) {
    return this.marked.length + (reserving && !this.marked.includes(undefined) ? 1 : 0);
  }

  /** The node's number, or the one it would take next. */
  number(node: number) {
    return this.colorIndex(node) + 1;
  }

  /** Updates the target's item (for non-Screen nodes), or adds a new one. */
  submit(text: string, target: number, strokes: Stroke[] = []): FeedbackItem {
    if (target > 0) {
      const existing = this.items.find((item) => item.target === target);
      if (existing) {
        existing.text = text;
        existing.strokes = cloneStrokes(strokes);
        return existing;
      }
      let slot = this.marked.indexOf(target);
      if (slot === -1) {
        const held = this.marked.indexOf(undefined);
        if (held !== -1) {
          this.marked[held] = target;
          slot = held;
        } else {
          slot = this.marked.length;
          this.marked.push(target);
        }
      } else {
        this.releaseTrailingReservation();
      }
      const item: FeedbackItem = {
        id: crypto.randomUUID(),
        number: slot + 1,
        target,
        text,
        strokes: cloneStrokes(strokes),
      };
      this.items.push(item);
      return item;
    }
    const id = crypto.randomUUID();
    const held = this.marked.indexOf(undefined);
    let slot: number;
    if (held !== -1) {
      this.marked[held] = id;
      slot = held;
    } else {
      slot = this.marked.length;
      this.marked.push(id);
    }
    const item: FeedbackItem = {
      id,
      number: slot + 1,
      target: 0,
      text,
      strokes: cloneStrokes(strokes),
    };
    this.items.push(item);
    return item;
  }

  /** Updates an existing item in place by id, preserving its number and target. */
  update(id: string, text: string, strokes: Stroke[]) {
    const item = this.items.find((existing) => existing.id === id);
    if (!item) return;
    item.text = text;
    item.strokes = cloneStrokes(strokes);
  }

  /** Holds the next number for the new item being written, so the nodes it references number after it. */
  reserve() {
    if (!this.marked.includes(undefined)) this.marked.push(undefined);
  }

  /** Drops an unused reservation at the end of the sequence so abandoning a fresh draft leaves no gap. */
  releaseTrailingReservation() {
    while (this.marked.length > 0 && this.marked.at(-1) === undefined) this.marked.pop();
  }

  remove(id: string) {
    this.items = this.items.filter((item) => item.id !== id);
  }

  /** The node's reference. A node referenced again gets the same one. */
  reference(node: Node): Reference {
    const existing = this.references.find(
      (reference) => reference.target === node.id && !reference.strokes.length,
    );
    if (existing) return existing;
    const words = node.name
      .split(/[^\p{L}\p{N}]+/u)
      .filter(Boolean)
      .join("_");
    this.mark(node.id);
    const number = this.number(node.id);
    const reference = {
      number,
      target: node.id,
      token: `@${number}_${words || "Node"}`,
      strokes: [],
    };
    this.references.push(reference);
    return reference;
  }

  /** A new drawing reference on node 0, with the next number. Every drawing is its own reference. */
  drawing(stroke: Stroke): Reference {
    this.marked.push(crypto.randomUUID());
    const number = this.marked.length;
    const reference = { number, target: 0, token: `@${number}_Drawing`, strokes: [cloneStrokes([stroke])[0]!] };
    this.references.push(reference);
    return reference;
  }

  /** Replaces a drawing reference's strokes. Without strokes it is gone, and its number is free again when it was the last. */
  redraw(number: number, strokes: Stroke[]) {
    const reference = this.references.find((candidate) => candidate.number === number);
    if (!reference?.strokes.length) return;
    if (strokes.length) {
      reference.strokes = cloneStrokes(strokes);
      return;
    }
    this.references = this.references.filter((candidate) => candidate !== reference);
    if (this.marked.length === number) this.marked.pop();
  }

  private mark(node: number) {
    if (!this.marked.includes(node)) this.marked.push(node);
  }

  /** The references some item's text names, by number. */
  get used() {
    return this.referencesIn(this.items.map((item) => item.text));
  }

  referencesIn(texts: string[]) {
    const tokens = new Set(
      texts.flatMap((text) => this.segments(text).map((segment) => segment.reference?.token)),
    );
    return this.references
      .filter((reference) => tokens.has(reference.token))
      .toSorted((a, b) => a.number - b.number);
  }

  /** The text split into plain runs and reference tokens. A token followed by more letters is plain text, since it names nothing. */
  segments(text: string): Segment[] {
    const segments: Segment[] = [];
    const plain = (run: string) => {
      if (!run) return;
      const last = segments.at(-1);
      if (last && !last.reference) last.text += run;
      else segments.push({ text: run });
    };
    let rest = 0;
    for (const match of text.matchAll(/@\d+_[\p{L}\p{N}_]+/gu)) {
      const reference = this.references.find((known) => known.token === match[0]);
      if (reference) {
        plain(text.slice(rest, match.index));
        segments.push({ text: reference.token, reference });
      } else {
        plain(text.slice(rest, match.index + match[0].length));
      }
      rest = match.index + match[0].length;
    }
    plain(text.slice(rest));
    return segments;
  }
}

/** The colors items and references take, in order. iOS has the same list, so both platforms' exports match. Each pair is at least 18 apart in CIEDE2000, and none is too dark to see on a dark page. */
export const palette = [
  "#E6194B",
  "#1F6FEB",
  "#2E9E44",
  "#F58231",
  "#8E44D9",
  "#0EA5B7",
  "#E040B0",
  "#8B5A2B",
  "#307060",
  "#9AB500",
  "#D4A000",
  "#6B7280",
];

export const paletteColor = (index: number) => palette[index % palette.length]!;
