import type { Frame, Point, Size } from "./model.ts";
import {
  badgeRectAt,
  extremePointOnStrokes,
  nearestOnSegment,
  nearestPointOnStrokes,
  strokeBounds,
  strokeSamplePoints,
  type Stroke,
} from "./strokes.ts";

export const cards = {
  margin: 24,
  column: 280,
  gutter: 36,
  spacing: 12,
  badge: 20,
  padding: 10,
  rightColumnPenalty: 80,
  crossingPenalty: 500,
  watermark: 13,
};

export const cropping = { near: 0.2, far: 1, minimum: 480 };

/**
 * The columns of a capture the image export shows. Each box first grows to the widest node around it that is at most
 * half the screen wide and no wider than the boxes' span with `far` of it on both sides, so the component a box sits in
 * is shown whole. The grown span then keeps at least `near` of its width beside it on each side, and at most `far`, but
 * never under `minimum` points wide, so a phone screen is always shown whole. A side whose margin is cut short by the
 * screen's edge gives the rest to the other side. Each edge goes where it splits the fewest nodes that are not as wide
 * as the whole span, and of those the nearest the span, so an edge moves out only to show a node whole. Only nodes that
 * start above where the shot may be cut count.
 */
export function crop(marked: Frame[], nodes: Frame[], screen: Size, viewport: number) {
  const { near, far, minimum } = cropping;
  if (!marked.length || screen.width <= minimum) return { x: 0, width: screen.width };
  const margins = (span: number) => {
    const least = Math.max(span * near, (minimum - span) / 2);
    return { least, most: Math.max(span * far, least * 2) };
  };
  const bottom = Math.max(viewport, ...marked.map((frame) => frame.y + frame.height + viewport / 2));
  const shown = nodes.filter((frame) => frame.y < bottom && frame.width > 0 && frame.height > 0);
  const marks = Math.max(...marked.map((frame) => frame.x + frame.width)) - Math.min(...marked.map((frame) => frame.x));
  const widest = Math.min(screen.width / 2, marks + margins(marks).most * 2);
  const grown = marked.map((mark) =>
    shown
      .filter(
        (frame) =>
          frame.width <= widest &&
          frame.x <= mark.x + 0.5 &&
          frame.y <= mark.y + 0.5 &&
          frame.x + frame.width >= mark.x + mark.width - 0.5 &&
          frame.y + frame.height >= mark.y + mark.height - 0.5,
      )
      .reduce((chosen, frame) => (frame.width > chosen.width ? frame : chosen), mark),
  );
  const left = Math.min(...grown.map((frame) => frame.x));
  const right = Math.max(...grown.map((frame) => frame.x + frame.width));
  const { least, most } = margins(right - left);
  const splitting = shown.filter((frame) => frame.x > left + 0.5 || frame.x + frame.width < right - 0.5);
  const crossed = (x: number) =>
    splitting.filter((frame) => frame.x < x - 0.5 && frame.x + frame.width > x + 0.5).length;
  const best = (candidates: number[], outward: number) =>
    candidates.reduce((chosen, x) => {
      const difference = crossed(x) - crossed(chosen);
      return difference < 0 || (difference === 0 && (chosen - x) * outward > 0) ? x : chosen;
    });
  const leftExtra = Math.max(0, least - (screen.width - right));
  const rightExtra = Math.max(0, least - left);

  const leftNear = left - least - leftExtra;
  const leftFar = Math.max(0, left - most - leftExtra);
  const start =
    leftNear <= 0
      ? 0
      : best(
          [
            leftNear,
            ...(leftFar === 0 ? [0] : []),
            ...shown.map((frame) => frame.x).filter((x) => x >= leftFar && x < leftNear),
          ],
          -1,
        );
  const rightNear = right + least + rightExtra;
  const rightFar = Math.min(screen.width, right + most + rightExtra);
  const end =
    rightNear >= screen.width
      ? screen.width
      : best(
          [
            rightNear,
            ...(rightFar === screen.width ? [screen.width] : []),
            ...shown
              .map((frame) => frame.x + frame.width)
              .filter((x) => x > rightNear && x <= rightFar),
          ],
          1,
        );
  return { x: start, width: end - start };
}

