import { expect, test } from "bun:test";
import fixture from "../../../../spec/fixtures/capture.json";
import {
  Annotations,
  buildTree,
  captureRange,
  crop,
  cut,
  describe,
  formatStroke,
  hitTest,
  place,
  report,
  reportJSON,
  Session,
  similar,
  simplifyStroke,
  strokePath,
  tag,
  taskTitle,
  title,
  type Capture,
  type Node,
  type RawScene,
} from "./index.ts";

const frame = (x: number, y: number, width: number, height: number) => ({ x, y, width, height });
const size = { width: 400, height: 800 };
const screenLayer = { name: "Screen", frame: frame(0, 0, 400, 800) };

function captureOf(scene: RawScene): Capture {
  return {
    date: new Date("2026-05-01T12:00:00.250Z"),
    size: scene.size,
    visible: frame(0, 0, 400, 800),
    nodes: buildTree(scene),
    environment: [{ name: "App", value: "Demo" }],
    context: [{ name: "Store", value: "Store(count: 2)" }],
  };
}

const outline = (capture: Capture) =>
  capture.nodes.map(
    (node) =>
      `${node.id} ${node.parent ?? "-"} L${node.layer} ${title(node)} @${node.frame.x},${node.frame.y}`,
  );

const rowScene = (): RawScene => ({
  size,
  layers: [screenLayer],
  nodes: [
    {
      parent: null,
      layer: 0,
      kind: "component",
      name: "Row",
      frame: frame(0, 200, 400, 60),
      source: "src/Row.svelte:200",
    },
    {
      parent: 0,
      layer: 0,
      kind: "element",
      name: "Text",
      label: "Milk",
      frame: frame(16, 210, 200, 40),
    },
    {
      parent: 0,
      layer: 0,
      kind: "element",
      name: "Button",
      label: "Delete",
      frame: frame(340, 210, 40, 40),
    },
  ],
});

test("nodes are numbered depth-first in reading order whatever order the page listed them in", () => {
  const scene: RawScene = {
    size,
    layers: [screenLayer],
    nodes: [
      {
        parent: null,
        layer: 0,
        kind: "component",
        name: "Footer",
        frame: frame(0, 700, 400, 44),
        source: "a:1",
      },
      {
        parent: null,
        layer: 0,
        kind: "component",
        name: "List",
        frame: frame(0, 100, 400, 500),
        source: "a:2",
      },
      {
        parent: 1,
        layer: 0,
        kind: "element",
        name: "Button",
        label: "Info",
        frame: frame(360, 110, 24, 24),
      },
      {
        parent: 1,
        layer: 0,
        kind: "element",
        name: "Button",
        label: "Done",
        frame: frame(10, 110, 24, 24),
      },
      {
        parent: 0,
        layer: 0,
        kind: "element",
        name: "Text",
        label: "3 items",
        frame: frame(16, 710, 100, 24),
      },
    ],
  };
  expect(outline(captureOf(scene))).toEqual([
    "0 - L0 Screen @0,0",
    "1 0 L0 List @0,100",
    '2 1 L0 Button "Done" @10,110',
    '3 1 L0 Button "Info" @360,110',
    "4 0 L0 Footer @0,700",
    '5 4 L0 Text "3 items" @16,710',
  ]);
});

