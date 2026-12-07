# 《与你同框》V11.0「同框十一代 · 双人共生」全栈迭代定稿方案

- **分支与代码基线**：基于 `main`（`1348825`，`v10.0.0` 正式收口版）切出的 `feat/v11.0` 分支
- **目标版本**：`11.0.0+1100`
- **定稿日期**：2026-12-06
- **版本定位**：**从「单机竖屏照片画廊」代际跃迁为「情侣双人实时共同管理、端到端零知识加密、手机竖屏与平板横/竖屏皆高定、¥0 成本即刻可玩且一键预备上云的双人记忆空间」**。

---

## 1. 已拍板核心决策与五大工程铁律

1. **三档可插拔同步引擎（`CoupleSyncTransport`）全量落地**：
   - **¥0 同城/开发打磨**：`LanRealtimeTransport`（Android 原生 mDNS/NSD 自动发现 + 加密 WebSocket/HTTP 毫秒级实时直连）；
   - **¥0 异地无服务器内测**：`WebDavSyncTransport`（用户自填坚果云 / Nextcloud / NAS 等免费 WebDAV 做端到端加密自动双向同步）；
   - **未来一键商业上云**：`CloudSyncTransport` 客户端适配器 + `server_blueprint/`（Cloudflare Workers + Durable Objects + R2 0 出口流量费 7 接口服务端蓝图与 OpenAPI 3.1 / WebSocket 协议规范）。
2. **新一代零信任隐私护城河**：
   - 允许按需声明 `INTERNET`、`ACCESS_NETWORK_STATE`、`ACCESS_WIFI_STATE`、`CHANGE_WIFI_MULTICAST_STATE`；
   - 严格守住 `allowBackup="false"`、零 `FOREGROUND_SERVICE`、零广告/遥测/分析 SDK；
   - **单人未配对模式物理 0 字节外联** + 设置页内置「实时流量审计表」；
   - **全链路 E2EE 零知识加密**（RFC 7748 X25519 密钥交换 + HKDF-SHA256 + AES-256-GCM 空间主密钥加密，服务器/网盘全程不可读）；
   - **加密暗室（Vault）代码层硬隔离**，0% 接入同步队列。
3. **满血情侣双人共管生态（全选定稿）**：
   - 「2 位成员 × 手机/平板多设备」解耦模型、火漆扫码配对与 4 枚安全纹章验真、体面解绑各自完整留存副本；
   - 三层空间隔离（共管 / 私享 / 暗室）× 3 种相册协作模式（平等共管 / 策展人守护 / 惊喜盲盒筹备揭晓）；
   - 字段级 HLC/CRDT 并发合并 + Fractional Indexing 无冲突排序 + `sha256` 去重编年合册；
   - 三态双心收藏（单心 / Ta 偷偷喜欢 / 金色双人挚爱）、30 天共同回收站 + 挚爱保护锁 + 「仅在我这里隐藏」温情出口；
   - 明信片双人实时交换日记 & 留声连播 & 温柔已阅/已听微印、同框动态信箱、双人背靠背默契挑图（Couple Match）、跨手机/平板归一化坐标同屏翻相册（含指尖涟漪）、照片角落微光批注（Pin Note）、远程投递未拆封火漆时间胶囊与双视角 100 件恋爱小事；
   - 同步默认「极速省流（256px WebP 缩略图秒传 + 原图 Wi-Fi/按需补全）」，支持一键切换「Wi-Fi 全量原图双机镜像灾备」及「仅文字互动」。
4. **手机多尺寸零变动 + 平板横/竖屏高定 UI + 叠牌抽卡触感重塑**：
   - `AppWindowSpec` 5 档响应式布局引擎；**`360–599dp` 手机竖屏 100% 守住 V10 原排版一像素不变**，手机日常锁竖屏（看图/剧场/对比/同屏横屏），平板（`shortestSide >= 600dp`）全应用自由四向横竖旋转并保持旋转状态零丢失；
   - 平板横屏升级为 **左侧 `80dp` 极净悬浮导航轨 + 首页左桌台（40%）右相册墙（60%）+ 相册左扉页目录双栏 + 看图右侧对开明信片侧板 + 拾光/足迹/百事志/拼图/暗室横屏双栏 + 自适应右侧抽屉/居中弹窗 `GalleryModalSheet`**；
   - 首页相纸叠牌（`DeskAlbumDeckStack` & `CardSwapStack`）升级全机型防哑火逐原语映射、清晰双脉冲 `polaroid_drop` 抽卡触感、拖拽蓄力微震与可选轻纸片微音效（服从静音），顺手支持左右轻划切牌。
