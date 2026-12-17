# Viewer final review

Verify that automatic motion previews start only after 350 milliseconds without a pointer. Releasing a long-held or cancelled touch must start a fresh settling interval. Manual playback, looping, scrolling, and viewer disposal must keep their existing behavior. Validate this through the real viewer and native-channel mocks, then run the related motion, flip, co-view and accessibility regressions.
