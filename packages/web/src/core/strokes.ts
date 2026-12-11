import type { Frame, Point } from "./model.ts";

export type Stroke = Point[];

export type StrokeSegment =
  | { kind: "line"; to: Point }
  | { kind: "quad"; control: Point; to: Point };

export type StrokePath = {
  start: Point;
  segments: StrokeSegment[];
};

/** Minimum total arc length in capture points; shorter drags are dropped so accidental taps never leave dots. */
export const strokeMinLength = 3;
/** Douglas–Peucker tolerance in capture points. */
export const strokeSimplifyTolerance = 0.5;
/** Maximum corner-rounding radius in capture points. */
export const strokeCornerRadius = 8;
/** Drawn ink stroke width in capture points. */
export const strokeWidth = 3;
/** White casing width behind the ink stroke in capture points (1pt wider on each side). */
export const strokeCasingWidth = 5;
export const strokeCasingAlpha = 0.8;

const round = (value: number) => {
  const rounded = (Math.sign(value) * Math.round(Math.abs(value) * 10)) / 10;
  return Object.is(rounded, -0) ? 0 : rounded;
};

const samePoint = (a: Point, b: Point) => a.x === b.x && a.y === b.y;

export function strokeLength(points: readonly Point[]): number {
  let total = 0;
  for (let i = 1; i < points.length; i += 1) {
    total += Math.hypot(points[i]!.x - points[i - 1]!.x, points[i]!.y - points[i - 1]!.y);
  }
  return total;
}

function perpendicularDistance(point: Point, start: Point, end: Point): number {
  const dx = end.x - start.x;
  const dy = end.y - start.y;
  const length = Math.hypot(dx, dy);
  if (length === 0) return Math.hypot(point.x - start.x, point.y - start.y);
  return Math.abs(dx * (start.y - point.y) - (start.x - point.x) * dy) / length;
}

function rdp(points: readonly Point[], epsilon: number): Point[] {
  if (points.length <= 2) return [...points];
  const first = points[0]!;
  const last = points.at(-1)!;
  let farthest = 0;
  let maxDistance = -1;
  for (let i = 1; i < points.length - 1; i += 1) {
    const distance = perpendicularDistance(points[i]!, first, last);
    if (distance > maxDistance) {
      maxDistance = distance;
      farthest = i;
    }
  }
  if (maxDistance > epsilon) {
    const left = rdp(points.slice(0, farthest + 1), epsilon);
    const right = rdp(points.slice(farthest), epsilon);
    return [...left.slice(0, -1), ...right];
  }
  return [first, last];
}

function dedupe(points: readonly Point[]): Point[] {
  const result: Point[] = [];
  for (const point of points) {
    const last = result.at(-1);
    if (!last || !samePoint(last, point)) result.push(point);
  }
  return result;
}

/**
 * Simplifies a raw pointer stroke with Douglas–Peucker and rounds coordinates to 0.1pt.
 * Returns an empty array when the stroke is shorter than `strokeMinLength`.
 */
export function simplifyStroke(
  points: readonly Point[],
  epsilon = strokeSimplifyTolerance,
): Stroke {
  const cleaned = dedupe(points);
  if (cleaned.length < 2 || strokeLength(cleaned) < strokeMinLength) return [];
  const simplified = rdp(cleaned, epsilon).map((point) => ({
    x: round(point.x),
    y: round(point.y),
  }));
  const result = dedupe(simplified);
  return result.length >= 2 && strokeLength(result) >= strokeMinLength ? result : [];
}

/**
 * Converts a polyline into smooth rounded-corner drawing commands with a capped corner radius `R`.
 * Segments of at most `2R` get full midpoint smoothing; longer straight runs keep crisp corners.
 */
export function strokePath(
  points: readonly Point[],
  radius = strokeCornerRadius,
): StrokePath | undefined {
  const cleaned = dedupe(points);
  if (cleaned.length < 2) return undefined;
  const segments: StrokeSegment[] = [];
  for (let i = 1; i < cleaned.length - 1; i += 1) {
    const prev = cleaned[i - 1]!;
    const curr = cleaned[i]!;
    const next = cleaned[i + 1]!;
    const d1 = Math.hypot(prev.x - curr.x, prev.y - curr.y);
    const d2 = Math.hypot(next.x - curr.x, next.y - curr.y);
    const r1 = Math.min(d1 / 2, radius);
    const r2 = Math.min(d2 / 2, radius);
    const a = {
      x: curr.x + ((prev.x - curr.x) / d1) * r1,
      y: curr.y + ((prev.y - curr.y) / d1) * r1,
    };
    const b = {
      x: curr.x + ((next.x - curr.x) / d2) * r2,
      y: curr.y + ((next.y - curr.y) / d2) * r2,
    };
    segments.push({ kind: "line", to: a }, { kind: "quad", control: curr, to: b });
  }
  segments.push({ kind: "line", to: cleaned.at(-1)! });
  return { start: cleaned[0]!, segments };
}

