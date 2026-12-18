# V12.3 private photo sharing

## Scope and contract

The generic file share channel also handles generated documents. A request-scoped privacy flag is used only by the three photo sharing entry points. The user explicitly selects protected JPEG/PNG or the original. Original selection warns about metadata. Neither photo choice sends captions or album titles automatically. The native privacy path ignores any text supplied by callers.

A protected copy is streamed into a unique private cache file. Metadata segments and JPEG comments are removed, except for a reconstructed EXIF orientation tag. Any bytes after the JPEG end marker, including appended motion data, are discarded. Sources are never modified. Existing source files in the cache are protected from eviction. The entire batch is abandoned and newly-created copies removed on failure. The native share chooser is never called with an original as an automatic fallback.

The selected photo and path are rechecked after the choice dialog against the current album, trash, hidden state, local access and pairing record. Recheck live access through a per-request callback from the native worker after copying and before posting the chooser. Missing or failed callbacks abort and clean up. Registration ends when the method completes. A launched chooser cannot be recalled.

## Supported images and limits

Static JPEG with baseline, extended or progressive Huffman encoding, one or three components and no ICC or Adobe color marker. JPEG bytes are preserved without recompression. JPEG metadata and appended motion data are dropped. Static PNG copies validate CRCs and retain pixel and standard color chunks. Unsupported animated, EXIF or ICC-bearing PNG, HEIC, ICC-profile JPEG, Adobe-color JPEG and malformed files fail closed, with an explanation and explicit original choice available separately. Pixel content is not redacted. The feature does not claim universal color accuracy. Other generic shares and backups are unchanged.

This is a partial implementation of F-02. ICC color preservation, receiver-app verification and physical revocation testing are outstanding. This branch must not be considered feature-complete until these gaps are resolved or explicitly accepted for release.

## Validation

- PrivateJpegCopy JVM test passed for genuine decodable JPEG, EXIF GPS/device removal, orientation, XMP and comment removal, trailing data, corrupt JPEG, unsupported ICC and invalid PNG input to the JPEG parser and existing destination.
- Flutter choice and channel test passed, including narrow viewport with 2x text.
- Existing viewer, album and search share focused tests passed. Viewer test hides a photo while the dialog is open and verifies the share channel is never called.
- Focused Dart analysis passed. Android Debug Kotlin compilation passed. Static PNG pixel preservation, text removal, appended data removal, bad CRC, truncation, EXIF, ICC and animation rejection passed. The Flutter callback test checks revocation during copy and unregisters the channel after return. Device sharing and receiver inspection remain pending.