export type Card = { isLeft: boolean; origin: Point };
/** `watermark` is the top-left of a column-wide strip `cards.watermark` tall, aligned to its left or right edge. */
export type Layout = {
  shot: Frame;
  cards: Card[];
  /** Target frame each card connects to in image coordinates (the chosen badge rect for pure drawings). */
  anchors: Frame[];
  environment: Point;
  watermark: Card;
  size: Size;
};
export type Curve = { start: Point; control1: Point; control2: Point; end: Point };

/**
 * An S curve from the card's badge to the nearest side of the target, at the badge's height when the target spans it.
 * It leaves the card and meets the target level.
 */
export function connector(card: Card, target: Frame): Curve {
  const start = {
    x: card.isLeft ? card.origin.x + cards.column : card.origin.x,
    y: card.origin.y + cards.padding + cards.badge / 2,
  };
  const end = {
    x: card.isLeft ? target.x : target.x + target.width,
    y: Math.min(Math.max(start.y, target.y + 2), target.y + target.height - 2),
  };
  const bend = (end.x - start.x) / 2;
  return {
    start,
    control1: { x: start.x + bend, y: start.y },
    control2: { x: end.x - bend, y: end.y },
    end,
  };
}

const samples = 16;

function polyline({ start, control1, control2, end }: Curve): Point[] {
  return Array.from({ length: samples + 1 }, (_, step) => {
    const t = step / samples;
    const u = 1 - t;
    const at = (a: number, b: number, c: number, d: number) =>
      u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d;
    return {
      x: at(start.x, control1.x, control2.x, end.x),
      y: at(start.y, control1.y, control2.y, end.y),
    };
  });
}

function segmentCrossesBox(a: Point, b: Point, box: Frame) {
  let low = 0;
  let high = 1;
  const dx = b.x - a.x;
  const dy = b.y - a.y;
  const edges: [number, number][] = [
    [-dx, a.x - box.x],
    [dx, box.x + box.width - a.x],
    [-dy, a.y - box.y],
    [dy, box.y + box.height - a.y],
  ];
  for (const [direction, distance] of edges) {
    if (direction === 0) {
      if (distance < 0) return false;
      continue;
    }
    const t = distance / direction;
    if (direction < 0) low = Math.max(low, t);
    else high = Math.min(high, t);
    if (low > high) return false;
  }
  return true;
}

const turn = (a: Point, b: Point, c: Point) =>
  Math.sign((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x));
const segmentsCross = (a: Point, b: Point, c: Point, d: Point) =>
  turn(a, b, c) * turn(a, b, d) < 0 && turn(c, d, a) * turn(c, d, b) < 0;

const contains = (box: Frame, point: Point) =>
  point.x >= box.x &&
  point.x <= box.x + box.width &&
  point.y >= box.y &&
  point.y <= box.y + box.height;

const overlaps = (a: Frame, b: Frame) =>
  a.x < b.x + b.width &&
  a.x + a.width > b.x &&
  a.y < b.y + b.height &&
  a.y + a.height > b.y;

const encloses = (outer: Frame, inner: Frame) =>
  outer.x <= inner.x + 0.5 &&
  outer.y <= inner.y + 0.5 &&
  outer.x + outer.width >= inner.x + inner.width - 0.5 &&
  outer.y + outer.height >= inner.y + inner.height - 0.5;

type StrokeObstacle = { strokes: readonly Stroke[]; bounds: Frame };

/**
 * Boxes and other drawings' strokes the path passes through, other than its target and the boxes/drawings around it,
 * plus the earlier paths it crosses.
 */
