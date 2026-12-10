---
"@stefan.inc/feedback-engine": minor
---

Add freehand drawing mode to the feedback editor, toggled from the pen button on the right of the feedback input. Drawings work standalone or combined with selected components and `@` references, support stroke undo, and appear in both `feedback.png` and `feedback.json`. In `@stefan.inc/feedback-engine/core`, `FeedbackItem` now carries `number` and `strokes`, and Screen-level items each take their own slot.