const svgNumber = (value: number) => {
  const rounded = Math.round(value * 100) / 100;
  return Object.is(rounded, -0) ? "0" : String(rounded);
};

/** SVG `d` attribute for rendering a stroke with capped-radius corner smoothing. */
export function strokeSVGPath(points: readonly Point[], radius = strokeCornerRadius): string {
  const path = strokePath(points, radius);
  if (!path) return "";
  const parts = [`M${svgNumber(path.start.x)} ${svgNumber(path.start.y)}`];
  for (const segment of path.segments) {
    if (segment.kind === "line") {
      parts.push(`L${svgNumber(segment.to.x)} ${svgNumber(segment.to.y)}`);
    } else {
      parts.push(
        `Q${svgNumber(segment.control.x)} ${svgNumber(segment.control.y)} ${svgNumber(segment.to.x)} ${svgNumber(segment.to.y)}`,
      );
    }
  }
  return parts.join(" ");
}

/** Formats a stroke as an SVG polyline `points` string (`"x,y x,y …"`), rounded to 0.1pt. */
export function formatStroke(stroke: readonly Point[]): string {
  const format = (value: number) => {
    const rounded = round(value);
    const normalized = Object.is(rounded, -0) ? 0 : rounded;
    return Number.isInteger(normalized) ? String(normalized) : normalized.toFixed(1);
  };
  return stroke.map((point) => `${format(point.x)},${format(point.y)}`).join(" ");
}

/** Bounding frame of all points across `strokes`, or `undefined` when empty. */
export function strokeBounds(strokes: readonly Stroke[]): Frame | undefined {
  let minX = Number.POSITIVE_INFINITY;
  let minY = Number.POSITIVE_INFINITY;
  let maxX = Number.NEGATIVE_INFINITY;
  let maxY = Number.NEGATIVE_INFINITY;
  for (const stroke of strokes) {
    for (const point of stroke) {
      if (point.x < minX) minX = point.x;
      if (point.y < minY) minY = point.y;
      if (point.x > maxX) maxX = point.x;
      if (point.y > maxY) maxY = point.y;
    }
  }
  if (!Number.isFinite(minX)) return undefined;
  return { x: minX, y: minY, width: maxX - minX, height: maxY - minY };
}

const clamp = (value: number, low: number, high: number) =>
  low > high ? (low + high) / 2 : Math.min(Math.max(value, low), high);

/**
 * Center of a pure-drawing item's round badge: the first point of its first stroke,
 * clamped inside `bounds` so the badge never clips past the screenshot edge.
 */
export function drawingBadgeCenter(
  strokes: readonly Stroke[],
  bounds: Frame,
  badgeSize: number,
): Point | undefined {
  const start = strokes[0]?.[0];
  if (!start) return undefined;
  const inset = badgeSize / 2 + 2;
  return {
    x: clamp(start.x, bounds.x + inset, bounds.x + bounds.width - inset),
    y: clamp(start.y, bounds.y + inset, bounds.y + bounds.height - inset),
  };
}

/** Square frame of a pure-drawing item's badge, used as its card-layout anchor and obstacle. */
export function drawingBadgeRect(
  strokes: readonly Stroke[],
  bounds: Frame,
  badgeSize: number,
): Frame | undefined {
  const center = drawingBadgeCenter(strokes, bounds, badgeSize);
  if (!center) return undefined;
  return {
    x: center.x - badgeSize / 2,
    y: center.y - badgeSize / 2,
    width: badgeSize,
    height: badgeSize,
  };
}

/** Badge center for the `index`-th text-only Screen item, stepped right so multiple Screen notes never overlap. */
export function screenNoteBadgeCenter(index: number, bounds: Frame, badgeSize: number): Point {
  const inset = badgeSize / 2 + 2;
  const x = bounds.x + inset + index * (badgeSize + 4);
  return {
    x: clamp(x, bounds.x + inset, bounds.x + bounds.width - inset),
    y: clamp(bounds.y + inset, bounds.y + inset, bounds.y + bounds.height - inset),
  };
}

