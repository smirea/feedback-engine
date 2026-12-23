<svelte:options css="injected" />

<script lang="ts">
  import { flushSync, tick, untrack } from "svelte";
  import {
    cards as metrics,
    drawingBadgeCenter,
    hitTest,
    nearestComponent,
    nearestSource,
    paletteColor,
    Problem,
    Session,
    strokeBounds,
    strokeCasingAlpha,
    strokeCasingWidth,
    strokeSVGPath,
    strokeWidth,
    tag,
    taskTitle,
    title,
    type Frame,
    type Point,
    type SavedWebhook,
    type Size,
  } from "../core/index.ts";
  import { editorLayout } from "../core/editorLayout.ts";
  import type { Screen } from "../dom/capture.ts";
  import { resetPageZoom } from "../dom/pageZoom.ts";
  import { openProcrastimatePopup, runOnLightClick } from "../dom/procrastimatePopup.ts";
  import {
    buildExport,
    canShare,
    copyExport,
    exportTitles,
    saveExport,
    shareExport,
    type Export,
    type ExportFormat,
  } from "../dom/share.ts";
  import { loadSavedWebhooks, storeSavedWebhooks } from "../dom/savedWebhooks.ts";
  import { savedDelivery, type Delivery } from "../dom/webhook.ts";
  import { destinations, pinnedDestinations, type Destination } from "./destinations.ts";
  import type { Engine } from "./engine.ts";
  import ProblemCard from "./ProblemCard.svelte";
  import Scrim from "./Scrim.svelte";
  import WebhookDialog from "./WebhookDialog.svelte";
  import WebhookSheet from "./WebhookSheet.svelte";

  let { engine, screen }: { engine: Engine; screen: Screen } = $props();

  // The host makes a new editor for each capture, so the first value is the only one.
  // svelte-ignore state_referenced_locally
  const { capture, failures } = screen;
  const session = new Session(capture);
  // svelte-ignore state_referenced_locally
  if (engine.pointed) session.pick(engine.pointed);
  if (failures[0]) {
    session.toast = {
      text: `Couldn’t attach ${failures.map((failure) => failure.name).join(", ")}`,
      problem: Problem.from(failures[0].error).with([{ label: "File", value: failures[0].name }]),
    };
  }
  const maxZoom = 4;

  /** `Session` is plain TypeScript, so every change to it goes through `act`, and everything drawn reads `view`. */
  let version = $state(0);
  const act = (change: () => void) => {
    const beforeEditing = session.editing?.id;
    const beforeTarget = session.target.id;
    change();
    if (session.editing?.id !== beforeEditing || session.target.id !== beforeTarget) {
      lastEdit = { kind: "text" };
    }
    version += 1;
  };
  const view = $derived.by(() => {
    void version;
    const path = session.path;
    const level = Math.min(session.level, path.length - 1);
    const target = session.target;
    const referencePath = session.referencePath;
    const referenceLevel = Math.min(session.referenceLevel, referencePath.length - 1);
    const editing = session.editing;
    const strokes = session.strokes;
    const screenBounds: Frame = {
      x: 0,
      y: 0,
      width: capture.size.width,
      height: capture.size.height,
    };
    let screenNotes = 0;
    return {
      path,
      level,
      target,
      parent: path[level + 1],
      child: level > 0 ? path[level - 1] : undefined,
      source: nearestSource(capture, target.id),
      data: target.data ?? nearestComponent(capture, target.id)?.data,
      similar: session.similar,
      mode: session.mode,
      isDrawing: session.isDrawing,
      drawsReference: session.isReferencing && session.drawsReference,
      drawingReference: session.drawingReference,
      strokes,
      undoable: session.undoableStrokes.length > 0,
      activeColor: paletteColor(session.activeColorIndex),
      drawColor: paletteColor(session.drawColorIndex),
      items: session.items.map((item) => {
        const currentStrokes = item.id === editing?.id ? strokes : item.strokes;
        const pureDrawing = item.target === 0 && item.strokes.length > 0;
        const screenNoteIndex = item.target === 0 && !pureDrawing ? screenNotes++ : -1;
        const badgeCenter = pureDrawing
          ? drawingBadgeCenter(currentStrokes, screenBounds, metrics.badge)
          : undefined;
        return {
          ...item,
          strokes: currentStrokes,
          pureDrawing,
          screenNoteIndex,
          badgeCenter,
          color: paletteColor(item.number - 1),
          title: title(capture.nodes[item.target]!),
        };
      }),
      references: session.visibleReferences.map((reference) => ({
        ...reference,
        color: paletteColor(reference.number - 1),
        bounds: strokeBounds(reference.strokes),
      })),
      editing,
      text: session.text,
      canSubmit: session.canSubmit,
      isReferencing: session.isReferencing,
      referenceTarget: session.referenceTarget,
      referenceParent: referencePath[referenceLevel + 1],
      referenceLevel,
      toast: session.toast,
    };
  });

  let dialog = $state<HTMLDialogElement>();
  let pane = $state<HTMLElement>();
  let canvasEl = $state<HTMLElement>();
  let sharp = $state<HTMLCanvasElement>();
  let liveCasing = $state<SVGPathElement>();
  let liveInk = $state<SVGPathElement>();
  let field = $state<HTMLTextAreaElement>();
  /** The editor's room inside the safe areas, without a keyboard. */
  let room = $state.raw<Size>({ width: innerWidth, height: innerHeight });
  /** The part of the editor above an on-screen keyboard, while one is up. */
  let shown = $state.raw<{ top: number; height: number }>();
  let zoom = $state(1);
  let hover = $state<number>();
  let showsInfo = $state(false);
  /** Keeps Cmd/Ctrl+Z scoped to strokes on the active item until the user types or switches items. */
  let lastEdit: { kind: "text" } | { kind: "stroke"; itemId: string | undefined } = {
    kind: "text",
  };
  let closing = false;
  /** Live freehand stroke kept outside Svelte reactivity for 120 Hz drawing. */
  let activeStroke:
    { pointerId: number; pointerType: string; points: Point[]; lastClient: Point } | undefined;
  /** Whether the list is open under the field. It starts closed, since it covers the picture. A column always shows it. */
  let showsItems = $state(false);
  let showsShare = $state(false);
  let popup = { cancel() {} };
  let posting = $state<Delivery>();

  $effect(() => () => popup.cancel());
  let saved = $state(loadSavedWebhooks());
  /** The dialog for a saved webhook, `webhook` unset for a new one. */
  let editing = $state<{ webhook?: SavedWebhook }>();
  const targets = $derived(destinations({ ...engine.options, saved }));
  let confirmsClose = $state(false);
  let pending = $state<{ format: ExportFormat; ready: Export }>();
  let failure = $state<{ title: string; problem: Problem }>();
  let busy = $state(false);

  const touch = matchMedia("(pointer: coarse)").matches;
  const press = touch ? "Tap" : "Click";
  /** Follows the window and never the panel, so the picture does not jump as the draft grows or a keyboard opens. */
  const layout = $derived(
    editorLayout(room, { width: capture.size.width, visibleHeight: capture.visible.height }),
  );
  /** A keyboard leaves no height for the field under the picture, so the field joins the column. */
  const fieldUnder = $derived(layout.fieldUnder && !shown);
  const fit = $derived(layout.scale);

  /** The header's width without its padding, in buttons: each is 44px wide with a 2px gap. */
  const headerButtons = $derived(((layout.columns ? layout.side : room.width) - 12) / 46);
  /** Close and Share come first. A pinned destination without room beside them stays in the Share menu. */
  const pinned = $derived(
    pinnedDestinations(targets, engine.options.pinned).slice(0, Math.floor(headerButtons - 2)),
  );
  const listed = $derived(targets.filter((target) => !pinned.includes(target)));

  /** Whether the row for an `@` is open. */
  const picking = $derived(view.isReferencing || !!view.drawingReference);
  /** A low window above a keyboard keeps the field and its buttons whole. The chain goes first, and Close last. */
  const hidesChain = $derived(!!shown && shown.height < (picking ? 215 : 168));
  const hidesHeader = $derived(!!shown && shown.height < (picking ? 177 : 130));
  const scale = $derived(fit * zoom);

  const box = (frame: Frame) =>
    `left:${frame.x * scale}px;top:${frame.y * scale}px;width:${Math.max(frame.width * scale, 4)}px;height:${Math.max(frame.height * scale, 4)}px`;

  $effect(() => {
    dialog?.showModal();
    // On a touch screen, focus would raise the keyboard over the screenshot before anything is picked.
    if (matchMedia("(pointer: fine)").matches) field?.focus();
    else dialog?.focus();
    if (dialog) resetPageZoom(dialog);
  });

  /**
   * Safari shrinks only the visual viewport for a keyboard, and other browsers can shrink the page itself, so the second
   * counts as a keyboard when just the height drops while a field has focus. The room keeps its height for as long, since
   * the page can shrink in several steps. When it turns meanwhile, its full height is unknown, so the keyboard counts as
   * up until the height grows by as much as one. An observer, because folding a phone passes through several window sizes, and a
   * `resize` event can come before the last of them is laid out.
   */
  $effect(() => {
    if (!dialog) return;
    const node = dialog;
    const root = node.getRootNode() as ShadowRoot;
    const viewport = visualViewport;
    let squeezed = false;
    let typing = false;
    /** The least height since the window turned with a keyboard up. */
    let turned: number | undefined;
    let leaving: ReturnType<typeof setTimeout> | undefined;
    const measure = () =>
      untrack(() => {
        const style = getComputedStyle(node);
        const inset = Number.parseFloat(style.paddingTop);
        const width =
          node.clientWidth -
          Number.parseFloat(style.paddingLeft) -
          Number.parseFloat(style.paddingRight);
        const height = node.clientHeight - inset;
        const shrunk = touch && typing && width === room.width && height < room.height;
        if (!typing) turned = undefined;
        else if (width !== room.width) turned = squeezed ? height : undefined;
        else if (turned !== undefined)
          turned = height - turned > 120 ? undefined : Math.min(turned, height);
        squeezed = turned !== undefined || (shrunk && room.height - height > 120);
        if (!shrunk && (width !== room.width || height !== room.height)) room = { width, height };
        // A page the user zoomed into has a small viewport and no keyboard.
        const covered =
          viewport &&
          Math.abs(viewport.scale - 1) < 0.01 &&
          node.clientHeight - viewport.height > 120;
        const next = covered
          ? { top: viewport.offsetTop, height: viewport.height - inset }
          : squeezed
            ? { top: 0, height }
            : undefined;
        if (next?.top !== shown?.top || next?.height !== shown?.height) shown = next;
      });
    const focus = (event: Event) => {
      if (!(event.target as Element).matches("input, textarea")) return;
      clearTimeout(leaving);
      typing = true;
      if (event.type === "focusin") return;
      // The keyboard still covers the page while it slides away.
      leaving = setTimeout(() => {
        typing = false;
        measure();
      }, 500);
    };
    typing = !!root.activeElement?.matches("input, textarea");
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(node);
    viewport?.addEventListener("resize", measure);
    viewport?.addEventListener("scroll", measure);
    root.addEventListener("focusin", focus);
    root.addEventListener("focusout", focus);
    return () => {
      clearTimeout(leaving);
      root.removeEventListener("focusin", focus);
      root.removeEventListener("focusout", focus);
      observer.disconnect();
      viewport?.removeEventListener("resize", measure);
      viewport?.removeEventListener("scroll", measure);
    };
  });

  /** Where the pane is scrolled to, in the capture's own pixels, so a new scale keeps the same part in view. */
  let seen: Point = { x: 0, y: capture.visible.y };
  $effect(() => {
    void fit;
    untrack(() => pane?.scrollTo({ left: seen.x * scale, top: seen.y * scale }));
  });

  /** Scrolls the least that brings the target into view, or the drawing of an item without one. */
  async function reveal() {
    await tick();
    const frame = view.target.kind === "screen" ? strokeBounds(view.strokes) : view.target.frame;
    if (!pane || !canvasEl || !frame) return;
    const margin = 16;
    const around = pane.getBoundingClientRect();
    const canvas = canvasEl.getBoundingClientRect();
    const by = (start: number, length: number, from: number, to: number) =>
      start < from + margin || length > to - from - margin * 2
        ? start - from - margin
        : Math.max(0, start + length - to + margin);
    pane.scrollBy({
      left: by(canvas.left + frame.x * scale, frame.width * scale, around.left, around.right),
      top: by(canvas.top + frame.y * scale, frame.height * scale, around.top, around.bottom),
      behavior: "smooth",
    });
  }

  $effect(() => {
    if (shown) untrack(() => void reveal());
  });

  /**
   * The base image has as many pixels as one canvas can hold, which a zoom or a tall capture can outgrow. Then the part
   * in view is drawn again from the picture at the screen's resolution, over the base image, once scrolling settles
   * into a frame. A zoom hides it at once, since its place and scale no longer match.
   */
  let sharpening = 0;
  function sharpen() {
    cancelAnimationFrame(sharpening);
    sharpening = requestAnimationFrame(() => {
      const canvas = sharp;
      if (!pane || !canvas) return;
      const ratio = devicePixelRatio;
      if (scale * ratio <= screen.image.width / capture.size.width + 0.01) {
        canvas.hidden = true;
        return;
      }
      const shown = pane.getBoundingClientRect();
      const whole = canvas.parentElement!.getBoundingClientRect();
      const left = Math.floor(Math.max(0, shown.left - whole.left));
      const top = Math.floor(Math.max(0, shown.top - whole.top));
      const width = Math.ceil(Math.min(whole.width, shown.right - whole.left)) - left;
      const height = Math.ceil(Math.min(whole.height, shown.bottom - whole.top)) - top;
      if (width <= 0 || height <= 0) {
        canvas.hidden = true;
        return;
      }
      canvas.width = Math.round(width * ratio);
      canvas.height = Math.round(height * ratio);
      canvas.style.cssText = `left:${left}px;top:${top}px;width:${width}px;height:${height}px`;
      screen.picture.draw(
        canvas.getContext("2d")!,
        { x: left / scale, y: top / scale, width: width / scale, height: height / scale },
        { x: 0, y: 0 },
        scale * ratio,
      );
      canvas.hidden = false;
    });
  }

  $effect(() => {
    void scale;
    void layout;
    void shown;
    if (sharp) sharp.hidden = true;
    sharpen();
    return () => cancelAnimationFrame(sharpening);
  });

  $effect(() => {
    const toast = view.toast;
    if (!toast || toast.problem) return;
    const timer = setTimeout(
      () => act(() => (session.toast = undefined)),
      toast.link ? 5000 : 3000,
    );
    return () => clearTimeout(timer);
  });

  const pointAt = (event: MouseEvent) => {
    const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
    return { x: (event.clientX - rect.left) / scale, y: (event.clientY - rect.top) / scale };
  };

  const clampedPoint = (clientX: number, clientY: number): Point => {
    const rect = canvasEl!.getBoundingClientRect();
    return {
      x: Math.min(Math.max((clientX - rect.left) / scale, 0), capture.size.width),
      y: Math.min(Math.max((clientY - rect.top) / scale, 0), capture.size.height),
    };
  };

  function paintLive() {
    const d = activeStroke ? strokeSVGPath(activeStroke.points) : "";
    liveCasing?.setAttribute("d", d);
    liveInk?.setAttribute("d", d);
  }

  function cancelLiveStroke() {
    if (!activeStroke) return;
    try {
      canvasEl?.releasePointerCapture(activeStroke.pointerId);
    } catch {
      // Capture may already have been released.
    }
    activeStroke = undefined;
    paintLive();
  }

  $effect(() => {
    if (!view.isDrawing) cancelLiveStroke();
    else hover = undefined;
  });

  function zoomTo(next: number, center: { x: number; y: number }, previousCenter = center) {
    if (!pane) return;
    const before = canvasEl!.getBoundingClientRect();
    const x = (previousCenter.x - before.left) / scale;
    const y = (previousCenter.y - before.top) / scale;
    flushSync(() => (zoom = Math.min(maxZoom, Math.max(1, next))));
    const after = canvasEl!.getBoundingClientRect();
    pane.scrollBy({
      left: after.left + x * scale - center.x,
      top: after.top + y * scale - center.y,
    });
  }

  function wheel(event: WheelEvent) {
    if (!event.ctrlKey && !event.metaKey) return;
    event.preventDefault();
    zoomTo(zoom * Math.exp(-event.deltaY / 100), { x: event.clientX, y: event.clientY });
  }

  const touches = new Map<number, { x: number; y: number }>();
  let pinch: { distance: number; zoom: number; lastCenter: Point } | undefined;
  const spread = () => {
    const [a, b] = [...touches.values()];
    return {
      distance: Math.hypot(a!.x - b!.x, a!.y - b!.y),
      center: { x: (a!.x + b!.x) / 2, y: (a!.y + b!.y) / 2 },
    };
  };
  function pointer(event: PointerEvent) {
    if (event.pointerType !== "touch") return;
    if (event.type === "pointerup" || event.type === "pointercancel") {
      touches.delete(event.pointerId);
      pinch = undefined;
      return;
    }
    touches.set(event.pointerId, { x: event.clientX, y: event.clientY });
    if (touches.size >= 2 && activeStroke?.pointerType === "touch") cancelLiveStroke();
    if (touches.size !== 2) return;
    const { distance, center } = spread();
    pinch ??= { distance, zoom, lastCenter: center };
    const previousCenter = pinch.lastCenter;
    pinch.lastCenter = center;
    zoomTo(pinch.zoom * (distance / pinch.distance), center, previousCenter);
  }

  function appendLivePoint(point: Point, force = false) {
    if (!activeStroke) return;
    const last = activeStroke.points.at(-1);
    if (!last) {
      activeStroke.points.push(point);
      return;
    }
    if (force) {
      if (last.x !== point.x || last.y !== point.y) activeStroke.points.push(point);
      return;
    }
    if (Math.hypot(point.x - last.x, point.y - last.y) >= 1.5) activeStroke.points.push(point);
  }

  function canvasPointerDown(event: PointerEvent) {
    if (!view.isDrawing) return;
    if (event.pointerType === "mouse" && event.button !== 0) return;
    if (activeStroke && activeStroke.pointerType !== "touch") return;
    if (event.pointerType === "touch" && touches.size >= 1) {
      cancelLiveStroke();
      return;
    }
    event.preventDefault();
    hover = undefined;
    canvasEl?.setPointerCapture(event.pointerId);
    const point = clampedPoint(event.clientX, event.clientY);
    activeStroke = {
      pointerId: event.pointerId,
      pointerType: event.pointerType,
      points: [point],
      lastClient: { x: event.clientX, y: event.clientY },
    };
    paintLive();
  }

  function canvasPointerMove(event: PointerEvent) {
    if (activeStroke && activeStroke.pointerId === event.pointerId) {
      const coalesced = event.getCoalescedEvents?.();
      const samples = coalesced?.length ? coalesced : [event];
      for (const sample of samples) appendLivePoint(clampedPoint(sample.clientX, sample.clientY));
      activeStroke.lastClient = { x: event.clientX, y: event.clientY };
      paintLive();
      return;
    }
    if (!view.isDrawing && event.pointerType !== "touch") {
      hover = hitTest(capture, pointAt(event));
    } else {
      hover = undefined;
    }
  }

  function canvasPointerEnd(event: PointerEvent) {
    if (!activeStroke || activeStroke.pointerId !== event.pointerId) return;
    if (event.type === "pointerup")
      appendLivePoint(clampedPoint(event.clientX, event.clientY), true);
    const points = activeStroke.points;
    const commit = event.type === "pointerup";
    cancelLiveStroke();
    if (commit) {
      act(() => {
        if (session.addStroke(points)) {
          lastEdit = { kind: "stroke", itemId: session.editing?.id };
        }
      });
    }
  }

  function handlePaneScroll() {
    seen = { x: pane!.scrollLeft / scale, y: pane!.scrollTop / scale };
    sharpen();
    if (activeStroke && activeStroke.pointerType === "mouse") {
      appendLivePoint(clampedPoint(activeStroke.lastClient.x, activeStroke.lastClient.y));
      paintLive();
    }
  }

  function submit() {
    lastEdit = { kind: "text" };
    act(() => session.submit());
  }

  function closeEditor() {
    closing = true;
    engine.close();
  }

  function keydown(event: KeyboardEvent) {
    if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
      event.preventDefault();
      if (view.isReferencing && view.referenceTarget) act(() => session.insertReference());
      else if (view.canSubmit) submit();
    }
  }

  function handleDialogKeydown(event: KeyboardEvent) {
    if (event.key === "Escape") {
      event.preventDefault();
      requestClose(true);
      return;
    }
    if (editing || pending || posting || confirmsClose || failure) return;
    if (
      (event.metaKey || event.ctrlKey) &&
      !event.shiftKey &&
      !event.altKey &&
      event.key.toLowerCase() === "z" &&
      lastEdit.kind === "stroke" &&
      lastEdit.itemId === session.editing?.id &&
      session.undoableStrokes.length > 0
    ) {
      event.preventDefault();
      act(() => {
        session.undoStroke();
      });
    }
  }

  function requestClose(fromEscape = false) {
    // The error is drawn over the other sheets, so it is the one to leave first.
    if (failure) {
      failure = undefined;
    } else if (confirmsClose) {
      confirmsClose = false;
    } else if (showsInfo || showsShare || posting || pending || editing) {
      showsInfo = showsShare = false;
      posting = pending = editing = undefined;
    } else if (fromEscape && session.drawingReference) {
      act(() => session.finishDrawingReference());
    } else if (fromEscape && session.isReferencing && session.drawsReference) {
      act(() => session.drawReference(false));
    } else if (fromEscape && session.mode === "draw") {
      act(() => {
        session.mode = "select";
      });
    } else if (session.isTyping || session.unshared.length) {
      confirmsClose = true;
    } else {
      closeEditor();
    }
  }

  function send(destination: Destination, event?: MouseEvent) {
    showsShare = false;
    if (destination.kind === "procrastimate") {
      const config = engine.options.procrastimate;
      if (!config) return;
      runOnLightClick(event, () => {
        popup.cancel();
        const items = [...session.items];
        const names = taskTitle(session.capture, items);
        try {
          popup = openProcrastimatePopup({
            config,
            title: names.placeholder,
            titleSuggestion: names.suggestion,
            app: engine.options.app ?? (document.title.trim() || undefined),
            screen,
            annotations: session.annotations,
            report: session.compactJSON,
            onposted: ({ destination: where, url }) => {
              act(() => {
                session.markShared(items);
                session.toast = { text: `Added to ${where} in ProcrastiMate`, link: url };
              });
            },
            onerror: (problem) => {
              act(() => {
                session.toast = { text: "Couldn’t open ProcrastiMate", problem };
              });
            },
          });
        } catch (error) {
          act(() => {
            session.toast = { text: "Couldn’t open ProcrastiMate", problem: Problem.from(error) };
          });
        }
      });
    } else if (destination.kind === "saved") edit(destination.saved);
    else posting = destination.delivery;
  }

  function edit(webhook?: SavedWebhook) {
    showsShare = false;
    editing = { webhook };
  }

  /** Stores the list and returns why it could not, for the dialog to show. */
  function keep(list: SavedWebhook[]) {
    try {
      storeSavedWebhooks(list);
    } catch (error) {
      return `This browser did not keep the webhook: ${(error as Error).message}`;
    }
    saved = list;
    editing = undefined;
  }

  /** A new webhook is only saved. An edited one is saved and the feedback goes to it, since choosing it opened the form. */
  function submitWebhook(webhook: SavedWebhook) {
    const isNew = !saved.some((other) => other.id === webhook.id);
    const failure = keep(
      isNew
        ? [...saved, webhook]
        : saved.map((other) => (other.id === webhook.id ? webhook : other)),
    );
    if (!failure && !isNew) posting = savedDelivery(webhook);
    return failure;
  }

  async function choose(format: ExportFormat) {
    showsShare = false;
    busy = true;
    try {
      const ready = await buildExport(screen, session.annotations, format);
      engine.lastExport = [{ name: ready.file.name, blob: ready.file }];
      pending = { format, ready };
    } finally {
      busy = false;
    }
  }

  async function finish(action: "copy" | "save" | "share") {
    if (!pending) return;
    const { ready } = pending;
    const items = [...session.items];
    try {
      if (action === "copy") await copyExport(ready);
      else if (action === "save") saveExport(ready);
      else if (!(await shareExport(ready))) return;
    } catch (error) {
      act(() => (session.toast = { text: `Could not ${action}`, problem: Problem.from(error) }));
      return;
    }
    pending = undefined;
    act(() => {
      session.markShared(items);
      session.toast = {
        text:
          action === "copy" ? "Copied" : action === "save" ? `Saved ${ready.file.name}` : "Shared",
      };
    });
  }

  const exportIcons: Record<ExportFormat, string> = {
    image: "M4 5h16v14H4zM4 16l5-5 4 4 2-2 5 5M15.5 9.5h.01",
    data: "M9 4C5 4 8 11 4 12c4 1 1 8 5 8M15 4c4 0 1 7 5 8-4 1-1 8-5 8",
    all: "M12 4l9 4.5-9 4.5-9-4.5zM3 13l9 4.5 9-4.5",
  };
  const count = (items: number) => (items === 1 ? "1 item" : `${items} items`);
