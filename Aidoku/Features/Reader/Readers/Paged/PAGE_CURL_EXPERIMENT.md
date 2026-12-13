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