function crossings(
  path: Point[],
  target: Frame,
  boxes: Frame[],
  earlier: Point[][],
  otherStrokes: StrokeObstacle[] = [],
) {
  const end = path.at(-1)!;
  const pairs = path.slice(1).map((point, index) => [path[index]!, point] as const);
  const box = boxes.filter(
    (box) =>
      !contains(box, end) &&
      !(
        box.x === target.x &&
        box.y === target.y &&
        box.width === target.width &&
        box.height === target.height
      ) &&
      pairs.some(([a, b]) => segmentCrossesBox(a, b, box)),
  ).length;
  const strokes = otherStrokes.filter(
    ({ strokes, bounds }) =>
      !contains(bounds, end) &&
      pairs.some(([a, b]) => segmentCrossesBox(a, b, bounds)) &&
      strokes.some((stroke) =>
        stroke
          .slice(1)
          .some((d, index) => pairs.some(([a, b]) => segmentsCross(a, b, stroke[index]!, d))),
      ),
  ).length;
  const paths = earlier.filter((other) =>
    other
      .slice(1)
      .some((d, index) => pairs.some(([a, b]) => segmentsCross(a, b, other[index]!, d))),
  ).length;
  return box + strokes + paths;
}

/**
 * Picks the nearest point on a pure drawing's strokes to `card` (avoiding curve crossings and overlapping
 * non-enclosing boxes/badges where possible), returning its clamped badge frame and layout cost.
 */
function pickDrawingAnchor(
  card: Card,
  strokes: readonly Stroke[],
  drawingBounds: Frame,
  shotBounds: Frame,
  boxes: Frame[],
  earlier: Point[][],
  otherStrokes: StrokeObstacle[],
) {
  const { column, padding, badge, crossingPenalty } = cards;
  const start: Point = {
    x: card.isLeft ? card.origin.x + column : card.origin.x,
    y: card.origin.y + padding + badge / 2,
  };
  const adjustedStart: Point = {
    x: start.x + (card.isLeft ? badge / 2 : -badge / 2),
    y: start.y,
  };
  const nonEnclosing = boxes.filter((box) => !encloses(box, drawingBounds));
  const evaluate = (point: Point) => {
    const anchor = badgeRectAt(point, shotBounds, badge);
    const curve = connector(card, anchor);
    const path = polyline(curve);
    const count =
      crossings(path, anchor, boxes, earlier, otherStrokes) +
      nonEnclosing.filter((box) => overlaps(anchor, box)).length;
    const length = Math.hypot(curve.end.x - curve.start.x, curve.end.y - curve.start.y);
    return { anchor, path, count, length, score: length + count * crossingPenalty };
  };

  const nearest = nearestPointOnStrokes(strokes, adjustedStart)!;
  const first = evaluate(nearest);
  if (first.count === 0) return first;

  let best = first;
  const consider = (point: Point) => {
    const option = evaluate(point);
    if (
      option.score < best.score ||
      (option.score === best.score && option.length < best.length)
    ) {
      best = option;
    }
  };
  for (const stroke of strokes) {
    for (let i = 1; i < stroke.length; i += 1) {
      consider(nearestOnSegment(adjustedStart, stroke[i - 1]!, stroke[i]!));
    }
  }
  for (const sample of strokeSamplePoints(strokes)) consider(sample);
  return best;
}

type Columns = "both" | "left" | "right";
type Arrangement = Layout & { cost: number; crossings: number };

