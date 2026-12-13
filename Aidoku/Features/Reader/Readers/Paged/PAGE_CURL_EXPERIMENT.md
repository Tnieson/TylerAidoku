# Experimental Metal page-curl renderer

This folder contains an isolated Metal page-curl renderer for Aidoku's reader.

- The page is represented by a tessellated mesh rather than a rotating rectangle.
- A horizontal pan moves the curl boundary continuously.
- Releasing the gesture eases the sheet to a completed turn or back to its resting position.
- Front and reverse-side textures are supported. The shader switches to the reverse texture as the curl passes the halfway point.
- The curved surface receives soft shading and a narrow contact shadow near the fold.
- The mesh uses a cylinder-style bend and continues the reverse side flat after the curl.
- The renderer is not yet connected to Aidoku's chapter navigation or spread layout. It must compile and be validated on-device before it can replace the native reader.
- The next integration stage is to compose a two-page spread into one texture (including its center gutter), provide the next spread underneath the turning sheet, and route completed turns through Aidoku's existing page-index logic.
- Single-page mode should use the same renderer with one page texture, not a separate animation system.

The deformation is an original implementation informed by public descriptions of page-curl geometry. No Panels source code is used.

The open-source GMPageCurl project was reviewed as a technical reference: https://github.com/g00dm0us3/gmpagecurl-ios

## Snapshot handoff added

The existing page controllers now expose transition snapshots:
- `ReaderPageViewController.makePageSnapshot()` captures a single visible page at screen scale.
- `ReaderDoublePageViewController.makeCurlSheetSnapshot()` captures both pages and their center gutter as one image at screen scale.

These are the intended source textures for the same Metal curl engine in single- and double-page modes. They deliberately do not change the production navigation path yet. The next step is a transition coordinator that places the next page/spread underneath the curl, disables conflicting UIKit swipe handling only while the custom gesture owns the turn, and commits the turn through the existing page-index/navigation logic.

## Under-page rendering

The Metal view now accepts an optional `underPageImage` (or `underPage` when composing a spread). When provided, it draws that image as a full-screen background pass before drawing the deforming sheet mesh. This is the required layering model for the next spread to become visible as the current sheet curls away.

The background texture is optional for isolated renderer tests. Production integration must always provide the adjacent page/spread texture and update it before a gesture begins.

## First navigation integration pass

The paged reader now owns a hidden Metal transition surface attached above the native page controller. At rest it stays hidden and its pan recognizer is installed on the reader's host view, leaving ordinary page taps and zoom gestures available. During a horizontal drag it reveals the Metal renderer, uses a snapshot of the current page/spread as the turning sheet, and reveals the adjacent page/spread underneath.

Both adjacent directions are prepared. The existing reading-mode mapping chooses the appropriate target for RTL versus LTR, and a completed curl commits through `move(toPage:animated:)`, preserving Aidoku's page-index and progress path. The native page controller remains the source of truth for chapter data and navigation.

Double-page snapshots explicitly install both page views into the spread stack before capture so offscreen adjacent spreads are not accidentally captured as blank. Vertical reading mode continues to use the existing reader.

This is an integration prototype, not a verified production reader. Gesture arbitration with UIKit, snapshot fidelity, texture orientation, Metal shader compilation, and real-device performance still require an Xcode build and device test. Keep the native page-curl path available as the fallback until those checks pass.

## Gesture and snapshot hardening

The custom horizontal recognizer is now the sole page-turn gesture for this prototype; UIKit's native page-curl recognizers are disabled for horizontal paged reading, while programmatic page navigation remains intact. The custom recognizer can recognize alongside an unzoomed page scroll view, does not cancel ordinary touches, and refuses turns when there is no adjacent page in that direction. Vertical mode does not install the custom turn gesture.

Double-page snapshots now capture the full reader viewport rather than stretching the narrower page-stack bounds to screen size. This preserves page proportions and the visible center gutter. The back face defaults to a blank white texture, and the Metal view pauses rendering while hidden.

Still unverified: Xcode/Metal compilation, gesture arbitration on device, visual texture orientation, and actual page-turn feel/performance. This work remains isolated on the experiment branch; the stable baseline is unchanged.
