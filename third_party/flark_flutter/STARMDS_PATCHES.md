# StarMD patch to flark_flutter 0.5.1

Source: the already configured Pub cache; original package name/version and LICENSE retained. No SDK upgrade. `resolution: workspace` is removed for a local path dependency.

`lib/src/editor.dart` adds optional `FlarkEditorWidget.onContextMenuRequested`. Touch long press establishes a selection, then requests the host menu on release. Secondary mouse click maps its position to a source caret and requests the same menu. Without the callback, the original touch menu remains unchanged. Parser, source mutation and IME behavior are retained.

The application owns menu localization and insertion. `app/tool/build_verified.ps1` includes these files in its source manifest.

The text input connection passes the editor's Flutter view ID. Windows uses this ID to route native keyboard and IME events to the owning window.

For external document reloads, `viewportAnchor` reports a visible source position independently of the caret. `revealSource` can restore its vertical offset after layout. Focus restoration suppresses one automatic caret reveal only while the editor snapshot is unchanged.

The optional table-cell menu callback receives the projected cell under the pointer. The surface checks the painted cell bounds and uses its usual caret placement for secondary clicks, including virtual cells in short rows.

The optional `showSourceModeNotice` flag defaults to true. StarMD sets it to false so a transient source projection does not expose a mode banner in its single editor. This does not change editing or document bytes.

StarMD enables `FlarkController.keepCodeBlankLines` for keyboard commands and platform text input. Return inserts a line anywhere in a populated code block. In a fenced block containing only spaces, tabs or line breaks, ordinary Return, Backspace and Delete remove the fence and its body in one undoable edit. The option defaults to false for other hosts.

Closed fences at the start or end of a live document expose an unwritten paragraph when there is no real paragraph there. Clicks and arrow keys can place the caret in that paragraph without changing the source. The first typed or pasted text creates the necessary line break in the same undo step; cancelling the first IME composition removes the unwritten break.

Fence-edge gestures use the painted block boundary. A long press outside the block opens the paragraph menu with no code selected. Horizontal arrows can cross the fence when its row is off-screen, and the compact empty code body retains its own caret geometry. The first multiline paste uses logical LF coordinates internally while StarMD preserves the document's existing disk line endings.

Mouse selection within an unwritten paragraph stays collapsed. Dragging across the visible fence boundary uses the actual document edge as its selection anchor. Formatting and indentation shortcuts leave an unwritten paragraph intact; Select All from it uses document scope rather than the adjacent code block.