test("a dialog leaves out only what it completely covers, and taps on it stay inside it", () => {
  const scene: RawScene = {
    size,
    layers: [screenLayer, { name: "Dialog", frame: frame(0, 400, 400, 400) }],
    nodes: [
      {
        parent: null,
        layer: 0,
        kind: "component",
        name: "ListScreen",
        frame: frame(0, 0, 400, 800),
        source: "a:1",
      },
      {
        parent: 0,
        layer: 0,
        kind: "element",
        name: "Button",
        label: "Top",
        frame: frame(10, 100, 100, 40),
      },
      {
        parent: 0,
        layer: 0,
        kind: "element",
        name: "Button",
        label: "Half",
        frame: frame(10, 380, 100, 40),
      },
      {
        parent: 0,
        layer: 0,
        kind: "element",
        name: "Button",
        label: "Hidden",
        frame: frame(10, 500, 100, 40),
      },
      {
        parent: null,
        layer: 1,
        kind: "component",
        name: "EditDialog",
        frame: frame(0, 400, 400, 400),
        source: "a:9",
      },
      {
        parent: 4,
        layer: 1,
        kind: "element",
        name: "Button",
        label: "Save",
        frame: frame(300, 410, 80, 36),
      },
    ],
  };
  const result = captureOf(scene);
  expect(outline(result)).toEqual([
    "0 - L0 Screen @0,0",
    "1 0 L0 ListScreen @0,0",
    '2 1 L0 Button "Top" @10,100',
    '3 1 L0 Button "Half" @10,380',
    "4 0 L1 Dialog @0,400",
    "5 4 L1 EditDialog @0,400",
    '6 5 L1 Button "Save" @300,410',
  ]);
  expect(title(result.nodes[hitTest(result, { x: 50, y: 410 })]!)).toBe("EditDialog");
  expect(title(result.nodes[hitTest(result, { x: 50, y: 390 })]!)).toBe('Button "Half"');
});

test("children of a node that is left out move to the nearest node that stays, and frames are clipped", () => {
  const scene: RawScene = {
    size,
    layers: [screenLayer],
    nodes: [
      {
        parent: null,
        layer: 0,
        kind: "component",
        name: "Page",
        frame: frame(0, 0, 400, 2000),
        source: "a:1",
      },
      {
        parent: 0,
        layer: 0,
        kind: "component",
        name: "Collapsed",
        frame: frame(0, 100, 0, 0),
        source: "a:2",
      },
      {
        parent: 1,
        layer: 0,
        kind: "element",
        name: "Text",
        label: "Kept",
        frame: frame(-20, 100, 100, 20),
      },
      {
        parent: 0,
        layer: 0,
        kind: "element",
        name: "Text",
        label: "Below",
        frame: frame(0, 900, 100, 20),
      },
      {
        parent: 0,
        layer: 0,
        kind: "element",
        name: "Text",
        label: "Broken",
        frame: frame(0, Number.NaN, 100, 20),
      },
    ],
  };
  const result = captureOf(scene);
  expect(outline(result)).toEqual([
    "0 - L0 Screen @0,0",
    "1 0 L0 Page @0,0",
    '2 1 L0 Text "Kept" @0,100',
  ]);
  expect(result.nodes[1]!.frame).toEqual(frame(0, 0, 400, 800));
  expect(result.nodes[2]!.frame).toEqual(frame(0, 100, 80, 20));
});

