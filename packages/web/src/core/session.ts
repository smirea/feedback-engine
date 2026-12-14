import { Annotations, type FeedbackItem, type Reference } from "./annotations.ts";
import { hitTest, pathFrom, similar, type Capture, type Node, type Point } from "./model.ts";
import type { Problem } from "./problem.ts";
import { reportJSON } from "./report.ts";
import { cloneStrokes, simplifyStroke, strokesEqual, type Stroke } from "./strokes.ts";

/**
 * Tapping a toast with a link opens it, such as the task a post created. One with a problem is red and stays until it
 * is tapped, which opens the problem in full.
 */
export type Toast = { text: string; link?: string; problem?: Problem };

export type EditorMode = "select" | "draw";

/** The editor's state and rules, without any drawing. */
export class Session {
  readonly capture: Capture;
  picked = 0;
  /** How far up from the picked node the target sits. 0 is the picked node itself. */
  level = 0;
  mode: EditorMode = "select";
  /** Explicit id of the item being edited, so multiple Screen-level drawings can be edited individually. */
  private editingId: string | undefined;
  /** A new item's text. It survives visits to targets that already have feedback. */
  draft = "";
  /** A new item's strokes. They survive visits to existing items, matching `draft`. */
  draftStrokes: Stroke[] = [];
  /** Unsaved changes to the edited item's text, dropped when the edited item changes. */
  private revision: string | undefined;
  /** Unsaved changes to the edited item's strokes, dropped when the edited item changes. */
  private strokeRevision: Stroke[] | undefined;
  toast: Toast | undefined;
  readonly annotations = new Annotations();
  /** What a tap picks while the text ends in `@`, and how far up from it the reference sits. */
  private referencePick: number | undefined;
  referenceLevel = 0;
  /** While the text ends in `@`, a drag draws a new drawing reference instead of a tap picking a node. */
  drawsReference = false;
  /** The number of the drawing reference the last strokes went to. It takes more strokes until the text changes. */
  private drawingNumber: number | undefined;
  /** The id of every item that was in a completed share. */
  readonly shared = new Set<string>();

  constructor(capture: Capture) {
    this.capture = capture;
  }

  get items() {
    return this.annotations.items;
  }

  /** Closing asks first when it would lose these, or a draft. */
  get unshared() {
    return this.items.filter((item) => !this.shared.has(item.id));
  }

  markShared(items: FeedbackItem[]) {
    for (const item of items) this.shared.add(item.id);
  }

  get path() {
    return pathFrom(this.capture, this.picked);
  }

  get target(): Node {
    const path = this.path;
    return path[Math.min(this.level, path.length - 1)]!;
  }

  get similar() {
    return this.target.kind === "screen" || this.isReferencing
      ? []
      : similar(this.capture, this.target.id);
  }

  /** The item currently being edited, if any. */
  get editing(): FeedbackItem | undefined {
    return this.editingId ? this.items.find((item) => item.id === this.editingId) : undefined;
  }

  get text() {
    return this.editing ? (this.revision ?? this.editing.text) : this.draft;
  }

  set text(value: string) {
    if (this.editing) this.revision = value;
    else this.draft = value;
    this.drawingNumber = undefined;
    if (!this.isReferencing) {
      this.referencePick = undefined;
      this.drawsReference = false;
    }
  }

  get strokes(): Stroke[] {
    return this.editing ? (this.strokeRevision ?? this.editing.strokes) : this.draftStrokes;
  }

  /** The drawing reference that takes the next stroke, once its first stroke wrote its token into the text. */
  get drawingReference(): Reference | undefined {
    return this.drawingNumber === undefined
      ? undefined
      : this.annotations.references.find((reference) => reference.number === this.drawingNumber);
  }

  /** A drag draws a reference: the one being drawn, or a new one while the text ends in `@` and Draw is picked. */
  get isDrawingReference() {
    return this.drawingNumber !== undefined || (this.isReferencing && this.drawsReference);
  }

  /** A drag draws, and a tap picks nothing. */
  get isDrawing() {
    return this.isDrawingReference || (this.mode === "draw" && !this.isReferencing);
  }

  /** The strokes the undo button takes back from. */
  get undoableStrokes(): Stroke[] {
    return this.drawingReference?.strokes ?? this.strokes;
  }