</script>

<dialog
  bind:this={dialog}
  class="editor"
  style={shown && `--shown-top:${shown.top}px;--shown-height:${shown.height}px`}
  aria-label="Feedback"
  onkeydown={handleDialogKeydown}
  onpointerdown={(event) => {
    const target = event.target as Element;
    if (showsInfo && !target.closest(".title")) showsInfo = false;
    // The close button leaves the menu itself, as Escape does, instead of the editor behind it.
    if (showsShare && !target.closest(".menu, .close")) showsShare = false;
  }}
  oncancel={(event) => {
    event.preventDefault();
    requestClose(true);
  }}
  onclose={() => {
    if (!closing) {
      dialog?.showModal();
      requestClose(true);
    }
  }}
>
  <div
    class="window"
    class:columns={layout.columns}
    class:under={fieldUnder}
    class:keyboard={shown}
    class:chainless={hidesChain}
    class:headerless={hidesHeader}
    style="--side:{layout.side}px;--room:{shown?.height ?? room.height}px"
  >
    <header>
      <button
        type="button"
        class="nav close"
        aria-label="Close"
        title="Close"
        onclick={() => requestClose(false)}
      >
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18" /></svg>
      </button>
      <h1>{headerButtons - 2 - pinned.length > 1.8 ? "Feedback" : ""}</h1>
      <div class="menu">
        <button
          type="button"
          class="nav"
          aria-label="Share"
          aria-haspopup="menu"
          aria-expanded={showsShare}
          disabled={!view.items.length || busy}
          onclick={() => (showsShare = !showsShare)}
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path d="M12 15V4M8 8l4-4 4 4M5 12v7h14v-7" />
          </svg>
        </button>
        {#if showsShare}
          <div class="popup" role="menu">
            {#each listed as destination, index (index)}
              <button type="button" role="menuitem" onclick={(event) => send(destination, event)}>
                {#if destination.image}<img src={destination.image} alt="" />{/if}
                {destination.name}
              </button>
            {/each}
            {#if listed.length}<hr />{/if}
            {#each Object.entries(exportTitles) as [format, name] (format)}
              <button
                type="button"
                role="menuitem"
                onclick={() => void choose(format as ExportFormat)}
              >
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d={exportIcons[format as ExportFormat]} />
                </svg>
                {name}
              </button>
            {/each}
            <hr />
            <button type="button" role="menuitem" onclick={() => edit()}>
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 5v14M5 12h14" /></svg>
              New Webhook
            </button>
          </div>
        {/if}
      </div>
      {#each pinned as destination, index (index)}
        <button
          type="button"
          class="nav"
          aria-label={destination.name}
          title={destination.name}
          disabled={!view.items.length || busy}
          onclick={(event) => send(destination, event)}
        >
          {#if destination.image}
            <img src={destination.image} alt="" />
          {:else}
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M22 2L11 13M22 2l-7 20-4-9-9-4 20-7z" />
            </svg>
          {/if}
        </button>
      {/each}
    </header>

    <div class="stage">
      <div
        class="pane"
        role="group"
        aria-label="Screenshot"
        bind:this={pane}
        onwheel={wheel}
        onscroll={handlePaneScroll}
        onpointerdown={pointer}
        onpointermove={pointer}
        onpointerup={pointer}
        onpointercancel={pointer}
      >
        <!-- A screenshot has no keyboard equivalent for pointing at a pixel. The chain buttons reach every node from the keyboard. -->
        <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
        <div
          bind:this={canvasEl}
          class="canvas"
          class:drawing={view.isDrawing}
          role="img"
          aria-label={view.isDrawing
            ? "Screenshot. Drag to draw on the screenshot."
            : `Screenshot. ${press} a component to give it feedback.`}
          style="width:{capture.size.width * scale}px;height:{capture.size.height * scale}px"
          onclick={(event) => {
            if (!view.isDrawing) act(() => session.pick(pointAt(event)));
          }}
          onpointerdown={canvasPointerDown}
          onpointermove={canvasPointerMove}
          onpointerup={canvasPointerEnd}
          onpointercancel={canvasPointerEnd}
          onmouseleave={() => (hover = undefined)}
        >
          <div
            class="picture"
            {@attach (node) => {
              node.prepend(screen.image);
            }}
          >
            <canvas class="sharp" hidden bind:this={sharp}></canvas>
          </div>
          {#each view.similar as id (id)}
            <span class="box similar" style={box(capture.nodes[id]!.frame)}></span>
          {/each}
          {#each view.items as item (item.id)}
            {#if item.target > 0}
              <span
                class="box item"
                style="{box(capture.nodes[item.target]!.frame)};--color:{item.color}"
              >
                <span class="number">{item.number}</span>
              </span>
            {:else if item.screenNoteIndex === 0}
              <span class="box item" style="{box(capture.nodes[0]!.frame)};--color:{item.color}"
              ></span>
            {/if}
          {/each}
          {#each view.references as reference (reference.number)}
            {#if reference.bounds}
              <span class="box drawn" style="{box(reference.bounds)};--color:{reference.color}">
                <span class="tag">{tag(reference)}</span>
              </span>
            {:else}
              <span
                class="box item"
                style="{box(capture.nodes[reference.target]!.frame)};--color:{reference.color}"
              >
                <span class="tag">{tag(reference)}</span>
              </span>
            {/if}
          {/each}
          {#if !view.isDrawing && hover !== undefined && hover !== view.target.id && capture.nodes[hover]!.kind !== "screen"}
            <span class="box hover" style={box(capture.nodes[hover]!.frame)}></span>
          {/if}
          {#if view.target.kind !== "screen"}
            <span class="box target" style={box(view.target.frame)}></span>
          {/if}
          {#if view.referenceTarget}
            <span class="box reference" style={box(view.referenceTarget.frame)}></span>
          {/if}
          <svg
            class="strokes"
            viewBox="0 0 {capture.size.width} {capture.size.height}"
            aria-hidden="true"
          >
            {#each view.items as item (item.id)}
              {#if item.strokes.length}
                <g>
                  {#each item.strokes as stroke, index (index)}
                    <path
                      d={strokeSVGPath(stroke)}
                      stroke="white"
                      stroke-opacity={strokeCasingAlpha}
                      stroke-width={strokeCasingWidth}
                      stroke-linecap="round"
                      stroke-linejoin="round"
                    />
                  {/each}
                  {#each item.strokes as stroke, index (index)}
                    <path
                      d={strokeSVGPath(stroke)}
                      stroke={item.color}
                      stroke-width={strokeWidth}
                      stroke-linecap="round"
                      stroke-linejoin="round"
                    />
                  {/each}
                </g>
              {/if}
            {/each}
            {#each view.references as reference (reference.number)}
              {#if reference.strokes.length}
                <g>
                  {#each reference.strokes as stroke, index (index)}
                    <path
                      d={strokeSVGPath(stroke)}
                      stroke="white"
                      stroke-opacity={strokeCasingAlpha}
                      stroke-width={strokeCasingWidth}
                      stroke-linecap="round"
                      stroke-linejoin="round"
                    />
                  {/each}
                  {#each reference.strokes as stroke, index (index)}
                    <path
                      d={strokeSVGPath(stroke)}
                      stroke={reference.color}
                      stroke-width={strokeWidth}
                      stroke-linecap="round"
                      stroke-linejoin="round"
                    />
                  {/each}
                </g>
              {/if}
            {/each}
            {#if !view.editing && view.strokes.length}
              <g>
                {#each view.strokes as stroke, index (index)}
                  <path
                    d={strokeSVGPath(stroke)}
                    stroke="white"
                    stroke-opacity={strokeCasingAlpha}
                    stroke-width={strokeCasingWidth}
                    stroke-linecap="round"
                    stroke-linejoin="round"
                  />
                {/each}
                {#each view.strokes as stroke, index (index)}
                  <path
                    d={strokeSVGPath(stroke)}
                    stroke={view.activeColor}
                    stroke-width={strokeWidth}
                    stroke-linecap="round"
                    stroke-linejoin="round"
                  />
                {/each}
              </g>
            {/if}
            <g>
              <path
                bind:this={liveCasing}
                d=""
                stroke="white"
                stroke-opacity={strokeCasingAlpha}
                stroke-width={strokeCasingWidth}
                stroke-linecap="round"
                stroke-linejoin="round"
              />
              <path
                bind:this={liveInk}
                d=""
                stroke={view.drawColor}
                stroke-width={strokeWidth}
                stroke-linecap="round"
                stroke-linejoin="round"
              />
            </g>
          </svg>
          {#each view.items as item (item.id)}
            {#if item.pureDrawing && item.badgeCenter}
              {#if !view.isDrawing && !view.isReferencing}
                <button
                  type="button"
                  class="drawing-badge"
                  class:active={item.id === view.editing?.id}
                  style="left:{item.badgeCenter.x * scale}px;top:{item.badgeCenter.y *
                    scale}px;--color:{item.color}"
                  aria-label="Edit item {item.number}, drawing"
                  onmousedown={(event) => event.preventDefault()}
                  onclick={(event) => {
                    event.stopPropagation();
                    act(() => session.editItem(item.id));
                  }}
                >
                  <span>{item.number}</span>
                </button>
              {:else}
                <span
                  class="drawing-badge inert"
                  class:active={item.id === view.editing?.id}
                  style="left:{item.badgeCenter.x * scale}px;top:{item.badgeCenter.y *
                    scale}px;--color:{item.color}"
                  aria-hidden="true"
                >
                  <span>{item.number}</span>
                </span>
              {/if}
            {:else if item.screenNoteIndex >= 0}
              {#if !view.isDrawing && !view.isReferencing}
                <button
                  type="button"
                  class="drawing-badge"
                  class:active={item.id === view.editing?.id}
                  style="left:{1 + item.screenNoteIndex * 22}px;top:1px;--color:{item.color}"
                  aria-label="Edit item {item.number}, {item.title}"
                  onmousedown={(event) => event.preventDefault()}
                  onclick={(event) => {
                    event.stopPropagation();
                    act(() => session.editItem(item.id));
                  }}
                >
                  <span>{item.number}</span>
                </button>
              {:else}
                <span
                  class="drawing-badge inert"
                  class:active={item.id === view.editing?.id}
                  style="left:{1 + item.screenNoteIndex * 22}px;top:1px;--color:{item.color}"
                  aria-hidden="true"
                >
                  <span>{item.number}</span>
                </span>
              {/if}
            {/if}
          {/each}
        </div>
      </div>
      {#if view.undoable}
        <button
          type="button"
          class="undo"
          aria-label="Undo stroke"
          title="Undo stroke"
          onmousedown={(event) => event.preventDefault()}
          onclick={() =>
            act(() => {
              if (session.undoStroke()) {
                lastEdit = { kind: "stroke", itemId: session.editing?.id };
              }
            })}
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path d="M9 14L4 9l5-5" />
            <path d="M4 9h10.5a5.5 5.5 0 0 1 0 11H11" />
          </svg>
        </button>
      {/if}
    </div>

    <section class="panel" aria-label="Selection">
      {#if view.path.length > 1}
        <div class="chain">
          <span class="side">
            {#if view.parent}
              <button
                type="button"
                class="neighbor"
                aria-label="Select parent, {title(view.parent)}"
                title="Select {title(view.parent)}"
                onclick={() => act(() => session.step(view.level + 1))}
              >
                ‹ {view.parent.name}
              </button>
            {/if}
          </span>
          <span class="title">
            <button
              type="button"
              class="selected"
              aria-expanded={showsInfo}
              aria-controls="target-info"
              onclick={() => (showsInfo = !showsInfo)}
            >
              {title(view.target)}
            </button>
            <button
              type="button"
              class="deselect"
              aria-label="Deselect component"
              title="Deselect component"
              onmousedown={(event) => event.preventDefault()}
              onclick={() => {
                showsInfo = false;
                act(() => session.select(0));
              }}
            >
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 8l8 8M16 8l-8 8" /></svg>
            </button>
            {#if showsInfo}
              <div class="info" id="target-info" role="tooltip">
                {#if view.source || view.similar.length}
                  <div class="meta">
                    <span class="source">{view.source ?? ""}</span>
                    {#if view.similar.length}<span class="similar-count">
                        {view.similar.length} similar
                      </span>{/if}
                  </div>
                {/if}
                {#if view.data}<pre class="data">{view.data}</pre>{/if}
                {#if !view.source && !view.similar.length && !view.data}<span class="empty">
                    No source or data
                  </span>{/if}
              </div>
            {/if}
          </span>
          <span class="side end">
            {#if view.child}
              <button
                type="button"
                class="neighbor"
                aria-label="Select child, {title(view.child)}"
                title="Select {title(view.child)}"
                onclick={() => act(() => session.step(view.level - 1))}
              >
                {view.child.name} ›
              </button>
            {/if}
          </span>
        </div>
      {:else}
        <p class="hint">
          {view.mode === "draw"
            ? "Draw on the screenshot, or type @ to reference an element or a drawing."
            : `${press} the screenshot to pick a component.`}
        </p>
      {/if}
      {#if view.drawingReference}
        <div class="picker">
          <span class="picked">
            Drawing <span class="token" style="--color:{view.drawColor}">
              {tag(view.drawingReference)}
            </span>. Keep drawing to add to it.
          </span>
          <button
            type="button"
            class="insert"
            onmousedown={(event) => event.preventDefault()}
            onclick={() => act(() => session.finishDrawingReference())}
          >
            Done
          </button>
        </div>
      {:else if view.drawsReference}
        <div class="picker">
          <span class="picked">@ Draw on the screenshot to reference the drawing</span>
          <button
            type="button"
            class="choice"
            onmousedown={(event) => event.preventDefault()}
            onclick={() => act(() => session.drawReference(false))}
          >
            Pick instead
          </button>
        </div>
      {:else if view.isReferencing}
        <div class="picker">
          {#if view.referenceTarget}
            <button
              type="button"
              class="round small"
              aria-label="Select parent"
              disabled={!view.referenceParent}
              onclick={() => act(() => session.stepReference(view.referenceLevel + 1))}
            >
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 15l6-6 6 6" /></svg>
            </button>
            <button
              type="button"
              class="round small"
              aria-label="Select child"
              disabled={view.referenceLevel === 0}
              onclick={() => act(() => session.stepReference(view.referenceLevel - 1))}
            >
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 9l6 6 6-6" /></svg>
            </button>
            <strong class="picked">{title(view.referenceTarget)}</strong>
            <button
              type="button"
              class="insert"
              onclick={() => act(() => session.insertReference())}
            >
              Insert
            </button>
          {:else}
            <span class="picked">
              @ {press} an element{view.items.some((item) => item.target > 0) ? " or an item" : ""},
              or
            </span>
            <button
              type="button"
              class="insert draw"
              onmousedown={(event) => event.preventDefault()}
              onclick={() => act(() => session.drawReference(true))}
            >
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M17 3a2.83 2.83 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z" />
              </svg>
              Draw
            </button>
          {/if}
        </div>
      {/if}
      <div class="compose">
        {#if view.editing}
          {@const item = view.items.find((candidate) => candidate.id === view.editing!.id)!}
          <span
            class="number static"
            style="--color:{item.color}"
            aria-label="Editing item {item.number}"
          >
            {item.number}
          </span>
        {/if}
        <div class="field">
          <textarea
            bind:this={field}
            rows="1"
            aria-label="Feedback text"
            placeholder={view.target.id === 0 && view.strokes.length
              ? "Describe the drawing…"
              : `Feedback on ${view.target.name}…`}
            value={view.text}
            oninput={(event) => {
              lastEdit = { kind: "text" };
              act(() => (session.text = event.currentTarget.value));
            }}
            onkeydown={keydown}></textarea>
          {#if view.editing || view.text || view.strokes.length}
            <button
              type="button"
              class="field-btn clear"
              aria-label={view.editing
                ? `Remove item ${view.items.find((item) => item.id === view.editing!.id)!.number}`
                : "Clear feedback"}
              onmousedown={(event) => event.preventDefault()}
              onclick={() => {
                lastEdit = { kind: "text" };
                act(() => session.discard());
              }}
            >
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 8l8 8M16 8l-8 8" /></svg>
            </button>
          {/if}
          <button
            type="button"
            class="field-btn mode"
            class:active={view.mode === "draw"}
            style="--color:{view.activeColor}"
            aria-label={view.mode === "draw" ? "Switch to select mode" : "Switch to draw mode"}
            aria-pressed={view.mode === "draw"}
            title={view.mode === "draw" ? "Drawing (Esc to select)" : "Draw on screenshot"}
            onmousedown={(event) => event.preventDefault()}
            onclick={() =>
              act(() => {
                session.finishDrawingReference();
                session.mode = session.mode === "draw" ? "select" : "draw";
              })}
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M17 3a2.83 2.83 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z" />
            </svg>
          </button>
        </div>
        <button
          type="button"
          class="send"
          aria-label={view.editing ? "Save feedback" : "Add feedback"}
          title={view.editing ? "Save feedback (Enter)" : "Add feedback (Enter)"}
          disabled={!view.canSubmit}
          onclick={submit}
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            {#if view.editing}<path d="M6 12l4 4 8-8" />{:else}<path
                d="M12 18V7M7 11l5-5 5 5"
              />{/if}
          </svg>
        </button>
      </div>
    </section>
    {#if view.items.length || layout.columns}
      <section class="items" aria-label="Items">
        {#if !layout.columns}
          <button
            type="button"
            class="toggle"
            aria-expanded={showsItems}
            aria-controls="feedback-items"
            onclick={() => (showsItems = !showsItems)}
          >
            {count(view.items.length)}
            <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 9l6 6 6-6" /></svg>
          </button>
        {:else if !view.items.length && !shown}
          <p class="none">
            <strong>No feedback yet</strong>
            Each note you add is listed here.
          </p>
        {/if}
        {#if view.items.length && (layout.columns || showsItems)}
          <!-- A press keeps the field's focus, so Enter still inserts a reference or saves after picking an item. -->
          <ol id="feedback-items" aria-label="Feedback items">
            {#each view.items as item (item.id)}
              <li>
                <button
                  type="button"
                  class="row"
                  class:current={item.id === view.editing?.id}
                  class:referenced={item.target > 0 && item.target === view.referenceTarget?.id}
                  disabled={view.isReferencing && item.target === 0}
                  aria-label={view.isReferencing
                    ? `Reference item ${item.number}, ${item.title}`
                    : `Edit item ${item.number}, ${item.title}`}
                  onmousedown={(event) => event.preventDefault()}
                  onclick={() => {
                    if (view.isReferencing) act(() => session.pickReference(item.target));
                    else {
                      act(() => session.editItem(item.id));
                      void reveal();
                    }
                  }}
                >
                  <span class="number static" style="--color:{item.color}">{item.number}</span>
                  <span class="summary">
                    <strong>
                      {item.title}
                      {#if item.strokes.length}
                        <svg class="pen-glyph" viewBox="0 0 24 24" aria-hidden="true">
                          <path d="M17 3a2.83 2.83 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z" />
                        </svg>
                      {/if}
                    </strong>
                    {#if item.text}<span>{item.text}</span>{:else}<span class="untitled">
                        Drawing
                      </span>{/if}
                  </span>
                </button>
                <button
                  type="button"
                  class="remove"
                  aria-label="Remove item {item.number}, {item.title}"
                  onmousedown={(event) => event.preventDefault()}
                  onclick={() => act(() => session.remove(item.id))}
                >
                  <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 8l8 8M16 8l-8 8" /></svg>
                </button>
              </li>
            {/each}
          </ol>
        {/if}
      </section>
    {/if}
  </div>

  {#if view.toast}
    {@const { text, link, problem } = view.toast}
    <div class="toast" role={problem ? "alert" : "status"}>
      <button
        type="button"
        class:failed={problem}
        onclick={(event) => {
          if (link) runOnLightClick(event, () => open(link, "_blank", "noopener"));
          if (problem) failure = { title: text, problem };
          act(() => (session.toast = undefined));
        }}
      >
        {#if problem}⚠ {text}: {problem.message} ›{:else}✓ {text}{link ? " ↗" : ""}{/if}
      </button>
    </div>
  {/if}

  {#if editing}
    {@const webhook = editing.webhook}
    <WebhookDialog
      {webhook}
      taken={targets
        .filter((target) => target.kind !== "saved" || target.saved.id !== webhook?.id)
        .map((target) => target.name)}
      onsubmit={submitWebhook}
      ondelete={() => keep(saved.filter((other) => other.id !== webhook?.id))}
      onclose={() => (editing = undefined)}
    />
  {/if}

  {#if posting}
    <WebhookSheet
      {screen}
      {session}
      delivery={posting}
      onclose={() => (posting = undefined)}
      onposted={(items, toast) => {
        posting = undefined;
        act(() => {
          session.markShared(items);
          session.toast = toast;
        });
      }}
    />
  {/if}

  {#if pending}
    <Scrim onclose={() => (pending = undefined)}>
      <div
        class="sheet actions"
        role="dialog"
        tabindex="-1"
        aria-label="Share {exportTitles[pending.format]}"
      >
        <h2>{pending.ready.file.name}</h2>
        <button type="button" onclick={() => void finish("copy")}>Copy Feedback</button>
        <button type="button" onclick={() => void finish("save")}>Save File</button>
        {#if canShare(pending.ready)}
          <button type="button" onclick={() => void finish("share")}>Share…</button>
        {/if}
        <button type="button" class="quiet" onclick={() => (pending = undefined)}>Cancel</button>
      </div>
    </Scrim>
  {/if}

  {#if confirmsClose}
    <Scrim onclose={() => (confirmsClose = false)}>
      <div class="sheet actions" role="alertdialog" tabindex="-1" aria-label="Discard feedback?">
        <h2>Discard feedback?</h2>
        <p>
          {session.unshared.length
            ? `Closing discards ${count(session.unshared.length)} you haven't shared.`
            : "Closing discards the feedback you're typing."}
        </p>
        <button type="button" class="danger" onclick={closeEditor}>Discard</button>
        <button type="button" class="quiet" onclick={() => (confirmsClose = false)}>
          Keep Editing
        </button>
      </div>
    </Scrim>
  {/if}

  {#if failure}
    <Scrim onclose={() => (failure = undefined)}>
      <div class="sheet actions" role="dialog" tabindex="-1" aria-label={failure.title}>
        <h2>{failure.title}</h2>
        <ProblemCard problem={failure.problem} open />
        <button type="button" class="quiet" onclick={() => (failure = undefined)}>Close</button>
      </div>
    </Scrim>
  {/if}
</dialog>

<style>
  .editor {
    position: fixed;
    inset: 0;
    width: 100vw;
    height: 100dvh;
    max-width: none;
    max-height: none;
    margin: 0;
    border: 0;
    padding: env(safe-area-inset-top) env(safe-area-inset-right) 0 env(safe-area-inset-left);
    box-sizing: border-box;
    background: #141414;
    /* Safari scrolls past the editor's end for a keyboard, where the page would show. */
    box-shadow: 0 100vh #141414;
    color: white;
    color-scheme: dark;
    font:
      15px/1.35 system-ui,
      -apple-system,
      "Segoe UI",
      sans-serif;
    overflow: hidden;
    overflow-wrap: anywhere;
  }

  /* The rows of `editorLayout`: the header is 48px tall, and the field with its chain 104px. */
  .window {
    --end: max(12px, env(safe-area-inset-bottom));
    display: grid;
    grid-template:
      "header" auto
      "stage" minmax(0, 1fr)
      "field" auto
      "items" auto / minmax(0, 1fr);
    height: var(--shown-height, 100%);
    margin-top: var(--shown-top, 0);
  }

  .window.keyboard {
    --end: 12px;
  }

  .window.columns {
    grid-template:
      "stage header" auto
      "stage field" auto
      "stage items" minmax(0, 1fr) / minmax(0, 1fr) var(--side);
  }

  .window.columns.under {
    grid-template:
      "stage header" auto
      "stage items" minmax(0, 1fr)
      "field items" auto / minmax(0, 1fr) var(--side);
  }

  /* The column's surface, behind whichever rows are in it. */
  .window.columns::before {
    grid-area: 1 / 2 / -1 / -1;
    border-left: 1px solid rgb(255 255 255 / 0.08);
    background: #1f1f1f;
    content: "";
  }

  /* A phone on its side with a keyboard up has room for little more than the field. */
  .headerless header,
  .chainless :is(.chain, .hint) {
    display: none;
  }

  .editor::backdrop {
    inset: -50vh 0;
    background: #141414;
  }

  button,
  textarea {
    font: inherit;
    color: inherit;
  }

  button {
    cursor: pointer;
  }

  button:disabled {
    cursor: default;
    opacity: 0.4;
  }

  header {
    position: relative;
    display: flex;
    grid-area: header;
    align-items: center;
    gap: 2px;
    height: 48px;
    padding: 0 6px;
    box-sizing: border-box;
  }

  h1 {
    flex: 1;
    min-width: 0;
    margin: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    font-size: 17px;
    font-weight: 600;
    text-align: center;
  }

  .round {
    display: grid;
    place-items: center;
    width: 36px;
    height: 36px;
    border: 0;
    border-radius: 50%;
    background: #2c2c2e;
  }

  .nav {
    display: grid;
    place-items: center;
    flex: none;
    width: 44px;
    height: 44px;
    border: 0;
    border-radius: 12px;
    padding: 0;
    background: none;
  }

  .nav:hover:enabled,
  .nav[aria-expanded="true"] {
    background: rgb(255 255 255 / 0.1);
  }

  .nav img {
    width: 28px;
    height: 28px;
    object-fit: contain;
  }

  .nav svg {
    width: 24px;
    height: 24px;
    stroke-width: 2;
  }

  .round.small {
    width: 30px;
    height: 30px;
  }

  svg:where(:not(.strokes)) {
    width: 18px;
    height: 18px;
    fill: none;
    stroke: currentColor;
    stroke-width: 2.2;
    stroke-linecap: round;
    stroke-linejoin: round;
  }

  /* Placed in the header and not at its button, which pinned destinations push to the left. */
  .popup {
    position: absolute;
    top: 48px;
    right: 6px;
    z-index: 4;
    display: grid;
    width: max-content;
    min-width: 220px;
    max-width: calc(100vw - 32px);
    max-height: calc(var(--room) - 60px);
    border: 1px solid rgb(255 255 255 / 0.1);
    border-radius: 14px;
    padding: 5px;
    box-sizing: border-box;
    background: #2c2c2e;
    box-shadow: 0 12px 40px rgb(0 0 0 / 0.5);
    overflow: auto;
  }

  .popup button {
    display: flex;
    align-items: center;
    gap: 12px;
    border: 0;
    border-radius: 9px;
    padding: 10px 12px;
    background: none;
    text-align: left;
  }

  .popup button:hover {
    background: rgb(255 255 255 / 0.1);
  }

  .popup hr {
    width: 100%;
    margin: 5px 0;
    border: 0;
    border-top: 1px solid rgb(255 255 255 / 0.1);
  }

  .popup img {
    flex: none;
    width: 18px;
    height: 18px;
    object-fit: contain;
  }

  .popup svg {
    flex: none;
    color: #aeaeb2;
    stroke-width: 2;
  }

  .stage {
    position: relative;
    grid-area: stage;
    min-width: 0;
    min-height: 0;
  }

  .pane {
    display: grid;
    height: 100%;
    padding: 8px 12px;
    box-sizing: border-box;
    overflow: auto;
    overscroll-behavior: contain;
    touch-action: pan-x pan-y;
  }

  .canvas {
    position: relative;
    margin: auto;
    cursor: crosshair;
  }

  .canvas.drawing {
    touch-action: none;
    cursor:
      url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='16' height='16' viewBox='0 0 16 16'%3E%3Ccircle cx='8' cy='8' r='6' fill='none' stroke='white' stroke-width='2.5'/%3E%3Ccircle cx='8' cy='8' r='6' fill='none' stroke='%23141414' stroke-width='1.2'/%3E%3Ccircle cx='8' cy='8' r='1.2' fill='%23141414'/%3E%3C/svg%3E")
        8 8,
      crosshair;
  }

  .strokes {
    position: absolute;
    inset: 0;
    z-index: 1;
    width: 100%;
    height: 100%;
    overflow: hidden;
    border-radius: 10px;
    fill: none;
    pointer-events: none;
  }

  .drawing-badge {
    position: absolute;
    z-index: 2;
    display: grid;
    place-items: center;
    width: 28px;
    height: 28px;
    border: 0;
    padding: 0;
    background: none;
    translate: -50% -50%;
  }

  .drawing-badge.inert {
    pointer-events: none;
  }

  .drawing-badge span {
    display: grid;
    place-items: center;
    min-width: 18px;
    height: 18px;
    padding: 0 4px;
    box-sizing: border-box;
    border: 1.5px solid white;
    border-radius: 9px;
    background: var(--color);
    color: white;
    font-size: 11px;
    font-weight: 700;
    line-height: 1;
  }

  .drawing-badge.active span {
    box-shadow: 0 0 0 2px #ffd60a;
  }

  .undo {
    position: absolute;
    right: 16px;
    bottom: 16px;
    z-index: 3;
    display: grid;
    place-items: center;
    width: 38px;
    height: 38px;
    border: 1px solid rgb(255 255 255 / 0.16);
    border-radius: 50%;
    padding: 0;
    background: rgb(28 28 30 / 0.9);
    color: white;
    box-shadow: 0 6px 20px rgb(0 0 0 / 0.45);
    backdrop-filter: blur(8px);
  }

  .undo:hover {
    background: rgb(44 44 46 / 0.96);
  }

  /* The picture is clipped, not the boxes over it, so a number badge on a box at the edge stays whole. */
  .picture {
    position: absolute;
    inset: 0;
    overflow: hidden;
    border-radius: 10px;
  }

  .picture :global(canvas) {
    display: block;
    width: 100%;
    height: 100%;
  }

  .picture .sharp {
    position: absolute;
  }

  .sharp[hidden] {
    display: none;
  }

  .box {
    position: absolute;
    box-sizing: border-box;
    border-radius: 3px;
    pointer-events: none;
  }

  .box.similar {
    border: 1px dashed rgb(255 214 10 / 0.5);
    background: rgb(255 214 10 / 0.08);
  }

  .box.item {
    border: 1.5px dashed var(--color);
  }

  .box.target {
    border: 2px dashed #ffd60a;
  }

  .box.hover {
    border: 1px solid rgb(255 255 255 / 0.7);
    background: rgb(255 255 255 / 0.06);
  }

  .box.reference {
    border: 2px dashed #32ade6;
    background: rgb(50 173 230 / 0.12);
  }

  .number,
  .tag {
    position: absolute;
    top: -9px;
    z-index: 2;
    display: grid;
    place-items: center;
    min-width: 16px;
    height: 16px;
    padding: 0 3px;
    box-sizing: border-box;
    background: var(--color);
    color: white;
    font-size: 11px;
    font-weight: 700;
    line-height: 1;
  }

  .number {
    left: -9px;
    border-radius: 8px;
  }

  .tag {
    right: -9px;
    border-radius: 3px;
  }

  .number.static {
    position: static;
    width: 22px;
    height: 22px;
    border-radius: 11px;
    margin-bottom: 9px;
    font-size: 12px;
  }

  .panel {
    display: flex;
    grid-area: field;
    flex-direction: column;
    gap: 8px;
    /* Lets the row end at the window's end, where the text scrolls and the buttons stay in view. */
    min-height: 0;
    padding: 12px;
    background: #1f1f1f;
  }

  .panel:last-child,
  .columns.under .panel {
    padding-bottom: var(--end);
  }

  .columns .panel {
    background: none;
  }

  .keyboard.columns .panel {
    gap: 6px;
    padding-block: 4px;
  }

  .panel > :not(.compose) {
    flex: none;
  }

  /*
   * The parent stays at one end and the child at the other, so several steps are several clicks in one place. A long
   * title takes the space it needs, but never all of it: each neighbor keeps up to 35%.
   */
  .chain {
    position: relative;
    display: flex;
    align-items: center;
    gap: 8px;
    min-height: 32px;
    container-type: inline-size;
  }

  .side {
    display: flex;
    flex: none;
  }

  .side:empty {
    display: none;
  }

  .side.end {
    margin-left: auto;
  }

  .neighbor {
    max-width: 35cqi;
    border: 0;
    border-radius: 16px;
    padding: 6px 10px;
    background: #333336;
    color: #c7c7cc;
    font-size: 14px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .neighbor:hover {
    background: #3f3f43;
    color: #fff;
  }

  .title {
    display: flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
  }

  .deselect {
    display: grid;
    flex: none;
    place-items: center;
    width: 22px;
    height: 22px;
    border: 0;
    border-radius: 50%;
    padding: 0;
    background: rgb(255 255 255 / 0.14);
    color: #aeaeb2;
  }

  .deselect:hover {
    background: rgb(255 255 255 / 0.24);
    color: #fff;
  }

  .deselect svg {
    width: 13px;
    height: 13px;
  }

  .selected {
    min-width: 0;
    border: 0;
    padding: 0;
    background: none;
    color: #ffd60a;
    font-size: 16px;
    font-weight: 700;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  /* Above the title, so it covers the screenshot and not the field being typed in. */
  .info {
    position: absolute;
    right: 0;
    bottom: calc(100% + 10px);
    left: 0;
    z-index: 3;
    display: grid;
    gap: 8px;
    width: max-content;
    max-width: min(420px, 100%);
    margin-inline: auto;
    border: 1px solid rgb(255 255 255 / 0.1);
    border-radius: 12px;
    padding: 10px 12px;
    box-sizing: border-box;
    background: #2c2c2e;
    box-shadow: 0 12px 40px rgb(0 0 0 / 0.5);
  }

  /* In the column there is no picture above it to cover, and the column is narrower than the data. */
  .columns:not(.under) .info {
    top: calc(100% + 10px);
    bottom: auto;
    left: auto;
    max-width: min(420px, calc(100vw - 32px));
  }

  .empty {
    color: #aeaeb2;
    font-size: 13px;
  }

  .hint {
    display: grid;
    align-items: center;
    min-height: 32px;
    margin: 0;
    color: #aeaeb2;
  }

  .meta {
    display: flex;
    justify-content: space-between;
    gap: 16px;
    color: #aeaeb2;
    font:
      12px ui-monospace,
      "SF Mono",
      Menlo,
      monospace;
  }

  .similar-count {
    flex: none;
    color: rgb(255 214 10 / 0.7);
  }

  .data {
    max-height: calc(var(--room) * 0.4);
    margin: 0;
    color: #aeaeb2;
    font:
      11px/1.3 ui-monospace,
      "SF Mono",
      Menlo,
      monospace;
    overflow: auto;
    white-space: pre-wrap;
  }

  .picker {
    display: flex;
    align-items: center;
    gap: 8px;
    min-height: 34px;
  }

  .picked {
    flex: 1;
    min-width: 0;
    color: #32ade6;
  }

  /* A second line would push Send under the keyboard. */
  strong.picked,
  .chainless .picked,
  .keyboard.columns :is(.picked, .hint) {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .keyboard.columns:not(.chainless) .hint {
    display: block;
    line-height: 32px;
  }

  .insert,
  .choice {
    border: 0;
    border-radius: 999px;
    padding: 6px 14px;
    background: #32ade6;
    font-weight: 600;
  }

  .insert.draw {
    display: flex;
    align-items: center;
    gap: 6px;
  }

  .insert.draw svg {
    width: 15px;
    height: 15px;
  }

  .choice {
    background: #333336;
    color: #aeaeb2;
  }

  .token {
    border-radius: 3px;
    padding: 0 4px;
    background: var(--color);
    color: white;
    font-weight: 700;
  }

  /* No box around a referenced drawing: the box only places its tag on the drawing's top-right corner. */
  .box.drawn {
    border: 0;
  }

  .compose {
    display: flex;
    align-items: flex-end;
    gap: 8px;
    min-height: 0;
  }

  .field {
    position: relative;
    display: flex;
    align-items: flex-end;
    align-self: stretch;
    gap: 4px;
    flex: 1;
    min-width: 0;
    min-height: 40px;
    border-radius: 20px;
    padding: 5px 6px 5px 14px;
    box-sizing: border-box;
    background: #2e2e30;
    box-shadow: inset 0 0 0 1px rgb(255 255 255 / 0.06);
  }

  .field:has(textarea:focus-visible) {
    outline: 2px solid #0a84ff;
    outline-offset: 1px;
  }

  textarea {
    flex: 1;
    align-self: stretch;
    min-width: 0;
    min-height: 30px;
    max-height: calc(var(--room) * 0.6);
    border: 0;
    padding: 4px 0;
    box-sizing: border-box;
    background: none;
    /* iOS zooms into a field with smaller text, and stays zoomed. */
    font-size: 16px;
    line-height: 22px;
    field-sizing: content;
    resize: none;
    outline: none;
  }

  /* Under the screenshot, a long draft scrolls early enough to leave 100px of it to pick from, below the other rows. */
  .window:not(.columns) textarea {
    max-height: min(var(--room) * 0.6, var(--room) - 292px);
  }

  .columns.under textarea {
    max-height: min(var(--room) * 0.6, var(--room) - 216px);
  }

  /* It takes focus on a touch screen, where the field would raise the keyboard. */
  .editor:focus-visible {
    outline: none;
  }

  button:focus-visible {
    outline: 2px solid #0a84ff;
    outline-offset: 1px;
  }

  .field-btn {
    display: grid;
    flex: none;
    place-items: center;
    width: 30px;
    height: 30px;
    border: 0;
    border-radius: 50%;
    padding: 0;
    background: transparent;
    color: #aeaeb2;
  }

  .field-btn:hover {
    background: rgb(255 255 255 / 0.16);
    color: #fff;
  }

  .field-btn.clear {
    background: rgb(255 255 255 / 0.14);
    color: #d1d1d6;
  }

  .field-btn.clear:hover {
    background: rgb(255 255 255 / 0.24);
    color: #fff;
  }

  .field-btn.mode.active {
    background: var(--color);
    color: white;
  }

  .field-btn.mode.active:hover {
    filter: brightness(1.08);
  }

  .field-btn svg {
    width: 15px;
    height: 15px;
  }

  .send {
    display: grid;
    flex: none;
    place-items: center;
    width: 40px;
    height: 40px;
    border: 0;
    border-radius: 50%;
    padding: 0;
    background: #0a84ff;
    transition: background 0.15s;
  }

  .send:hover:enabled {
    background: #3a9bff;
  }

  .send:disabled {
    background: #333336;
    color: #8e8e93;
    opacity: 1;
  }

  /* The column is narrow, so the buttons go on a row under the text, inside the field. */
  .columns:not(.under) .compose {
    position: relative;
  }

  .columns:not(.under) .field {
    display: grid;
    grid-template: auto 30px / 1fr auto auto;
    padding: 5px 44px 5px 14px;
  }

  .columns:not(.under) textarea {
    /* The text runs over the send button's side of the padding, which only the row of buttons needs. */
    grid-column: 1 / -1;
    margin-right: -34px;
  }

  .columns:not(.under) .clear {
    grid-area: 2 / 2;
  }

  .columns:not(.under) .mode {
    grid-area: 2 / 3;
  }

  .columns:not(.under) .send {
    position: absolute;
    right: 5px;
    bottom: 5px;
    width: 32px;
    height: 32px;
  }

  .columns:not(.under) .compose > .number {
    position: absolute;
    top: auto;
    bottom: 10px;
    left: 12px;
    z-index: 1;
    margin: 0;
  }

  .items {
    display: flex;
    grid-area: items;
    flex-direction: column;
    gap: 8px;
    min-height: 0;
    padding: 0 12px var(--end);
    background: #1f1f1f;
  }

  .columns .items {
    padding-bottom: 0;
    background: none;
  }

  .none {
    display: grid;
    gap: 2px;
    margin: auto;
    padding: 0 12px 48px;
    color: #8e8e93;
    font-size: 13px;
    text-align: center;
  }

  .none strong {
    color: #c7c7cc;
    font-size: 15px;
  }

  .toggle {
    display: flex;
    align-items: center;
    gap: 4px;
    align-self: flex-start;
    border: 0;
    padding: 0 4px;
    background: none;
    color: #aeaeb2;
    font-size: 13px;
    line-height: 20px;
    font-weight: 600;
  }

  .toggle svg {
    width: 14px;
    height: 14px;
    transition: rotate 0.15s;
  }

  .toggle[aria-expanded="false"] svg {
    rotate: -90deg;
  }

  ol {
    display: grid;
    align-content: start;
    gap: 6px;
    min-height: 0;
    max-height: calc(var(--room) * 0.3);
    margin: 0;
    padding: 0;
    list-style: none;
    overflow-y: auto;
    overscroll-behavior: contain;
  }

  .columns ol {
    max-height: none;
    padding-bottom: var(--end);
  }

  .remove {
    position: absolute;
    display: grid;
    place-items: center;
    width: 26px;
    height: 26px;
    border: 0;
    border-radius: 50%;
    padding: 0;
    background: rgb(255 255 255 / 0.14);
    color: #d1d1d6;
  }

  .remove:hover {
    background: rgb(255 255 255 / 0.24);
    color: #fff;
  }

  .remove svg {
    width: 14px;
    height: 14px;
  }

  ol li {
    position: relative;
  }

  ol .remove {
    top: 7px;
    right: 7px;
  }

  .row {
    display: flex;
    align-items: flex-start;
    gap: 10px;
    width: 100%;
    border: 1.5px solid transparent;
    border-radius: 12px;
    padding: 8px 40px 8px 10px;
    box-sizing: border-box;
    background: #2a2a2c;
    text-align: left;
  }

  .row:hover {
    background: #323234;
  }

  .row.current {
    border-color: #ffd60a;
  }

  .row.referenced {
    border-color: #32ade6;
    background: rgb(50 173 230 / 0.12);
  }

  ol .number.static {
    flex: none;
    margin: 0;
  }

  .summary {
    display: grid;
    gap: 2px;
    min-width: 0;
  }

  .summary strong {
    display: flex;
    align-items: center;
    gap: 5px;
    font-size: 13px;
    color: #aeaeb2;
  }

  .pen-glyph {
    flex: none;
    width: 12px;
    height: 12px;
  }

  .summary span {
    display: -webkit-box;
    -webkit-box-orient: vertical;
    -webkit-line-clamp: 2;
    line-clamp: 2;
    overflow: hidden;
    white-space: pre-line;
  }

  .columns .summary span {
    -webkit-line-clamp: 4;
    line-clamp: 4;
  }

  .summary .untitled {
    color: #8e8e93;
    font-style: italic;
  }

  .toast {
    position: absolute;
    top: calc(var(--shown-top, 0px) + env(safe-area-inset-top) + 56px);
    left: 50%;
    /* Above a sheet's scrim: a failed copy leaves the export's sheet open, and its toast must still take a click. */
    z-index: 6;
    width: max-content;
    max-width: calc(100% - 32px);
    translate: -50% 0;
  }

  .toast button {
    border: 0;
    border-radius: 999px;
    padding: 10px 16px;
    background: rgb(52 199 89 / 0.92);
    font-weight: 600;
  }

  .toast .failed {
    display: -webkit-box;
    -webkit-box-orient: vertical;
    -webkit-line-clamp: 2;
    line-clamp: 2;
    overflow: hidden;
    border-radius: 18px;
    background: rgb(255 69 58 / 0.94);
    text-align: start;
  }

  .actions {
    display: grid;
    gap: 8px;
    padding: 16px;
    padding-bottom: max(16px, env(safe-area-inset-bottom));
  }

  .actions h2 {
    margin: 0 0 4px;
    font-size: 16px;
    text-align: center;
  }

  .actions p {
    margin: 0 0 4px;
    color: #aeaeb2;
    text-align: center;
  }

  .actions button {
    border: 0;
    border-radius: 12px;
    padding: 12px;
    background: #2c2c2e;
    font-weight: 600;
  }

  .actions button:hover {
    background: #38383b;
  }

  .actions .danger {
    color: #ff453a;
  }

  .actions .quiet {
    background: none;
    color: #aeaeb2;
  }

  .actions .quiet:hover {
    background: rgb(255 255 255 / 0.06);
  }
</style>
