/**
 * Takes the page back to its own size for the editor, whose edges, Close among them, would be off the screen otherwise.
 * iOS Safari zooms into a field with text under 16px, and stays zoomed after it. It ignores a new viewport tag, and zooms
 * back only as it scrolls to a field with larger text. A `select` is one that brings up no keyboard and no text menu.
 */
export function resetPageZoom(dialog: HTMLDialogElement) {
  if (!visualViewport || visualViewport.scale < 1.01) return;
  const field = document.createElement("select");
  field.style.cssText = "position:fixed;top:0;left:0;font-size:16px;opacity:0;pointer-events:none";
  dialog.append(field);
  field.focus();
  setTimeout(() => {
    if (field.matches(":focus")) dialog.focus();
    field.remove();
  }, 400);
}
