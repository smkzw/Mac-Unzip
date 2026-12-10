# Archive browser visual direction

The July 2026 design established one archive window with two views. The [approved visual target](assets/adaptive-finder-media-visual-target-v3.png) records the intended layout. See the [current project screenshots](../README.md) for examples of the current interface.

- Standard view uses a Finder-style archive tree and table, with a collapsible inspector.
- Media view keeps the archive tree visible alongside a large preview and a keyboard-navigable filmstrip.
- Both views share the toolbar, selection, navigation, and archive state.
- Use the system material for window controls. Keep list and preview content legible with Reduce Transparency and Increase Contrast enabled.

## Superseded in December 2026

v2.0 replaced the July design's single-document window, its two views, and the filmstrip. What took their place:

- One window with a tab per archive, a list and a gallery, a path bar, and a side pane that shows the selected item with Quick Look beside its information.
- Previews are the system's own (Quick Look) instead of views of the app's own, which is what let the preview code shrink.
- The [current screenshots](../README.md) are captured from a Debug build by [capture_screenshots.swift](../ArchiveWorkbench/Scripts/capture_screenshots.swift), so they cannot drift from the app.

The image above stays as the record of what was approved in July. It no longer shows the app.