test("the JSON export holds the items and the whole tree with sorted keys", () => {
  const scene: RawScene = {
    size,
    layers: [screenLayer],
    nodes: [
      {
        parent: null,
        layer: 0,
        kind: "component",
        name: "ListScreen",
        frame: frame(0, 100, 400, 600),
        source: "src/ListScreen.svelte:100",
        data: "filter: open",
      },
      {
        parent: 0,
        layer: 0,
        kind: "element",
        name: "Button",
        label: "Mark done",
        frame: frame(20, 210.25, 24, 24),
        source: "src/ListScreen.svelte:104",
      },
    ],
  };
  const result = captureOf(scene);
  const annotations = new Annotations();
  annotations.submit("Make it bigger", hitTest(result, { x: 30, y: 220 }));
  const json = reportJSON(result, annotations);
  expect(JSON.parse(json)).toEqual({
    app: "Demo",
    captured: "2026-05-01T12:00:00Z",
    size: { width: 400, height: 800 },
    visible: { x: 0, y: 0, width: 400, height: 800 },
    environment: [{ name: "App", value: "Demo" }],
    items: [
      {
        number: 1,
        text: "Make it bigger",
        target: 2,
        title: 'Button "Mark done"',
        path: [0, 1, 2],
        code: "src/ListScreen.svelte:104",
      },
    ],
    references: [],
    context: [{ name: "Store", value: "Store(count: 2)" }],
    nodes: [
      {
        id: 0,
        layer: 0,
        kind: "screen",
        name: "Screen",
        frame: { x: 0, y: 0, width: 400, height: 800 },
      },
      {
        id: 1,
        parent: 0,
        layer: 0,
        kind: "component",
        name: "ListScreen",
        frame: { x: 0, y: 100, width: 400, height: 600 },
        source: "src/ListScreen.svelte:100",
        data: "filter: open",
      },
      {
        id: 2,
        parent: 1,
        layer: 0,
        kind: "element",
        name: "Button",
        label: "Mark done",
        frame: { x: 20, y: 210.3, width: 24, height: 24 },
        source: "src/ListScreen.svelte:104",
      },
    ],
  });
  expect(json.slice(0, 40)).toBe('{\n  "app": "Demo",\n  "captured": "2026-0');
  expect(Object.keys(JSON.parse(json))).toEqual([
    "app",
    "captured",
    "context",
    "environment",
    "items",
    "nodes",
    "references",
    "size",
    "visible",
  ]);
});

test("unshared items are the ones no completed share included", () => {
  const session = new Session(captureOf(rowScene()));
  for (const [x, text] of [
    [50, "Bigger title"],
    [350, "Wrong color"],
  ] as const) {
    session.pick({ x, y: 220 });
    session.text = text;
    session.submit();
  }
  expect(session.unshared.map((item) => item.text)).toEqual(["Bigger title", "Wrong color"]);
  session.markShared(session.items);
  session.remove(session.items[1]!.id);
  session.pick({ x: 350, y: 220 });
  session.text = "Typo";
  session.submit();
  session.pick({ x: 50, y: 220 });
  session.text = "Huge title";
  session.submit();
  expect(session.unshared.map((item) => item.text)).toEqual(["Typo"]);
  expect(session.items.map((item) => item.text)).toEqual(["Huge title", "Typo"]);
});

test("discarding in the field removes the item being edited with its unsaved changes, or else clears the draft", () => {
  const session = new Session(captureOf(rowScene()));
  session.pick({ x: 50, y: 220 });
  session.text = "Too empty";
  session.submit();
  session.pick({ x: 50, y: 220 });
  session.text = "Far too empty";
  session.discard();
  expect(session.items).toEqual([]);
  session.pick({ x: 50, y: 220 });
  session.text = "Empty";
  session.submit();
  session.pick({ x: 50, y: 220 });
  expect(session.text).toBe("Empty");
  session.pick({ x: 350, y: 220 });
  session.text = "Wrong color";
  session.addStroke([
    { x: 10, y: 10 },
    { x: 40, y: 10 },
  ]);
  session.discard();
  expect(session.text).toBe("");
  expect(session.strokes).toEqual([]);
  expect(session.items.map((item) => item.text)).toEqual(["Empty"]);
});

