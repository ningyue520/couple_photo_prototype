# QA 5226 service review

Scope is the service-layer diff from 42ac74e to bd98714. Review storage, synchronization, exports and privacy boundaries with existing contracts. Fix confirmed defects with targeted regression tests. Preserve unrelated work and APIs. Device behavior remains subject to physical acceptance.

## Coverage and findings

- Reviewed complete files album_order_helper.dart, library_photo_edits.dart, motion_loop_governor.dart, charging_idle_clock_trigger.dart, motion_playback_preferences.dart, sync/media_reference_guard.dart, sync/lan_control_frame_crypto.dart, sync/lan_partner_proof.dart, sync/couple_library_bridge_cache.dart, guest_showcase_lock_controller.dart, rituals_widget_snapshot.dart. Reviewed changed hunks of offline_vision_service.dart, library_query_selector.dart, rituals_store.dart and postcard_batch_print_renderer.dart. Reviewed targeted portions of duplicate_photo_merge_guard.dart and duplicate_photo_merge_service.dart. Remaining service files and unexamined portions still require independent review.
- Fixed a verified year sort error for albums with no date. A photo captured just after midnight in UTC+8 was categorized in the previous year. Prefer a valid displayed date, then use the captured offset with the epoch. Reject invalid dates and out-of-range epochs. The prior album date precedence remains unchanged.
- Two new year tests failed before the fix and passed afterward. All 13 focused year and existing album reorder tests passed. No physical device validation was attempted.
- Reviewed all changed lines in sync/couple_library_bridge.dart, sync/couple_library_bridge_motion_ext.dart, sync/couple_sync_protocol.dart, sync/lan_persistent_resume_store.dart, sync/library_bridge/couple_library_bridge_part_01.dart through part_07.dart, sync/merge_engine/couple_sync_merge_engine_part_01.dart through part_06.dart where changed, and sync/space_store/couple_space_store_part_07.dart through part_11.dart where changed.
- Fixed weatherTag being resent with a stale value on media retry. A two-device simulated regression failed before the change and passed afterwards, together with four prior sync tests.