  /** Palette index of the next stroke. */
  get drawColorIndex() {
    if (this.drawingNumber !== undefined) return this.drawingNumber - 1;
    return this.isDrawingReference
      ? this.annotations.nextColorIndex(!this.editing)
      : this.activeColorIndex;
  }

  /** Palette index for the currently composed draft or edited item. */
  get activeColorIndex() {
    return this.editing
      ? this.editing.number - 1
      : this.annotations.draftColorIndex(this.target.id);
  }

  /** Typing `@` at the start of a word makes the next tap pick a node to reference instead of moving the target. Typing anything else leaves the mode. */
  get isReferencing() {
    const text = this.text;
    return text.endsWith("@") && (text.length === 1 || /\s/.test(text.at(-2)!));
  }

  get referencePath() {
    return this.isReferencing && this.referencePick !== undefined
      ? pathFrom(this.capture, this.referencePick)
      : [];
  }

  get referenceTarget(): Node | undefined {
    const path = this.referencePath;
    return path[Math.min(this.referenceLevel, path.length - 1)];
  }

  /** The references the items and the text being typed name, so their boxes show while typing. */
  get visibleReferences(): Reference[] {
    return this.annotations.referencesIn([...this.items.map((item) => item.text), this.text]);
  }

  colorIndex(node: number) {
    return this.annotations.colorIndex(node);
  }

  /** What a tap on the screenshot or on an item in the list picks while the text ends in `@`. */
  pickReference(node: number) {
    if (!this.isReferencing) return;
    this.drawsReference = false;
    this.referencePick = node;
    this.referenceLevel = 0;
  }

  /** While the text ends in `@`, switches between a drag drawing a new reference and a tap picking a node. */
  drawReference(draws: boolean) {
    if (!this.isReferencing) return;
    this.drawsReference = draws;
    this.referencePick = undefined;
  }

  /** Stops strokes from going to the drawing reference, so the next one goes where it would without it. */
  finishDrawingReference() {
    this.drawingNumber = undefined;
  }

  stepReference(level: number) {
    this.referenceLevel = level;
  }

  /** Replaces the `@` with the reference target's token. */
  insertReference() {
    const node = this.referenceTarget;
    if (!node) return;
    if (!this.editing) this.annotations.reserve();
    this.text = `${this.text.slice(0, -1)}${this.annotations.reference(node).token} `;
  }

  /**
   * Simplifies and appends a freehand stroke to the drawing reference, the active item, or the draft. The first stroke
   * after Draw is picked while the text ends in `@` makes a new drawing reference and writes its token over the `@`.
   * Returns false when the stroke is dropped as too short.
   */
  addStroke(rawPoints: readonly Point[]): boolean {
    const stroke = simplifyStroke(rawPoints);
    if (stroke.length < 2) return false;
    const drawing = this.drawingReference;
    if (drawing) {
      this.annotations.redraw(drawing.number, [...drawing.strokes, stroke]);
    } else if (this.isReferencing && this.drawsReference) {
      if (!this.editing) this.annotations.reserve();
      const reference = this.annotations.drawing(stroke);
      this.text = `${this.text.slice(0, -1)}${reference.token} `;
      this.drawingNumber = reference.number;
    } else if (this.editing) {
      this.strokeRevision = [...cloneStrokes(this.strokes), stroke];
    } else {
      this.annotations.reserve();
      this.draftStrokes = [...this.draftStrokes, stroke];
    }
    return true;
  }

  /**
   * Removes the last stroke from the drawing reference, the active item, or the draft. Taking back a drawing
   * reference's only stroke removes the reference and puts the `@` back in place of its token.
   */
  undoStroke(): boolean {
    const drawing = this.drawingReference;
    if (drawing) {
      const kept = drawing.strokes.slice(0, -1);
      this.annotations.redraw(drawing.number, kept);
      if (kept.length) return true;
      const token = `${drawing.token} `;
      if (this.text.endsWith(token)) {
        this.text = `${this.text.slice(0, -token.length)}@`;
        this.drawsReference = true;
      }
      this.drawingNumber = undefined;
      return true;
    }
    if (this.strokes.length === 0) return false;
    if (this.editing) {
      this.strokeRevision = cloneStrokes(this.strokes.slice(0, -1));
    } else {
      this.draftStrokes = this.draftStrokes.slice(0, -1);
      if (this.draftStrokes.length === 0 && this.draft === "") {
        this.annotations.releaseTrailingReservation();
      }
    }
    return true;
  }