5. **十年级真增量底座 & 严格质量/包体红线**：
   - 真·行级 SQLite WAL 关系表（自动无损迁移 V8/V9/V10 老库）+ 多级磁盘 WebP 缩略图金字塔 + 四大超大型文件按领域拆骨；
   - 严禁引入 `package:flutter/material.dart`（统一 `package:material_ui/material_ui.dart`），保留 `applicationId = "com.withyou.couple_photo_prototype"` 老机覆盖兼容，单架构 `arm64-v8a` Release APK 净增量 `<= +1.5 MB`，通过 `scripts/verify_v11_release.ps1` 全量门禁并归档至 `C:\Users\momo\Desktop\11.0\`。

---

## 2. 四期闭环施工路线（M1 → M4）

- **V11-M1 · 真增量底座 + E2EE/CRDT 内核 + 全尺寸平板高定壳层 + 叠牌触感**：
  - `AndroidManifest.xml` 权限升级、`HapticCompositionEngine.kt` 逐原语降级与双脉冲 `polaroid_drop`、`CoupleCryptoEngine.kt`（RFC 7748 X25519 + HKDF + AES-256-GCM）、`LibraryRelationalDb.kt` 真行级 WAL 关系表与老库无损迁移、`ThumbPyramidCache.kt` 256px WebP 缩略图金字塔；
  - Dart 侧 `couple_space_model.dart`、`couple_sync_protocol.dart`、`couple_sync_merge_engine.dart`、`couple_space_store.dart`、`MockDualDeviceTransport` 双机并发冲突压测沙箱；
  - `AppWindowSpec` 5 档响应式引擎、解锁平板横竖屏、`DeskFloatingNavRail`、首页双栏桌台、自适应 `GalleryModalSheet`、时间线多列自适应、首页叠牌双脉冲抽卡触感与纸片微音效。
- **V11-M2 · ¥0 局域网毫秒级实时共管 + 核心共管 UI + 全站平板横屏对开精修**：
  - `LanSyncServerController.kt`（mDNS/NSD + RFC 6455 WebSocket + HTTP 加密分片直连）与 Dart `LanRealtimeTransport`、CAS 三级省流管线；
  - 火漆扫码配对与 4 枚纹章验真、多设备绑定与体面解绑、三层空间与 3 种协作模式、同框动态信箱、三态双心、共同回收站防误删 + 挚爱保护锁 + 仅我隐藏、明信片双人实时交换日记与已阅/已听微印；
  - 相册双栏目录、看图右侧对开明信片侧板、拾光/足迹/百事志/时间胶囊/拼图/暗室平板横屏 UI 全量落地。
- **V11-M3 · 情侣进阶协同玩法 + ¥0 异地 WebDAV 加密同步**：
  - 双人背靠背默契挑图（Couple Match）、跨手机/平板归一化坐标同屏翻相册（含指尖涟漪）、照片角落微光批注（Pin Note）、远程投递未拆封火漆时间胶囊、双视角 100 件恋爱小事；
  - `WebDavSyncController.kt` + `WebDavSyncTransport`（无锁 `ops/<memberId>/<cursor>.enc` + `blobs/<sha256>.enc` 全程密文同步）。
- **V11-M4 · 上云预备包 + 巨型文件拆骨收尾 + 6 端尺寸矩阵 + 全栈红队发布终审**：
  - `CloudSyncTransport` 适配器 + `server_blueprint/`（Cloudflare Workers + Durable Objects + R2 服务端代码模板与 OpenAPI 3.1 / WebSocket 契约文档）；
  - 同步健康与实时流量审计中心、OpLog 检查点压缩；
  - 6 组黄金屏幕矩阵全自动布局测试 + E2EE 零明文/防重放/暗室隔离红队终审 + `scripts/verify_v11_release.ps1` 7 关全绿并归档 Release APK 至 `C:\Users\momo\Desktop\11.0\`。