test("draw mode ignores taps outside referencing, supports multiple screen drawings, and keeps draft strokes separate from edited items", () => {
  const session = new Session(captureOf(rowScene()));
  session.mode = "draw";
  // Tap in Draw mode does not move the target.
  session.pick({ x: 50, y: 220 });
  expect(session.target.id).toBe(0);

  // First stroke reserves #1 so an `@` reference typed afterward takes #2.
  expect(
    session.addStroke([
      { x: 10, y: 10 },
      { x: 11, y: 11 },
    ]),
  ).toBe(false);
  expect(
    session.addStroke([
      { x: 20, y: 30 },
      { x: 120, y: 30 },
    ]),
  ).toBe(true);
  expect(session.activeColorIndex).toBe(0);
  expect(session.isTyping).toBe(true);
  // A drawing needs no text.
  expect(session.canSubmit).toBe(true);

  // Typing `@` temporarily allows picking references even in Draw mode.
  session.text = "Move @";
  session.pick({ x: 350, y: 220 });
  session.insertReference();
  session.text += "here";
  expect(session.canSubmit).toBe(true);
  session.submit();

  // Mode stays sticky in Draw and target returns to a fresh Screen draft (not editing #1).
  expect(session.mode).toBe("draw");
  expect(session.editing).toBeUndefined();
  expect(session.items.map((item) => [item.number, item.target, item.strokes.length])).toEqual([
    [1, 0, 1],
  ]);

  // Second pure drawing gets its own number (#3) and never overwrites #1.
  session.addStroke([
    { x: 20, y: 80 },
    { x: 80, y: 140 },
  ]);
  expect(session.activeColorIndex).toBe(2);
  session.text = "And align this";

  // Visiting #1 hides the paused draft strokes and edits #1's own strokes; unsaved edits drop on leaving.
  const firstId = session.items[0]!.id;
  session.editItem(firstId);
  expect(session.editing?.id).toBe(firstId);
  expect(session.strokes).toHaveLength(1);
  session.addStroke([
    { x: 10, y: 50 },
    { x: 60, y: 50 },
  ]);
  expect(session.canSubmit).toBe(true);
  expect(session.undoStroke()).toBe(true);
  expect(session.canSubmit).toBe(false);
  session.addStroke([
    { x: 10, y: 50 },
    { x: 60, y: 50 },
  ]);
  session.select(0);
  expect(session.items[0]!.strokes).toHaveLength(1);
  // Paused draft text and strokes survive intact.
  expect(session.text).toBe("And align this");
  expect(session.strokes).toHaveLength(1);
  session.submit();
  expect(session.items.map((item) => [item.number, item.target, item.strokes.length])).toEqual([
    [1, 0, 1],
    [3, 0, 1],
  ]);
});

test("after Draw in `@` mode, the first stroke writes a drawing reference's token, later strokes extend it until the text changes, and undoing its only stroke brings the `@` back", () => {
  const session = new Session(captureOf(rowScene()));
  session.pick({ x: 50, y: 220 });
  session.text = "Move it @";
  session.drawReference(true);
  expect(session.isDrawing).toBe(true);
  session.pick({ x: 350, y: 220 });
  expect(session.referenceTarget).toBeUndefined();
  // The new item holds #1, so the drawing is #2.
  expect(session.drawColorIndex).toBe(1);

  session.addStroke([
    { x: 20, y: 30 },
    { x: 120, y: 30 },
  ]);
  expect(session.text).toBe("Move it @2_Drawing ");
  session.addStroke([
    { x: 120, y: 30 },
    { x: 110, y: 40 },
  ]);
  expect(session.strokes).toEqual([]);
  expect(session.drawingReference?.strokes).toHaveLength(2);

  session.undoStroke();
  session.undoStroke();
  expect(session.text).toBe("Move it @");
  expect(session.drawingReference).toBeUndefined();
  expect(session.isDrawingReference).toBe(true);

  session.addStroke([
    { x: 20, y: 30 },
    { x: 120, y: 30 },
  ]);
  expect(session.text).toBe("Move it @2_Drawing ");
  session.text += "here";
  expect(session.isDrawing).toBe(false);
  session.submit();
  const exported = JSON.parse(session.json);
  expect(exported.items.map((item: { number: number }) => item.number)).toEqual([1]);
  expect(exported.references).toEqual([
    {
      number: 2,
      token: "@2_Drawing",
      target: 0,
      title: "Screen",
      path: [0],
      strokes: ["20,30 120,30"],
    },
  ]);

  // A tap on the screen itself still references the screen node, not the drawing on it. The new item holds #3.
  session.text = "@";
  session.pick({ x: 390, y: 790 });
  session.insertReference();
  expect(session.text).toBe("@4_Screen ");
});

