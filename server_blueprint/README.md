# 《与你同框》V11.1 零知识加密上云预备包（`server_blueprint/`）

> **定位**：面向未来公测与商业上线的生产级无服务器参考实现，基于 **Cloudflare Workers + Durable Objects（SQLite + WebSocket Hibernation）+ Cloudflare R2（0 出口流量费）**，与客户端 `CloudSyncTransport` 100% 契约对齐。  
> **现在即可 ¥0 起步**：V11.1 客户端默认使用 **局域网直连（`LanRealtimeTransport`）** 或 **自填 WebDAV（`WebDavSyncTransport`）**，无需部署本后端即可全功能运行；当未来准备对外提供一键云同步服务时，仅需 10 分钟即可按本指南一键上线。

---

## 1. 架构总览与完整零知识同步接口闭环

完整机器可读契约见 [`openapi.yaml`](./openapi.yaml)（OpenAPI 3.1.0 + WebSocket 信令扩展）。

| # | 接口路径 | 方法 | 作用 | 鉴权与固定时间窗口限流 |
|---|---|---|---|---|
| 1 | `/v1/health` | `GET` | 边缘节点探活、协议版本与 E2EE 强制状态协商 | 公开 |
| 2 | `/v1/pairing/rooms` | `POST` | 火漆配对房间创建（`create`）/ 伴侣或同成员新设备加入（`join`）/ 轮询（`poll`），10 分钟强一致 TTL，带防重入与失败补偿回滚 | `create` 10/min（IP 哈希）；`join` 15/min（IP 哈希 + 房级熔断）；`poll` Bearer + 30/min（`roomCode`） |
| 3 | `/v1/sessions/refresh` | `POST` | 设备会话滚动换签（Refresh Token Rotation，重放即吊销设备并即刻断 WS） | Refresh Token + 30/min（按 `deviceId` 隔离） |
| 4 | `/v1/spaces/{spaceId}/ops` | `GET` / `POST` | 端到端加密 CRDT OpLog 增量游标拉取与事务化幂等批量推送（含容量上限保护） | Bearer Token + 60/min（按 `deviceId` 隔离） |
| 5 | `/v1/spaces/{spaceId}/ws` | `GET (WS)` | Durable Objects 实时房间：密文 Op 广播 + 同屏加密信令 + 在线感知（单设备 1 连接、单空间上限 10 连接） | Bearer / `Sec-WebSocket-Protocol: withyou.v1, bearer.<token>` + 30 frames/s（按 `deviceId` 聚合） |
| 6 | `/v1/spaces/{spaceId}/blobs/presign` | `POST` | R2 密文块 CAS 秒传检测 + 短期预签名直传/下载 URL 签发（原生 SigV4 强制 `x-amz-checksum-sha256` 与 `If-None-Match: *`，配合 DO Alarm 自动对账预留配额） | Bearer Token + 120/min（按 `deviceId` 隔离） |
| 6b | `/v1/spaces/{spaceId}/blobs/commit` | `POST` | 原生 R2 直传后显式触发 `BLOB_BUCKET.head` 校验并将预留配额立即转正为 `committed` | Bearer Token + 120/min（按 `deviceId` 隔离） |
| 6c | `/v1/spaces/{spaceId}/blobs/{sha256}` | `PUT` / `GET` | 未配置 R2 S3 API Token 时的内部 HMAC 签名兜底路由（流式限长 + 真实 SHA-256 校验 + R2 不可变写 + 解绑/吊销实时校验） | HKDF 独立子密钥 URL 签名 + DO 活跃态实时核验 |
| 7 | `/v1/spaces/{spaceId}/quota` | `GET` | 空间存储配额、已用字节（对账后）、OpLog 游标水位与唯一在线设备数 | Bearer Token + 60/min（按 `deviceId` 隔离） |
| 8 | `/v1/spaces/{spaceId}/unbind` | `POST` | 单方面体面解除双人空间绑定：持久化 410 墓碑、吊销全设备、4410 广播关 WS，并调度 DO Alarm 7 天后物理清理 R2 与 `ops` | Bearer Token + 10/min（按 `deviceId` 隔离） |

---

## 2. 从零成本起步到商业上线一键部署指南

### 前置条件
- Node.js `>= 20.0.0`
- 一个免费的 Cloudflare 账号（开通 Workers & R2；Free Plan 即可完成全部部署与小规模验证）

### 步骤 1：安装依赖并登录 Wrangler
```bash
cd server_blueprint/cloudflare_worker
npm install
npx wrangler login
```

### 步骤 2：创建 R2 密文存储桶
> ⚠️ 修改桶名时，务必同步保持 `wrangler.toml` 中 `[vars].R2_BUCKET_NAME` 与 `[[r2_buckets]].bucket_name`（及 `[env.dev]` 对应项）一致。
```bash
npx wrangler r2 bucket create withyou-encrypted-blobs
npx wrangler r2 bucket create withyou-encrypted-blobs-preview
```

