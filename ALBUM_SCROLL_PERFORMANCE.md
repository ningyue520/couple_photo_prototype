# Editorial album scroll performance

## Scope

Build editorial photo cards through one lazy sliver. Keep chapter boundaries, photo order, card geometry, selection, viewer transitions, and the closing section. The album model and storage contract stay compatible.

## Implementation

1. Reproduce eager widget creation with a 1,000-photo album fixture.
2. Calculate chapter-start positions from photo metadata. Build each photo and its existing heading or leading spacer in the sliver delegate.
3. Verify that scrolling builds later photos in order and preserves headings across untagged photos. Run the existing viewer, layout, and selection tests.

## Acceptance

- The fixture builds fewer than 20 photo cards before scrolling. Earlier cards leave the widget tree after scrolling beyond the viewport cache.
- The same chapter tag after an untagged photo does not repeat its heading. A changed chapter tag still starts a new chapter.
- Flutter analysis and the full test suite remain green. Measure first usable frame and missed frame deadlines separately in a profile build on Android.