test("multiple text-only screen notes get distinct numbers and edit independently by id", () => {
  const session = new Session(captureOf(rowScene()));
  session.text = "Overall contrast is low";
  session.submit();
  expect(session.editing).toBeUndefined();
  session.text = "Header spacing feels tight";
  session.submit();
  expect(session.items.map((item) => [item.number, item.target, item.text])).toEqual([
    [1, 0, "Overall contrast is low"],
    [2, 0, "Header spacing feels tight"],
  ]);
  session.editItem(session.items[0]!.id);
  session.text = "Overall contrast is much too low";
  session.submit();
  expect(session.items.map((item) => [item.number, item.target, item.text])).toEqual([
    [1, 0, "Overall contrast is much too low"],
    [2, 0, "Header spacing feels tight"],
  ]);
});

test("a new item holds its number before the nodes it references, and an edit references after the last number", () => {
  const session = new Session(captureOf(rowScene()));
  session.pick({ x: 50, y: 220 });
  session.text = "Align with @";
  session.pick({ x: 350, y: 220 });
  session.insertReference();
  session.submit();
  session.pick({ x: 350, y: 220 });
  session.text = "Smaller";
  session.submit();
  const [milk, remove] = session.items.map((item) => item.target);
  expect([session.colorIndex(milk!), session.colorIndex(remove!)]).toEqual([0, 1]);
  expect(
    session.annotations
      .segments(session.items[0]!.text)
      .map((segment) => [segment.text, segment.reference ? tag(segment.reference) : ""]),
  ).toEqual([
    ["Align with ", ""],
    ["@2_Button", "@2"],
  ]);
  expect(JSON.parse(session.json).references).toEqual([
    {
      number: 2,
      token: "@2_Button",
      target: 3,
      title: 'Button "Delete"',
      path: [0, 1, 3],
      code: "src/Row.svelte:200",
    },
  ]);
  expect(JSON.parse(session.json).items.map((item: { number: number }) => item.number)).toEqual([
    1, 2,
  ]);

  session.pick({ x: 50, y: 220 });
  session.text += " and @";
  session.pick({ x: 100, y: 255 });
  session.insertReference();
  session.submit();
  expect(session.items[0]!.text).toBe("Align with @2_Button and @3_Row");

  session.remove(session.items[1]!.id);
  session.pick({ x: 50, y: 300 });
  session.text = "Too empty";
  session.submit();
  expect(JSON.parse(session.json).items.map((item: { number: number }) => item.number)).toEqual([
    1, 4,
  ]);
});

class Entry {
  kg = 72.57477920000001;
  note: string | null = null;
  onTap = () => {};
}

class Counter {
  #count = 2;
  get count() {
    return this.#count;
  }
  increment() {
    this.#count += 1;
  }
}

test("a plain object at the top level reads as one line per property", () => {
  expect(describe({ title: "Milk", isDone: true, due: undefined, onTap: () => {} })).toBe(
    "title: Milk\nisDone: true\ndue: undefined",
  );
  expect(describe("Milk")).toBe("Milk");
  expect(describe({})).toBeUndefined();
  expect(describe(() => {})).toBeUndefined();
});

test("nested values read like code and leave out functions", () => {
  expect(
    describe({
      entry: new Entry(),
      tags: ["a", "b"],
      size: { width: 0.12345, height: 60 },
      seen: new Map([["milk", 1]]),
      when: new Date("2026-05-01T12:00:00Z"),
      store: new Counter(),
      tiny: 1.23e-16,
      weight: { toFeedback: () => 181.6 },
    }),
  ).toBe(
    [
      "entry: Entry(kg: 72.575, note: null)",
      'tags: ["a", "b"]',
      "size: {width: 0.123, height: 60}",
      'seen: ["milk": 1]',
      "when: 2026-05-01T12:00:00.000Z",
      "store: Counter(count: 2)",
      "tiny: 1.23e-16",
      "weight: 181.6",
    ].join("\n"),
  );
});