function arrange(
  columns: Columns,
  targets: Frame[],
  heights: number[],
  screen: Size,
  environmentHeight: number,
  viewport: number,
  references: Frame[],
  extents: Frame[],
  drawings: (readonly Stroke[] | undefined)[],
  referenceDrawings: (readonly Stroke[])[],
): Arrangement {
  const { margin, column, gutter, spacing, rightColumnPenalty, crossingPenalty, watermark } = cards;
  const shot = {
    x: columns === "right" ? margin : margin + column + gutter,
    y: margin,
    width: screen.width,
    height: screen.height,
  };
  const rightX = shot.x + shot.width + gutter;
  const inShot = (frame: Frame) => ({ ...frame, x: frame.x + shot.x, y: frame.y + shot.y });
  const moved = targets.map(inShot);
  const moveStrokes = (strokes: readonly Stroke[]) =>
    strokes.map((stroke) => stroke.map((point) => ({ x: point.x + shot.x, y: point.y + shot.y })));
  const movedDrawings = drawings.map((strokes) => (strokes?.length ? moveStrokes(strokes) : undefined));
  const referenceObstacles = referenceDrawings.flatMap((strokes): StrokeObstacle[] => {
    const moved = moveStrokes(strokes);
    const bounds = strokeBounds(moved);
    return bounds ? [{ strokes: moved, bounds }] : [];
  });
  const drawingBounds = movedDrawings.map((strokes) => (strokes ? strokeBounds(strokes) : undefined));
  const drawingObstacles: (StrokeObstacle | undefined)[] = movedDrawings.map((strokes, index) =>
    strokes && drawingBounds[index] ? { strokes, bounds: drawingBounds[index]! } : undefined,
  );
  // Fixed obstacles: non-drawing item boxes and all reference boxes. Drawing badges are added once placed.
  const activeBoxes: Frame[] = [
    ...moved.filter((_, index) => !movedDrawings[index]),
    ...references.map(inShot),
  ];
  const midY = (index: number) => {
    const bounds = drawingBounds[index];
    return bounds ? bounds.y + bounds.height / 2 : moved[index]!.y + moved[index]!.height / 2;
  };
  const placed: Card[] = moved.map(() => ({ isLeft: true, origin: { x: 0, y: 0 } }));
  const anchors: Frame[] = [...moved];
  const paths: Point[][] = [];
  const environment = { x: columns === "left" ? margin : rightX, y: margin };
  const underEnvironment = margin + environmentHeight + spacing * 2;
  let nextLeft = columns === "left" ? underEnvironment : margin;
  let nextRight = underEnvironment;
  let cost = 0;
  let crossed = 0;
  const order = moved.map((_, index) => index).toSorted((a, b) => midY(a) - midY(b) || a - b);
  for (const index of order) {
    const strokes = movedDrawings[index];
    const bounds = drawingBounds[index];
    const otherStrokes = [
      ...drawingObstacles.filter(
        (obstacle, i): obstacle is StrokeObstacle => i !== index && obstacle !== undefined,
      ),
      ...referenceObstacles,
    ];
    const desiredFor = (isLeft: boolean) => {
      if (strokes && bounds) {
        const facing = extremePointOnStrokes(
          strokes,
          isLeft ? "left" : "right",
          bounds.y + bounds.height / 2,
        )!;
        return Math.max(facing.y - heights[index]! / 2, margin);
      }
      return Math.max(midY(index) - heights[index]! / 2, margin);
    };
    const options: Card[] = [];
    if (columns !== "right") {
      options.push({ isLeft: true, origin: { x: margin, y: Math.max(desiredFor(true), nextLeft) } });
    }
    if (columns !== "left") {
      options.push({
        isLeft: false,
        origin: { x: rightX, y: Math.max(desiredFor(false), nextRight) },
      });
    }
    const scored = options.map((initialCard) => {
      let card = initialCard;
      const penalty = columns === "both" && !card.isLeft ? rightColumnPenalty : 0;
      if (strokes && bounds) {
        let picked = pickDrawingAnchor(
          card,
          strokes,
          bounds,
          shot,
          activeBoxes,
          paths,
          otherStrokes,
        );
        const minY = card.isLeft ? nextLeft : nextRight;
        const alignedY = Math.max(
          picked.anchor.y + picked.anchor.height / 2 - heights[index]! / 2,
          margin,
          minY,
        );
        if (Math.abs(alignedY - card.origin.y) > 1) {
          const alignedCard: Card = {
            isLeft: card.isLeft,
            origin: { x: card.origin.x, y: alignedY },
          };
          const aligned = pickDrawingAnchor(
            alignedCard,
            strokes,
            bounds,
            shot,
            activeBoxes,
            paths,
            otherStrokes,
          );
          if (aligned.score < picked.score) {
            card = alignedCard;
            picked = aligned;
          }
        }
        return {
          card,
          anchor: picked.anchor,
          path: picked.path,
          count: picked.count,
          cost: picked.score + penalty,
        };
      }
      const target = moved[index]!;
      const curve = connector(card, target);
      const path = polyline(curve);
      const count = crossings(path, target, activeBoxes, paths, otherStrokes);
      const length = Math.hypot(curve.end.x - curve.start.x, curve.end.y - curve.start.y);
      return {
        card,
        anchor: target,
        path,
        count,
        cost: length + penalty + count * crossingPenalty,
      };
    });
    const best = scored.reduce((chosen, option) => (option.cost <= chosen.cost ? option : chosen));
    placed[index] = best.card;
    anchors[index] = best.anchor;
    if (strokes) activeBoxes.push(best.anchor);
    paths.push(best.path);
    cost += best.cost;
    crossed += best.count;
    if (best.card.isLeft) nextLeft = best.card.origin.y + heights[index]! + spacing;
    else nextRight = best.card.origin.y + heights[index]! + spacing;
  }

  const lowest = Math.max(
    0,
    ...anchors.map((frame) => frame.y + frame.height - shot.y),
    ...[...references, ...extents].map((frame) => frame.y + frame.height),
    ...placed.map((card, index) => card.origin.y + heights[index]! - shot.y),
  );
  shot.height = Math.min(screen.height, Math.max(viewport, lowest + viewport / 2));
  const height = Math.max(shot.y + shot.height, nextLeft - spacing, nextRight - spacing) + margin;
  return {
    shot,
    cards: placed,
    anchors,
    environment,
    watermark: {
      isLeft: columns === "left",
      origin: { x: environment.x, y: (margin - watermark) / 2 },
    },
    size: {
      width: columns === "left" ? shot.x + shot.width + margin : rightX + column + margin,
      height,
    },
    cost,
    crossings: crossed,
  };
}