/** Square frame around the `index`-th text-only Screen item's badge. */
export function screenNoteBadgeRect(index: number, bounds: Frame, badgeSize: number): Frame {
  const center = screenNoteBadgeCenter(index, bounds, badgeSize);
  return {
    x: center.x - badgeSize / 2,
    y: center.y - badgeSize / 2,
    width: badgeSize,
    height: badgeSize,
  };
}

/** Closest point on segment `(a, b)` to `point`. */
export function nearestOnSegment(point: Point, a: Point, b: Point): Point {
  const dx = b.x - a.x;
  const dy = b.y - a.y;
  const lengthSq = dx * dx + dy * dy;
  if (lengthSq === 0) return a;
  const t = Math.min(Math.max(((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSq, 0), 1);
  return { x: a.x + t * dx, y: a.y + t * dy };
}

/** Closest point anywhere along `strokes` to `point`, or `undefined` when empty. */
export function nearestPointOnStrokes(
  strokes: readonly Stroke[],
  point: Point,
): Point | undefined {
  let best: Point | undefined;
  let bestDistSq = Number.POSITIVE_INFINITY;
  for (const stroke of strokes) {
    if (stroke.length === 1) {
      const only = stroke[0]!;
      const distSq = (only.x - point.x) ** 2 + (only.y - point.y) ** 2;
      if (distSq < bestDistSq) {
        bestDistSq = distSq;
        best = only;
      }
      continue;
    }
    for (let i = 1; i < stroke.length; i += 1) {
      const candidate = nearestOnSegment(point, stroke[i - 1]!, stroke[i]!);
      const distSq = (candidate.x - point.x) ** 2 + (candidate.y - point.y) ** 2;
      if (distSq < bestDistSq) {
        bestDistSq = distSq;
        best = candidate;
      }
    }
  }
  return best;
}

/** Point on `strokes` furthest toward `side`, breaking ties by proximity to `preferredY` then smaller `y`. */
export function extremePointOnStrokes(
  strokes: readonly Stroke[],
  side: "left" | "right",
  preferredY: number,
): Point | undefined {
  let best: Point | undefined;
  for (const stroke of strokes) {
    for (const point of stroke) {
      if (!best) {
        best = point;
        continue;
      }
      const betterX = side === "left" ? point.x < best.x : point.x > best.x;
      if (betterX) {
        best = point;
      } else if (point.x === best.x) {
        const dPoint = Math.abs(point.y - preferredY);
        const dBest = Math.abs(best.y - preferredY);
        if (dPoint < dBest || (dPoint === dBest && point.y < best.y)) best = point;
      }
    }
  }
  return best;
}

/** Candidate points along `strokes` (all vertices plus points spaced every `step` points along long segments). */
export function strokeSamplePoints(strokes: readonly Stroke[], step = 24): Point[] {
  const samples: Point[] = [];
  for (const stroke of strokes) {
    for (let i = 0; i < stroke.length; i += 1) {
      const curr = stroke[i]!;
      samples.push(curr);
      if (i + 1 < stroke.length) {
        const next = stroke[i + 1]!;
        const dist = Math.hypot(next.x - curr.x, next.y - curr.y);
        if (dist > step) {
          const count = Math.floor(dist / step);
          for (let k = 1; k <= count; k += 1) {
            const t = k / (count + 1);
            samples.push({ x: curr.x + (next.x - curr.x) * t, y: curr.y + (next.y - curr.y) * t });
          }
        }
      }
    }
  }
  return samples;
}

/** Clamps a badge center into `bounds` and returns its square badge frame. */
export function badgeRectAt(point: Point, bounds: Frame, badgeSize: number): Frame {
  const inset = badgeSize / 2 + 2;
  const cx = clamp(point.x, bounds.x + inset, bounds.x + bounds.width - inset);
  const cy = clamp(point.y, bounds.y + inset, bounds.y + bounds.height - inset);
  return {
    x: cx - badgeSize / 2,
    y: cy - badgeSize / 2,
    width: badgeSize,
    height: badgeSize,
  };
}

export function strokesEqual(a: readonly Stroke[], b: readonly Stroke[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i += 1) {
    const sa = a[i]!;
    const sb = b[i]!;
    if (sa.length !== sb.length) return false;
    for (let j = 0; j < sa.length; j += 1) {
      if (!samePoint(sa[j]!, sb[j]!)) return false;
    }
  }
  return true;
}

export function cloneStrokes(strokes: readonly Stroke[]): Stroke[] {
  return strokes.map((stroke) => stroke.map((point) => ({ x: point.x, y: point.y })));
}
