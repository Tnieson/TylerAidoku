# Experimental Metal page-curl renderer

This folder contains an isolated first-pass Metal renderer for Aidoku's reader.

- The page is represented by a tessellated mesh rather than a rotating rectangle.
- A horizontal pan moves the curl boundary continuously.
- Releasing the gesture eases the sheet to a completed turn or back to its resting position.
- Front and reverse-side textures are supported.
- The mesh uses a cylinder-style bend and continues the reverse side flat after the curl.
- The renderer is not wired into the production reader yet. It must compile and be validated on-device before integration.
- The next implementation stage is to render a complete spread as one texture, preserving the center gutter, then connect page-turn completion to Aidoku's existing page index/navigation logic.

The deformation is an original implementation informed by public descriptions of page-curl geometry. No Panels source code is used.

The open-source GMPageCurl project was reviewed as a technical reference: https://github.com/g00dm0us3/gmpagecurl-ios
