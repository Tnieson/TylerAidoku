# Center-spine renderer prototype

This directory is an isolated experiment. It must not replace the existing reader until it has passed simulator and device testing. The known-good fallback and the normal reader path remain unchanged.

## Target behavior

- Landscape: two independently rendered page leaves with a fixed center gutter/spine.
- Portrait: retain Aidoku's existing single-page reader.
- Each leaf can be dragged and curled in either direction; the spine and gutter do not move.
- A completed turn advances exactly one logical page, using the active RTL/LTR reading direction.

## Integration boundary

Aidoku remains the source of truth for chapter/page state. The renderer is a presentation layer only:

1. Receive the current spread and adjacent page images from the existing page-controller/data-source path.
2. Render those images as textures on two separate page meshes.
3. Report a completed turn as a direction-neutral event (left leaf / right leaf plus forward/backward intent).
4. Let `ReaderPagedViewController` resolve that event to its existing page-index and chapter-transition logic.
5. Refresh textures from the existing page controllers after navigation completes.

Do not duplicate page fetching, split-wide-image handling, isolation rules, progress tracking, preloading, OCR/dictionary lookup, or chapter transitions inside the renderer.

## Rendering approach

Use Metal rather than `UIPageViewController(.pageCurl)` for active double-page spreads. Each leaf is an independent mesh. A finger drag drives a cylindrical bend/deformation on that leaf only; a stationary center gutter is drawn above the page surfaces with a subtle spine shadow. The live overlay is layered over the existing page stack and remains non-interactive, while its pan recognizer is hosted by the page stack so existing page views remain in the hit-testing hierarchy.

## Milestones and acceptance checks

1. Build a standalone Metal view with two textured leaves and a fixed gutter.
2. Implement independent drag/curl geometry on each half, including both curl directions.
3. Verify cancellation and snap-back, completed-turn callbacks, and RTL/LTR mapping.
4. Test resize/orientation changes and memory/resource cleanup.
5. Connect live Aidoku page images and navigation while retaining the existing page controllers.
6. Compare against existing reader features: zoom, reload, wide-image splitting, isolated pages, page offsets, OCR/dictionary overlays, progress, preloading, and chapter previews/transitions.

## Compatibility and licensing

Do not copy Panels' proprietary implementation. Implement the observed interaction independently. Any third-party code or assets added later must have a verified compatible license and required notices. Avoid importing the old OpenGL ES implementation unchanged; the prototype is intended to use Metal.

## Current status

- Added an isolated `MTKView` renderer and Metal shader under `Paged/CenterSpine/`.
- Added two independent page meshes, per-leaf drag progress/direction, a fixed 12-point center gutter with a gradient spine shadow, and aspect-fit page sizing.
- Connected completed-turn callbacks to Aidoku's existing adjacent-page navigation path.
- Replaced the initial placeholder bend with a cylindrical page-wrap approximation and shaded curl surface.
- Gestures beginning in the center gutter are rejected so the spine remains stationary and non-interactive.
- Page undersides are intentionally rendered as plain, opaque warm paper; no reverse-side manga images are required.
- Added eased completion and snap-back animations driven by a display link.
- Connected the renderer as a temporary overlay inside the existing zoomed page stack. It receives the current left/right page images from the existing page controllers and refreshes them when page artwork changes.
- The overlay is non-interactive; its horizontal pan recognizer is attached to the page stack, leaving the existing page views and their OCR/dictionary interaction hierarchy in place. The overlay appears only during a curl and hides after completion or snap-back.
- Routed completed turns through Aidoku's existing adjacent-page data source, preserving uneven spreads, isolated pages, chapter previews, page offsets, and RTL/LTR direction.
- Disabled UIKit page-curl gestures only while the custom renderer is available on a double-page spread; single-page, vertical, and Metal-unavailable fallback paths retain UIKit gestures.
- Full book-turn geometry, gesture-conflict review, and device-level tuning remain outstanding.
- No build has been started, and no simulator or device behavior has been verified. The normal single-page reader and fallback branch remain untouched.