/**
 * Where the image export puts each item's card. Cards go in the column whose path to the target costs least: its
 * length, `rightColumnPenalty` points for the right column, and `crossingPenalty` for each other box or earlier path
 * it crosses, as level with the target as the cards above allow. Pure drawings anchor their badge on the nearest
 * unobstructed point along their strokes. The watermark sits in the top margin, centered in it,
 * in the outer corner of the environment's column. The environment sits at the top of the right column, and
 * right-column cards start below it. When one column holds the
 * environment and every card with no crossing and no taller image, the image drops the other column and keeps only a
 * margin on that side, and of the two sides it takes the one whose paths are shorter in total. A tall capture is cut half the
 * height that was on screen below the lowest box or card, and never shorter than that height, and `shot` is the part
 * that is drawn. `references` are the referenced nodes' boxes, and `referenceDrawings` the strokes of each drawing
 * reference, which curves avoid as they avoid other items' drawings. `targets`, `references`, `extents`, `drawings`, and
 * `referenceDrawings` are in the capture. The layout's frames are in the image.
 */
export function place(
  targets: Frame[],
  heights: number[],
  screen: Size,
  environmentHeight: number,
  viewport: number,
  references: Frame[] = [],
  extents: Frame[] = [],
  drawings: (readonly Stroke[] | undefined)[] = [],
  referenceDrawings: (readonly Stroke[])[] = [],
): Layout {
  const build = (columns: Columns) =>
    arrange(
      columns,
      targets,
      heights,
      screen,
      environmentHeight,
      viewport,
      references,
      extents,
      drawings,
      referenceDrawings,
    );
  const both = build("both");
  const single = [build("left"), build("right")]
    .filter((option) => option.crossings === 0 && option.size.height <= both.size.height)
    .reduce<Arrangement | undefined>(
      (chosen, option) => (chosen && chosen.cost <= option.cost ? chosen : option),
      undefined,
    );
  const { shot, cards: placed, anchors, environment, watermark, size } = single ?? both;
  return { shot, cards: placed, anchors, environment, watermark, size };
}