### 步骤 3：生成并注入主签名机密（严禁提交到 Git）
Worker 内部通过 **HKDF-SHA256** 从 `TOKEN_SIGNING_SECRET` 分别派生 JWT 令牌签名、Worker 中转 URL 签名与 IP 限流加盐哈希三套领域隔离的 256-bit 子密钥：
```bash
# 生成 32 字节（64 位十六进制）随机主密钥
node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"

# 写入 Cloudflare Secret（生产环境；开发环境加 --env dev）
npx wrangler secret put TOKEN_SIGNING_SECRET
```

### 步骤 4：（商业上线强烈推荐）开启原生 R2 SigV4 零代理直传
未配置下列密钥时，Worker 会自动退回到 **HKDF 子密钥 HMAC 签名短链直传 R2 Binding**（功能完全可用，含流式限长、真实 SHA-256 校验与不可变条件写，适合开发/小规模验证）。商业上线建议在 Cloudflare 控制台创建一个仅对 `withyou-encrypted-blobs` 有读写权限的 R2 API Token，并注入以下 3 个 Secret，让原生移动端客户端（Dart `HttpClient`）直连 R2 边缘节点并由 R2 边缘强制核验 `x-amz-checksum-sha256` 与 `If-None-Match: *`，实现 **Worker 零媒体带宽消耗**：
> 注：原生 SigV4 `PUT` 签名头包含 `Content-Length`（受浏览器 Fetch 规范限制无法在浏览器 JS 中手动设置），该模式专为原生移动端（Android / iOS / 桌面 Dart 客户端）设计。

```bash
npx wrangler secret put R2_ACCOUNT_ID
npx wrangler secret put R2_S3_ACCESS_KEY_ID
npx wrangler secret put R2_S3_SECRET_ACCESS_KEY
```

### 步骤 5：类型检查、本地联调与环境隔离部署
`wrangler.toml` 生产默认设置 `workers_dev = false`（防止绕过自定义域名 WAF）并关闭请求级 URL 采样（防 Query 凭证落日志），同时配置 `[limits] cpu_ms = 50` 且移除冗余 `nodejs_compat`；开发调试统一通过 `[env.dev]` 隔离：
```bash
# 1. TypeScript 严格类型校验
npm run typecheck

# 2. 本地开发联调（自动使用 --env dev）
npm run dev

# 3. 发布到开发验证环境（开启 workers.dev）
npm run deploy:dev

# 4. 生产上线前先在 wrangler.toml 取消注释并配置自定义域名 routes，再发布生产环境
npm run deploy
```

### 步骤 6：接入客户端 `CloudSyncTransport`
1. 在 `wrangler.toml` 绑定自定义 HTTPS 域名（如 `https://sync.yourdomain.com`，并配置 Cloudflare WAF / Rate Limiting；客户端强制拒绝明文 `http://` 与内网 SSRF 地址）；
2. 调用 `GET https://sync.yourdomain.com/v1/health` 验证返回 `{"status":"ok","e2eeRequired":true,"zeroKnowledge":true,...}`；
3. 在客户端同步设置中填入该 HTTPS 地址，即可从局域网/WebDAV 无缝切换为云端毫秒实时同步。

---

## 3. 零成本起步到商业规模费用核算表（USD / 月）

> **测算口径**（基于 Cloudflare 官方公开定价与 V11.1「极速省流」默认策略）：
> - 默认每对情侣使用 `fastSaver`（256px WebP 缩略图约 25 KB/张，原图按需/Wi-Fi 补全），平均每对活跃情侣云端密文占用按 **2 GB**、月新增 150 张照片 + 2,000 条 OpLog、每日同屏 10 分钟（WebSocket Hibernation 空闲零计费）估算；
> - **核心红利**：Cloudflare R2 **出口流量费（Egress）永远为 $0**，彻底消除传统对象存储（S3/OSS/COS）相册频繁刷图导致的「天价下行流量账单」。

| 规模档位 | 适用阶段 | Workers + DO 基础费 | R2 存储费（$0.015/GB·月） | R2 读写请求费（Class A/B） | 出口流量费 | 预估月总成本 | 单对情侣月成本 |
|---|---|---:|---:|---:|---:|---:|---:|
| **≤ 5 对情侣（≤ 10 GB）** | 个人自用 / 内测起步 | **$0**（Free Plan） | **$0**（10 GB 免费） | **$0**（免费额度内） | **$0** | **$0 / 月** | **¥0** |
| **100 对情侣（~200 GB）** | 种子用户公测 | $5.00（Paid Plan 起步） | $2.85 | ~$0.15 | **$0** | **~$8.00 / 月** | ~$0.08（¥0.58） |
| **1,000 对情侣（~2 TB）** | 早期商业化 | $5.00 + ~$3.50 DO/Op | $29.85 | ~$1.50 | **$0** | **~$39.85 / 月** | ~$0.04（¥0.29） |
| **10,000 对情侣（~20 TB）** | 成长规模化 | $5.00 + ~$35 DO/Op | $300.00 | ~$15.00 | **$0** | **~$355 / 月** | ~$0.036（¥0.26） |
| **100,000 对情侣（~200 TB）** | 大规模商业运营 | $5.00 + ~$320 DO/Op | $3,000.00 | ~$150.00 | **$0** | **~$3,475 / 月** | ~$0.035（¥0.25） |