test("nesting stops after 3 levels, lists after 10 elements, and the whole description at 1,500 characters", () => {
  const deep = { a: { b: { c: { d: { e: 1 } } }, list: [[["x"]]] } };
  expect(describe(deep)).toBe("a: {b: {c: {d: {…}}}, list: [[[…]]]}");
  expect(describe(deep, 8000)).toBe('a: {b: {c: {d: {e: 1}}}, list: [[["x"]]]}');
  expect(describe({ n: Array.from({ length: 12 }, (_, index) => index) })).toBe(
    "n: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, … 2 more]",
  );
  const long = describe({ text: "x".repeat(2000) })!;
  expect(long.length).toBe(1500 + "… (truncated)".length);
  expect(long.endsWith("x… (truncated)")).toBe(true);
});

test("only the elements that are shown are read", () => {
  const entries = Array.from({ length: 5000 }, (_, index) => index);
  const unreadable = [...entries];
  Object.defineProperty(unreadable, 10, {
    get() {
      throw new Error("read past the limit");
    },
  });
  const shown = "[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, … 4990 more]";
  expect(describe({ n: unreadable })).toBe(`n: ${shown}`);
  expect(describe({ n: new Set(entries) })).toBe(`n: ${shown}`);
  expect(describe({ n: new Map(entries.map((entry) => [entry, entry])) })).toBe(
    "n: [0: 0, 1: 1, 2: 2, 3: 3, 4: 4, 5: 5, 6: 6, 7: 7, 8: 8, 9: 9, … 4990 more]",
  );
});

test("the shared fixture gives the same answers as on iOS", () => {
  const nodes = fixture.nodes as Node[];
  const capture: Capture = { ...fixture, nodes, date: new Date(fixture.captured) };
  const annotations = new Annotations();
  for (const step of fixture.annotate) {
    if (step.submit !== undefined) {
      const strokes = (step.strokes ?? []).map((stroke) =>
        stroke.map(([x, y]) => ({ x: x!, y: y! })),
      );
      annotations.submit(step.submit, step.on!, strokes);
    } else if (step.reserve) annotations.reserve();
    else if (step.drawing) annotations.drawing(step.drawing.map(([x, y]) => ({ x: x!, y: y! })));
    else annotations.reference(nodes[step.reference!]!);
  }
  const { expected } = fixture;

  expect(fixture.hitTests.map(([x, y]) => hitTest(capture, { x: x!, y: y! }))).toEqual(
    expected.hitTests,
  );
  expect(fixture.similar.map((id) => similar(capture, id))).toEqual(expected.similar);
  expect(nodes.map((node) => annotations.colorIndex(node.id))).toEqual(expected.colorIndexes);
  expect(
    annotations
      .segments(fixture.segments)
      .map((segment) => [segment.text, segment.reference?.number ?? 0]),
  ).toEqual(expected.segments);
  expect(JSON.parse(JSON.stringify(report(capture, annotations)))).toEqual(expected.report);
  expect(
    fixture.cards.map((cards) => {
      const { anchors: _, ...rest } = place(
        cards.targets,
        cards.heights,
        cards.screen,
        cards.environmentHeight,
        cards.viewport,
        cards.references,
        cards.extents ?? [],
      );
      return rest;
    }),
  ).toEqual(expected.cards);
  expect(
    fixture.strokes.map((case_) => {
      const simplified = simplifyStroke(case_.points.map(([x, y]) => ({ x: x!, y: y! })));
      const path = strokePath(simplified);
      return {
        simplified: simplified.map((point) => [point.x, point.y]),
        formatted: formatStroke(simplified),
        segments: (path?.segments ?? []).map((segment) =>
          segment.kind === "line"
            ? ["L", segment.to.x, segment.to.y]
            : ["Q", segment.control.x, segment.control.y, segment.to.x, segment.to.y],
        ),
      };
    }),
  ).toEqual(expected.strokes);
  expect(
    fixture.crops.map((case_) => crop(case_.marked, case_.nodes, case_.screen, case_.viewport)),
  ).toEqual(expected.crops);
  const name = taskTitle(capture, annotations.items);
  expect({
    placeholder: name.placeholder,
    prompt: name.prompt,
  }).toEqual(expected.taskTitle);
});

