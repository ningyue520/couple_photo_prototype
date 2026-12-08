# WithYou 3182 Couple Space Remediation

The reviewed candidate is `f93d2c4`, imported from the supplied 3182 review bundle. Keep this candidate's pairing and media features, the existing sync protocol, and compatibility with persisted snapshots.

## Acceptance

- Unbind retains local albums. A different relationship never receives old album data automatically. Legacy personal albums with ambiguous provenance remain personal. Sharing by explicit per-album action still works.
- Queued and in-flight work may send or encrypt only for the space that authorized it. Recheck space, transport, and visibility after asynchronous disk reads and before sending. Test switching spaces during a blocked media read and revoking album access before resumption. Replacing a transport in the same space preserves pending local edits. A late pull must not advance the active cursor, and an old pairing transport cannot stop the active native listener. Verify late starts after disposal and queued background stops after foreground recovery.
- The couple hub and sync center distinguish a verified binding, a live authenticated peer, and a completed sync. Pairing alone never marks the connection or sync step complete. Failed native listener startup and peer connection timeouts have distinct user feedback.
- Capture focused failures, run the targeted and full Dart suites, and verify Kotlin compilation and both merged manifests without packaging. Review the final diff and report hardware coverage separately.

## Release blockers requiring a device run

Both MuMu guests currently expose 10.0.2.15 on separate NATs. The installed candidate is 11.8.0 with Android versionCode 3182. Clipboard pairing can establish the relationship, but the earlier run did not establish an authenticated LAN session or receive an original photo. The patched checkout has not been installed.

The checkout declares 11.8.0+3183. The highest versionCode in the archived V11 APKs and on both MuMu instances was 3182. Verify that the signed candidate keeps versionCode 3183 or higher and uses the existing signing identity, then check that an in-place upgrade retains albums and the paired space. Android builds can override the checkout version.

On two devices with mutually reachable addresses on the same network, verify pairing, interactive sync, receipt of an original photo and whisper, and recovery from backgrounding or Wi-Fi loss. Unbind and pair with a different test account, then verify former albums stay local until explicitly shared.

## LAN 历史恢复支持范围（R8）

当局域网直连（LAN）对端通过 `sync_hello` 协商支持 `filteredCheckpointV1` 时，源端通过 `CoupleSyncMergeEngine.exportFilteredSnapshotForPeer` 导出安全过滤后的 CRDT 状态检查点，目标端合入后由 `CoupleLibraryBridge._onRemoteFilteredCheckpointMerged` 增量物化至本地图库、交互与仪式仓库。

### 支持恢复的 10 类共享实体

1. **共享相册元信息（`albums`）**：仅限 `layer == shared` 且 `!isSealedSurprise` 的共管相册标题、协作模式、策展人与已揭晓状态。
2. **共享照片记录与编年排序（`photos` / `photoIdAliases` / `photoFieldClocks`）**：活跃照片元数据（配文、地点、日期、天气、拍摄时间、`sha256` 去重别名、`FractionalIndex` 排序键）及已确认的媒体哈希代次（`thumbBlobEpoch` / `originalBlobEpoch`）与失效哈希墓碑集。
3. **共同回收站墓碑与删除时钟（`trashBin` / `trashClocks`）**：含 `isTrashed == true` 墓碑与权威删除时间 `deletedAtMs`，恢复后统一经 R1 确定性物化直接进入共享回收站，活跃相册保持 0 份且绝不复活。
4. **三态双心收藏（`heartClocks` / `likedByMemberIds`）**：同步双端点赞集合与本人布尔收藏态，保留挚爱保护锁依据。
5. **照片微语、交换日记、语音留声与莫兰迪选字高亮（`diaryById` / `diaryHighlightMemberSlots` / `pendingDiaryReceipts`）**：幂等物化微语文本、语音元数据与高亮区间，并按需通过活跃通道拉取共享语音音频。
6. **照片角落微光批注 / 图钉（`pinNotes` / `pinNoteClocks`）**：含活跃批注及已删除墓碑。
7. **恋爱百事志双视角打卡（`bucketRecords` / `bucketNoteClocks`）**：保留双方独立感言并集、完成状态与关联共享照片。
8. **远程火漆时间胶囊（`capsules`）**：保留 `v2_enc:` AEAD 密文封装与拆封态；已启封胶囊按需解密物化，未启封胶囊仅落密文封装。
9. **背靠背默契挑图会话与投票（`coTriageSessions` / `coTriageVoteClocks`）**：共享相册关联的挑图会话清单与双端投票状态。
10. **空间共享元信息（`anniversariesSnapshot` / `primaryAnniversaryDateSnapshot` / `memberDisplayNames` / `memberDevices` / `revokedDeviceClocks`）**：共享纪念日列表与主纪念日、成员昵称、授权设备列表及永久吊销设备墓碑（同成员多设备还额外同步归属本成员的 `hideClocks` 隐藏槽位）。

### 明确排除的 4 类隐私隔离范围

1. **个人私享相册及一切衍生数据（`SpaceIsolationLayer.personal`）**：包含用户显式设为私享的相册及解绑冻结保留的本地纪念册，其相册、照片、微语、语音、批注、回收站记录与挑图会话 100% 物理剥离，绝不导出或物化。
2. **未揭晓的惊喜盲盒筹备草稿（`SpaceIsolationLayer.surpriseDraft` / `isSealedSurprise == true`）**：在创作者主动揭晓前，盲盒相册、照片、媒体哈希、微语与语音均不进入检查点。
3. **隐私暗室与伪装暗室全部内容（`vault` / `.wyvm` / `.wyv` / `decoy` / `vault_staging` / `restore_tx` 等暗室路径与敏感载荷）**：经 `SyncSecurityGuard` 与桥接路径红线双层硬拦截，严禁进入检查点或共管同步。
4. **跨成员「仅在我这里隐藏」标记、未启封胶囊明文与本机私有绝对路径**：对伴侣通道彻底剥离 `hideClocks` 与 `hiddenByMemberIds`；未启封时间胶囊严禁提前解密明文正文落盘；本机私有文件系统绝对路径及纯本地设备 UI 偏好不随检查点同步。
