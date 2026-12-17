# V12.2 stage 4 implementation contract

Follow V12_2_0_MASTER_PLAN and the N-38, N-30 and N-31 task cards in V12_2_0_FULL_IMPLEMENTATION_PLAN. Use the existing gallery sheets, tokens, renderers and local stores. Keep default appearance and existing exports. No cloud services, additional permissions or language switch.

1. N-38. Reuse an existing export surface for a year or all-time book. Select only public locally available originals and associated public stories, recheck eligibility during export. Encode 2400 x 1800 PNG spreads at 300 DPI serially with deterministic disposal, cancellation and honest partial counts. Verify dimensions, privacy, empty and sparse sets, order, errors and stopping before the next spread.
2. N-30. Respect system high contrast and persist an optional local override. Verify secondary contrast >= 4.5 across six themes and default behavior. Expose actionable Chinese semantics for flip, audio, map, triage and ordering and exclude private content.
3. N-31. Exercise compact and scaled surfaces per task card including book. Fix observed failures locally and preserve default layouts. Verify reachable actions, scrolling and resizing without overflow.
4. Verify static analysis, focused and full tests. Track physical TalkBack, 12-page memory delta <= 45 MiB, device frame pacing, temperature and actual print quality separately.