> 💡 **成本优化与反滥用建议**：
> - 开启客户端 `fastSaver`（默认仅同步缩略图与元数据）时，单对情侣存储通常低于 **300 MB**，商业成本可再降 **85%**；
> - 解绑空间默认在 7 天墓碑宽限期后由 `CoupleRoomDO` Alarm 自动物理清理 R2 密文对象与 `ops` 表，杜绝孤儿账单堆积；
> - 商业公测前建议在自定义域名 WAF / 边缘入口叠加应用完整性证明（Android Play Integrity / Apple App Attest）限制匿名创空间速率。

---

## 4. 端到端零知识与深度纵深安全架构说明

1. **零明文、零密钥留存（Zero-Knowledge E2EE）**
   - 空间主密钥（SMK）仅由情侣双方设备经 **RFC 7748 X25519 + HKDF-SHA256** 派生并在本地 Android Keystore 硬件加密保存，**永不上传服务器**。
   - Worker 入口内置 Fail-Closed 的 `inspectZeroKnowledgeViolation()`（嵌套深度超 8 层直接拒绝，跳过已验证合法 Base64 的高熵密文值避免随机密文误杀）与严格字段白名单，拦截业务明文键（`caption`、`diary`、`albumName`、`whisper`、`spaceMasterKey` 等）及非 `application/octet-stream` 媒体上传（`400 E2EE_PLAINTEXT_REJECTED`）。
   - 所有 Base64 加密载荷均校验真实解码字节数（32B X25519 公钥、12B GCM Nonce、16B GCM AuthTag、≥16B 密文），拒绝全 `=` 伪密文；`hlc` 严格匹配 `^\d{15}:\d{6}:[a-zA-Z0-9_-]{4,64}$`。
   - 同屏翻相册信令（`co_view_signal`）强制非空 16B `authTagB64`，支持最长 128 字符 `signalId`，透传 `senderMemberId` 与 `ttlMs`，瞬态转发不落盘。

2. **暗室（Vault）代码层与协议层双重硬隔离**
   - 客户端暗室不进入同步队列；
   - 服务端在路由、多轮 URL 解码检测、JSON 递归扫描、OpId/SignalId 校验中硬拦截任何含 `vault` / `decoy` / `.wyv` / `.wyvm` / `..` / `\` / NUL 字节的请求，立即返回 `400 VAULT_ISOLATION_VIOLATION`。

3. **设备会话、CAS 完整性与防并发竞态保护**
   - 主密钥经 HKDF-SHA256 领域分离为 JWT、Blob Relay 与 IP 限流盐三套子密钥；JWT 限制最大 2048 字符并严格校验 Header（`alg: HS256, typ: WY`）与常量时间验签；
   - Refresh Token 采用单次滚动换签：自动清理过期历史 `jti`，检测到重放立即吊销设备并强断开该设备所有 WS 连接（`4401 DEVICE_REVOKED`）；
   - `CoupleRoomDO /register-device` 严禁覆写他人 `device_id` 或复活已吊销设备；`PairingRoomDO /join` 保证 `storage.get` 到 `storage.put` 零非 storage `await` 消除 Input Gate 重入，失败自动 `/rollback-join`；
   - R2 密文上传实行双模式 CAS 完整性闭环（原生 SigV4 绑定 `x-amz-checksum-sha256` + `If-None-Match: *`；Worker 兜底流式读取校验真实 SHA-256 + `onlyIf: { etagDoesNotMatch: '*' }`），`CoupleRoomDO.alarm()` 自动以 `BLOB_BUCKET.head` 对账到期 `reserved` 预留防止配额架空；
   - WebSocket 每帧强复核空间解绑、设备激活与 Token 有效期，单设备限 1 条连接（新连 `4409 REPLACED` 关旧连）、单空间限 10 条连接，每帧流式/字节限长与 OpLog 容量配额全面防 DoS。

4. **流式防 OOM 与分维度固定时间窗口限流**
   - 全部 JSON 与中转二进制请求体均通过 `ReadableStream` 流式限长读取（按 UTF-8 真实字节数，超限立刻 `reader.cancel()` 返回 `413`），杜绝 Chunked 大包引发 Worker 128 MB OOM；
   - 配对限流按动作隔离（`create` 10/min IP 哈希、`join` 15/min IP 哈希、`poll` 30/min `roomCode`），IP 限流 DO 使用加盐哈希命名并 120 秒后由 Alarm 自动物理销毁，不留存明文公网 IP；
   - 空间内 `refresh`、`ops`（REST + WS）、`presign`/`commit`、`quota`、`unbind` 均按 `deviceId` 维度独立计数，防止单一异常设备拖垮伴侣。
