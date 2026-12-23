/**
 * Takes the page back to its own size for the editor, whose edges, Close among them, would be off the screen otherwise.
 * iOS Safari zooms into a field with text under 16px, and stays zoomed after it. It ignores a new viewport tag, and zooms
 * back only as it scrolls to a field with larger text. A `select` is one that brings up no keyboard and no text menu.
 * Focus then goes back to where the editor put it.
 */
export function resetPageZoom(dialog: HTMLDialogElement) {
  // Only iOS browsers know this property.
  if (!CSS.supports("-webkit-touch-callout", "none")) return;
  if (!visualViewport || visualViewport.scale < 1.01) return;
  const before = (dialog.getRootNode() as ShadowRoot).activeElement;
  const field = document.createElement("select");
  field.style.cssText = "position:fixed;top:0;left:0;font-size:16px;opacity:0;pointer-events:none";
  field.ariaLabel = "Feedback";
  dialog.append(field);
  field.focus();
  setTimeout(() => {
    if (field.matches(":focus")) ((before as HTMLElement | null) ?? dialog).focus();
    field.remove();
  }, 400);
}