  private get trimmed() {
    return this.text.trim();
  }

  private get strokesChanged() {
    return this.editing !== undefined && !strokesEqual(this.strokes, this.editing.strokes);
  }

  /** An item needs text or a drawing. */
  get canSubmit() {
    if (this.trimmed === "" && this.strokes.length === 0) return false;
    if (!this.editing) return true;
    return this.trimmed !== this.editing.text || this.strokesChanged;
  }

  /** Closing would lose a new item's text/strokes or unsaved changes to an existing one. */
  get isTyping() {
    return (
      this.draft.trim() !== "" ||
      this.draftStrokes.length > 0 ||
      (this.editing !== undefined && this.canSubmit)
    );
  }

  /**
   * A tap inside an item's box selects that item, so its feedback comes back. Tapping the same spot again drills
   * down to the most specific node. Screens and layers cover everything, so their feedback never captures a tap.
   * In Draw mode (outside `@` referencing) and while drawing a reference, a tap does nothing.
   */
  pick(point: Point) {
    if (this.isDrawingReference) return;
    const id = hitTest(this.capture, point);
    if (this.isReferencing) {
      this.pickReference(id);
      return;
    }
    if (this.mode === "draw") return;
    const flagged = new Set(this.items.filter((item) => item.target > 0).map((item) => item.target));
    const level = Math.max(
      0,
      pathFrom(this.capture, id).findIndex(
        (node) => flagged.has(node.id) && node.kind !== "screen" && node.kind !== "layer",
      ),
    );
    const drillsDown = id === this.picked && this.level === level;
    this.retarget(() => {
      this.picked = id;
      this.level = drillsDown ? 0 : level;
    });
  }

  select(id: number) {
    this.retarget(() => {
      this.picked = id;
      this.level = 0;
    });
  }

  /** Opens an existing item for editing by its id, including Screen-level drawings. */
  editItem(id: string) {
    const item = this.items.find((candidate) => candidate.id === id);
    if (!item) return;
    const before = this.editingId;
    this.picked = item.target;
    this.level = 0;
    this.editingId = item.id;
    this.drawingNumber = undefined;
    if (this.editingId !== before) {
      this.revision = undefined;
      this.strokeRevision = undefined;
    }
    if (!this.isReferencing) this.referencePick = undefined;
  }

  step(level: number) {
    this.retarget(() => {
      this.level = level;
    });
  }

  /** Unsaved changes stay while the same item remains edited, such as a second tap on it. */
  private retarget(change: () => void) {
    const before = this.editingId;
    this.drawingNumber = undefined;
    change();
    const targetId = this.target.id;
    this.editingId =
      targetId > 0 ? this.items.find((item) => item.target === targetId)?.id : undefined;
    if (this.editingId !== before) {
      this.revision = undefined;
      this.strokeRevision = undefined;
    }
    if (!this.isReferencing) this.referencePick = undefined;
  }

  submit() {
    const text = this.trimmed;
    if (!text && !this.strokes.length) return;
    const strokes = cloneStrokes(this.strokes);
    if (this.editing) {
      this.annotations.update(this.editing.id, text, strokes);
      this.revision = undefined;
      this.strokeRevision = undefined;
    } else {
      this.draft = "";
      this.draftStrokes = [];
      this.annotations.submit(text, this.target.id, strokes);
    }
    this.select(0);
  }

  /** The x in the field: removes the item being edited, or clears a new item's draft text and strokes. */
  discard() {
    if (this.editing) {
      this.remove(this.editing.id);
    } else {
      this.draft = "";
      this.draftStrokes = [];
      this.referencePick = undefined;
      this.drawsReference = false;
      this.drawingNumber = undefined;
      this.annotations.releaseTrailingReservation();
    }
  }

  remove(id: string) {
    if (this.editingId === id) {
      this.editingId = undefined;
      this.revision = undefined;
      this.strokeRevision = undefined;
    }
    this.annotations.remove(id);
    if (!this.isReferencing) this.referencePick = undefined;
  }

  get json() {
    return reportJSON(this.capture, this.annotations);
  }

  get compactJSON() {
    return reportJSON(this.capture, this.annotations, false);
  }
}