test("a pure drawing anchors its badge on the nearest unobstructed point of its strokes to its card", () => {
  // Drawn right-to-left on the left half of the screen: first point is at x=240, nearest point to left column is x=80.
  const stroke = [
    { x: 240, y: 260 },
    { x: 80, y: 260 },
  ];
  const layout = place(
    [frame(230, 250, 20, 20)],
    [60],
    { width: 600, height: 800 },
    100,
    800,
    [],
    [frame(80, 260, 160, 0)],
    [[stroke]],
  );
  expect(layout.cards[0]!.isLeft).toBe(true);
  // Badge center sits on (80, 260) in capture coords -> shot.x + 80 - 10, shot.y + 260 - 10.
  expect(layout.anchors[0]).toEqual({
    x: layout.shot.x + 70,
    y: layout.shot.y + 250,
    width: 20,
    height: 20,
  });

  // When a reference box covers the left end (80, 260), the anchor slides clear of that box onto the stroke.
  const blocked = place(
    [frame(230, 250, 20, 20)],
    [60],
    { width: 600, height: 800 },
    100,
    800,
    [frame(60, 240, 40, 40)],
    [frame(80, 260, 160, 0)],
    [[stroke]],
  );
  expect(blocked.cards[0]!.isLeft).toBe(false);
  // Choosing the right column connects cleanly to (240, 260) without crossing or overlapping the reference box.
  expect(blocked.anchors[0]).toEqual({
    x: blocked.shot.x + 230,
    y: blocked.shot.y + 250,
    width: 20,
    height: 20,
  });

  // Two side-by-side pure drawings blocking each other's single-column paths split across columns so neither curve crosses the other's strokes.
  const leftBar = [
    { x: 160, y: 120 },
    { x: 160, y: 420 },
  ];
  const rightBar = [
    { x: 360, y: 120 },
    { x: 360, y: 420 },
  ];
  const pair = place(
    [frame(150, 110, 20, 20), frame(350, 110, 20, 20)],
    [60, 60],
    { width: 600, height: 800 },
    100,
    800,
    [],
    [frame(160, 120, 0, 300), frame(360, 120, 0, 300)],
    [[leftBar], [rightBar]],
  );
  expect(pair.cards[0]!.isLeft).toBe(true);
  expect(pair.cards[1]!.isLeft).toBe(false);
  expect(pair.anchors[0]!.x).toBe(pair.shot.x + 150);
  expect(pair.anchors[1]!.x).toBe(pair.shot.x + 350);
});

test("a capped capture ends between two rows, as on iOS", () => {
  const rows = [frame(0, 100, 400, 80), frame(0, 180, 400, 80), frame(0, 260, 400, 80)];
  const texts = [frame(16, 270, 100, 20), frame(16, 300, 100, 20)];
  expect(cut(300, 120, [...rows, ...texts])).toBe(260);
  expect(cut(340, 120, [...rows, ...texts])).toBe(340);
  expect(cut(250, 190, rows)).toBeUndefined();
});

test("a page past the limit is captured from its top, or around the screen when scrolled deep, and ends between rows", () => {
  const rows = Array.from({ length: 300 }, (_, index) => frame(0, index * 75, 400, 75));
  expect(captureRange(3000, 800, 1500, 8000, rows)).toEqual({ top: 0, height: 3000 });
  expect(captureRange(20_000, 800, 3000, 8000, rows)).toEqual({ top: 0, height: 7950 });
  expect(captureRange(20_000, 800, 9000, 8000, rows)).toEqual({ top: 5400, height: 7950 });
  expect(captureRange(20_000, 800, 19_200, 8000, rows)).toEqual({ top: 12_000, height: 8000 });
});
