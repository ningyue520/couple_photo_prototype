/**
 * 《与你同框》V11.1 端到端零知识加密情侣同步后端（Cloudflare Workers + Durable Objects + R2）
 *
 * 严格遵循 `../openapi.yaml`（OpenAPI 3.1 + WebSocket 信令规范），覆盖完整零知识同步闭环接口：
 *  1. GET  /v1/health                         健康检查与协议协商
 *  2. POST /v1/pairing/rooms                  火漆配对房间创建 / 加入 / 轮询（10 分钟强一致 TTL，防并发双花与补偿回滚）
 *  3. POST /v1/sessions/refresh               设备会话滚动换签（Refresh Token Rotation + 防重放 + 即时断 WS）
 *  4. GET|POST /v1/spaces/:spaceId/ops        加密 OpLog 增量游标拉取与事务化幂等推送
 *  5. GET  /v1/spaces/:spaceId/ws             Durable Object WebSocket 实时广播与归一化同屏加密信令
 *  6. POST /v1/spaces/:spaceId/blobs/presign  R2 密文块 CAS 去重与预签名直传/下载 URL 签发（SigV4 摘要/不可变写 + Alarm 对账）
 *     + POST /v1/spaces/:spaceId/blobs/commit 原生 R2 直传显式配额转正接口
 *     + PUT|GET /v1/spaces/:spaceId/blobs/:sha256 未配置 S3 Key 时的流式 SHA-256 校验 HMAC 中转兜底
 *  7. GET  /v1/spaces/:spaceId/quota          空间配额、游标水位与在线设备状态
 *  8. POST /v1/spaces/:spaceId/unbind         单方面体面解除绑定（410 墓碑 + 实时广播 + 延迟清理 R2 与 OpLog）
 *
 * 零知识安全红线：
 *  - 服务端永不接触用户明文、空间主密钥（SMK）或私钥；
 *  - Fail-Closed 零知识与暗室物理隔离守卫，同时跳过已验证合法 Base64 密文值防止高熵随机串误杀；
 *  - R2 仅存储 `spaces/<spaceId>/blobs/<sha256>.enc`，强制 `application/octet-stream`、CAS 真实 SHA-256 校验与不可变条件写；
 *  - 所有请求体均采用流式限长读取防 OOM，按设备 / IP 哈希 / 动作维度隔离固定时间窗口限流。
 */

export interface Env {
  COUPLE_ROOMS: DurableObjectNamespace;
  PAIRING_ROOMS: DurableObjectNamespace;
  /**
   * 全局成员级 1v1 单偶制排他绑定锁 Durable Object（已在 wrangler.toml 顶层与 [env.dev] 绑定并迁移）。
   */
  MEMBER_BINDINGS?: DurableObjectNamespace;
  BLOB_BUCKET: R2Bucket;

  API_VERSION: string;
  PROTOCOL_VERSION: string;
  ENVIRONMENT?: string;
  DEFAULT_SPACE_QUOTA_BYTES?: string;
  MAX_BLOB_BYTES?: string;
  PRESIGN_TTL_SECONDS?: string;
  ACCESS_TOKEN_TTL_SECONDS?: string;
  REFRESH_TOKEN_TTL_SECONDS?: string;
  PAIRING_ROOM_TTL_SECONDS?: string;
  UNBIND_CLEANUP_GRACE_SECONDS?: string;
  RATE_LIMIT_OPS_PER_MINUTE?: string;
  RATE_LIMIT_PRESIGN_PER_MINUTE?: string;
  RATE_LIMIT_WS_FRAMES_PER_SECOND?: string;
  R2_BUCKET_NAME?: string;
  R2_REGION?: string;

  // 通过 `wrangler secret put` 注入
  TOKEN_SIGNING_SECRET: string;
  R2_ACCOUNT_ID?: string;
  R2_S3_ACCESS_KEY_ID?: string;
  R2_S3_SECRET_ACCESS_KEY?: string;
}

interface TokenPayload {
  typ: 'access' | 'refresh';
  jti: string;
  sid: string;
  mid: string;
  did: string;
  iat: number;
  exp: number;
}

interface EncryptedOpEnvelope {
  protocolVersion: 1;
  opId: string;
  hlc: string;
  senderMemberId: string;
  senderDeviceId: string;
  keyVersion: number;
  nonceB64: string;
  ciphertextB64: string;
  aadB64?: string;
  authTagB64?: string;
  sentAtMs?: number;
  opCount?: number;
  contentDigest?: string;
}

interface WsAttachment {
  spaceId: string;
  memberId: string;
  deviceId: string;
  connectedAtMs: number;
  tokenExpiresAtMs: number;
}

type BlobTier = 'thumb' | 'preview' | 'original' | 'voice';
type PairingJoinMode = 'partner' | 'same_member_device';

const SPACE_ID_RE = /^[a-zA-Z0-9_-]{8,64}$/;
const MEMBER_OR_DEVICE_ID_RE = /^[a-zA-Z0-9_-]{4,64}$/;
const ROOM_CODE_RE = /^[A-Z0-9]{6,12}$/;
const OP_ID_RE = /^[a-zA-Z0-9_.:-]{8,128}$/;
const SIGNAL_ID_RE = /^[a-zA-Z0-9_.:-]{4,128}$/;
const HLC_RE = /^\d{15}:\d{6}:[a-zA-Z0-9_-]{4,64}$/;
const SHA256_HEX_RE = /^[a-f0-9]{64}$/;
const UNSIGNED_INT_RE = /^\d+$/;
const STRICT_BASE64_RE = /^[A-Za-z0-9+/_-]+={0,2}$/;
const ROOM_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const ALLOWED_BLOB_TIERS = new Set<string>(['thumb', 'preview', 'original', 'voice']);

const MAX_JSON_BODY_BYTES = 512 * 1024;
const MAX_UNBIND_BODY_BYTES = 4 * 1024;
const MAX_WS_FRAME_BYTES = 256 * 1024;
const MAX_ENVELOPE_CIPHERTEXT_B64 = 175_000;
const MAX_CO_VIEW_CIPHERTEXT_B64 = 65_536;
const MIN_E2EE_BLOB_BYTES = 28; // 12B Nonce + 16B GCM Tag
const MAX_TOKEN_LENGTH = 2048;
const MAX_INSPECT_DEPTH = 8;
const MAX_MEMBERS_PER_SPACE = 2;
const MAX_DEVICES_PER_MEMBER = 5;
const MAX_WS_CONNECTIONS_PER_SPACE = 10;
const MAX_OPS_ROWS_PER_SPACE = 50_000;
const MAX_OPS_BYTES_PER_SPACE = 64 * 1024 * 1024; // 64 MiB DO SQLite OpLog 容量上限
const DEFAULT_UNBIND_CLEANUP_GRACE_SECONDS = 7 * 24 * 60 * 60; // 解绑后保留 7 天墓碑宽限，到期自动清理 R2 与 ops
const MAX_PAIRING_CREATE_RETRIES = 3;
const MAX_PAIRING_FAILED_JOIN_ATTEMPTS = 10;

const HKDF_SALT = 'withyou-v11-hkdf-domain-salt-v1';
const HKDF_INFO_JWT = 'withyou:v1:jwt-token-signing';
const HKDF_INFO_BLOB_RELAY = 'withyou:v1:blob-relay-url-signing';
const HKDF_INFO_IP_RL_SALT = 'withyou:v1:ip-rate-limit-salt';
const HKDF_INFO_INTERNAL_DO_AUTH = 'withyou:v11.2:internal-do-auth';
const HKDF_INFO_UNBIND_RELEASE = 'withyou:v11.2:unbind-release-token';
const INTERNAL_DO_AUTH_HEADER = 'x-wy-internal-auth';
const INTERNAL_DO_AUTH_TS_HEADER = 'x-wy-internal-ts';
const INTERNAL_DO_AUTH_SHARD_HEADER = 'x-wy-internal-shard';
const INTERNAL_DO_AUTH_MAX_SKEW_MS = 60_000;
const DEFAULT_MEMBER_CLAIM_LEASE_TTL_MS = 60_000;

const FORBIDDEN_PLAINTEXT_KEYS = new Set<string>([
  'plaintext',
  'plain',
  'caption',
  'diary',
  'note',
  'story',
  'photopath',
  'localpath',
  'filepath',
  'vault',
  'vaultpath',
  'vaultid',
  'vaultmedia',
  'spacemasterkey',
  'masterkey',
  'privatekey',
  'secretkey',
  'password',
  'passcode',
  'pin',
  'albumname',
  'photoname',
  'filename',
  'title',
  'whisper',
  'memo',
  'nickname',
  'devicename',
  'message',
  'text',
  'body',
  'content',
  'description',
  'location',
  'address',
  'latitude',
  'longitude',
  'gps',
  'exif',
  'thumbnail',
  'image',
  'photo',
  'audio',
  'voice',
  'transcript',
  'comment',
  'tag',
  'tags',
  'decoy',
  'decoypin',
  'decoypasscode',
  'recoverykey',
  'seed',
  'mnemonic',
]);

/**
 * 经严格 Base64 校验后可跳过关键字子串扫描的高熵密文/公钥字段（防止随机 AES-GCM 密文撞中 `vault/` 等片段导致误杀）。
 */
const OPAQUE_CIPHERTEXT_B64_KEYS = new Set<string>([
  'ciphertextb64',
  'nonceb64',
  'authtagb64',
  'aadb64',
  'handshakeciphertextb64',
  'identitypublickeyb64',
]);

const ALLOWED_ENVELOPE_KEYS = new Set<string>([
  'protocolVersion',
  'opId',
  'hlc',
  'senderMemberId',
  'senderDeviceId',
  'keyVersion',
  'nonceB64',
  'ciphertextB64',
  'aadB64',
  'authTagB64',
  'sentAtMs',
  'opCount',
  'contentDigest',
]);

const ALLOWED_PAIRING_CREATE_KEYS = new Set<string>([
  'action',
  'spaceId',
  'memberId',
  'deviceId',
  'identityPublicKeyB64',
  'handshakeCiphertextB64',
  'securityEmblemHash',
  'ttlSeconds',
]);

const ALLOWED_PAIRING_JOIN_KEYS = new Set<string>([
  'action',
  'roomCode',
  'memberId',
  'deviceId',
  'identityPublicKeyB64',
  'handshakeCiphertextB64',
  'securityEmblemHash',
  'joinMode',
]);

const ALLOWED_PAIRING_POLL_KEYS = new Set<string>(['action', 'roomCode']);

const ALLOWED_REFRESH_KEYS = new Set<string>(['spaceId', 'memberId', 'deviceId', 'refreshToken']);

const ALLOWED_OP_PUSH_KEYS = new Set<string>([
  'protocolVersion',
  'deviceId',
  'clientCursor',
  'envelopes',
]);

const ALLOWED_BLOB_PRESIGN_KEYS = new Set<string>([
  'operation',
  'sha256',
  'contentLength',
  'contentType',
  'tier',
]);

const ALLOWED_BLOB_COMMIT_KEYS = new Set<string>(['sha256', 'tier']);

const ALLOWED_UNBIND_KEYS = new Set<string>([
  'keepCompleteLocalCopy',
  'reason',
  'unbindProof',
  'unboundAtMs',
]);

const ALLOWED_DEVICE_REVOKE_KEYS = new Set<string>(['reason']);

const ALLOWED_WS_PING_KEYS = new Set<string>(['type', 'clientTimeMs']);
const ALLOWED_WS_OP_PUSH_KEYS = new Set<string>(['type', 'requestId', 'envelopes']);
const ALLOWED_WS_CO_VIEW_KEYS = new Set<string>([
  'type',
  'signalId',
  'senderMemberId',
  'senderDeviceId',
  'keyVersion',
  'nonceB64',
  'ciphertextB64',
  'authTagB64',
  'aadB64',
  'ttlMs',
  'sentAtMs',
]);

// ============================================================================
// 基础工具、流式限长读取与零知识守卫
// ============================================================================

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

function toArrayBufferView(bytes: Uint8Array): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(bytes.byteLength);
  out.set(bytes);
  return out;
}

function encodeUtf8(input: string): Uint8Array<ArrayBuffer> {
  return toArrayBufferView(textEncoder.encode(input));
}

function parsePositiveInt(raw: string | undefined, fallback: number): number {
  if (!raw || !UNSIGNED_INT_RE.test(raw.trim())) return fallback;
  const parsed = Number.parseInt(raw.trim(), 10);
  return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : fallback;
}

function parseStrictNonNegativeInt(raw: string | null): number | null {
  if (raw === null) return null;
  const trimmed = raw.trim();
  if (!UNSIGNED_INT_RE.test(trimmed)) return null;
  const parsed = Number.parseInt(trimmed, 10);
  return Number.isSafeInteger(parsed) && parsed >= 0 ? parsed : null;
}

function clampPresignTtlSeconds(env: Env): number {
  const raw = parsePositiveInt(env.PRESIGN_TTL_SECONDS, 300);
  return Math.max(30, Math.min(900, raw));
}

function normalizePath(pathname: string): string {
  return pathname.replace(/\/+$/, '') || '/';
}

function isDevEnvironment(env: Env): boolean {
  const value = (env.ENVIRONMENT ?? '').trim().toLowerCase();
  return value === 'dev' || value === 'development' || value === 'local' || value === 'test';
}

function hasOnlyAllowedKeys(obj: Record<string, unknown>, allowed: ReadonlySet<string>): boolean {
  for (const key of Object.keys(obj)) {
    if (!allowed.has(key)) return false;
  }
  return true;
}

function jsonResponse(
  body: unknown,
  status = 200,
  extraHeaders: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      'x-content-type-options': 'nosniff',
      'x-withyou-e2ee': 'zero-knowledge-v1',
      ...extraHeaders,
    },
  });
}

function errorResponse(
  status: number,
  error: string,
  message: string,
  retryAfterSeconds?: number,
  extraHeaders: Record<string, string> = {},
): Response {
  const headers: Record<string, string> = { ...extraHeaders };
  const payload: Record<string, unknown> = { error, message };
  if (retryAfterSeconds !== undefined) {
    headers['Retry-After'] = String(retryAfterSeconds);
    payload.retryAfterSeconds = retryAfterSeconds;
  }
  return jsonResponse(payload, status, headers);
}

function methodNotAllowedResponse(allowedMethods: readonly string[]): Response {
  return errorResponse(
    405,
    'METHOD_NOT_ALLOWED',
    `Method not allowed. Allowed: ${allowedMethods.join(', ')}.`,
    undefined,
    { Allow: allowedMethods.join(', ') },
  );
}

/**
 * 严格解码标准 Base64 / Base64Url 字符串为真实字节序列。
 * 拒绝全 `=` 填充伪串、非法字符与非法余数长度。
 */
function decodeStrictBase64(input: string): Uint8Array<ArrayBuffer> | null {
  if (input.length === 0 || !STRICT_BASE64_RE.test(input)) {
    return null;
  }
  const firstPad = input.indexOf('=');
  if (firstPad !== -1) {
    if (input.length % 4 !== 0) return null;
    for (let i = firstPad; i < input.length; i += 1) {
      if (input[i] !== '=') return null;
    }
  }
  const dataLen = firstPad === -1 ? input.length : firstPad;
  if (dataLen === 0 || dataLen % 4 === 1) {
    return null;
  }
  const normalized = input.replace(/-/g, '+').replace(/_/g, '/');
  const padLength = (4 - (normalized.length % 4)) % 4;
  const padded = normalized + '='.repeat(padLength);
  try {
    const binary = atob(padded);
    if (binary.length === 0) return null;
    const out = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i += 1) {
      out[i] = binary.charCodeAt(i);
    }
    return out;
  } catch {
    return null;
  }
}

function safeMultiDecodeUri(raw: string): string {
  let current = raw;
  for (let i = 0; i < 3; i += 1) {
    let next = current;
    try {
      next = decodeURIComponent(current);
    } catch {
      // 对含部分畸形百分号的串，逐个替换合法 %XX 防止逃逸绕过
      next = current.replace(/%[0-9a-fA-F]{2}/g, (seq) => {
        try {
          return decodeURIComponent(seq);
        } catch {
          return seq;
        }
      });
    }
    if (next === current) break;
    current = next;
  }
  return current;
}

function containsVaultOrTraversal(value: string): boolean {
  const rawLower = value.toLowerCase();
  if (
    rawLower.includes('\u0000') ||
    rawLower.includes('%00') ||
    rawLower.includes('%2e') ||
    rawLower.includes('%2f') ||
    rawLower.includes('%5c')
  ) {
    return true;
  }
  const decodedLower = safeMultiDecodeUri(value).toLowerCase();
  return (
    decodedLower.includes('\u0000') ||
    decodedLower.includes('vault') ||
    decodedLower.includes('.wyvm') ||
    decodedLower.includes('.wyv') ||
    decodedLower.includes('decoy') ||
    decodedLower.includes('..') ||
    decodedLower.includes('\\')
  );
}

function assertValidSpaceId(spaceId: string): string | null {
  if (!SPACE_ID_RE.test(spaceId)) {
    return 'Invalid spaceId format.';
  }
  if (containsVaultOrTraversal(spaceId)) {
    return 'VAULT_ISOLATION_VIOLATION';
  }
  return null;
}

function assertValidMemberOrDeviceId(id: string): boolean {
  return MEMBER_OR_DEVICE_ID_RE.test(id) && !containsVaultOrTraversal(id);
}

/**
 * 递归检查请求对象是否违反 E2EE 零知识或暗室物理隔离红线（Fail-Closed）。
 * - 深度超过 MAX_INSPECT_DEPTH 时直接拒绝（不再 Fail-Open 放行）；
 * - 对已验证为合法 Base64 的高熵密文/公钥字段跳过子串关键字匹配，避免随机 AES-GCM 密文误杀。
 */
function inspectZeroKnowledgeViolation(
  node: unknown,
  depth = 0,
): 'VAULT_ISOLATION_VIOLATION' | 'E2EE_PLAINTEXT_REJECTED' | 'DEPTH_LIMIT_EXCEEDED' | null {
  if (depth > MAX_INSPECT_DEPTH) {
    return 'DEPTH_LIMIT_EXCEEDED';
  }
  if (node === null || node === undefined) {
    return null;
  }
  if (typeof node === 'string') {
    if (containsVaultOrTraversal(node)) {
      return 'VAULT_ISOLATION_VIOLATION';
    }
    return null;
  }
  if (Array.isArray(node)) {
    for (const item of node) {
      const hit = inspectZeroKnowledgeViolation(item, depth + 1);
      if (hit) return hit;
    }
    return null;
  }
  if (typeof node === 'object') {
    for (const [key, value] of Object.entries(node as Record<string, unknown>)) {
      const normalized = key.toLowerCase();
      if (normalized.includes('vault') || normalized.includes('decoy') || containsVaultOrTraversal(key)) {
        return 'VAULT_ISOLATION_VIOLATION';
      }
      if (FORBIDDEN_PLAINTEXT_KEYS.has(normalized)) {
        return 'E2EE_PLAINTEXT_REJECTED';
      }
      // 高熵 Base64 密文/公钥字段若本身是合法 Base64，则不对其随机字节做明文子串扫描
      if (
        OPAQUE_CIPHERTEXT_B64_KEYS.has(normalized) &&
        typeof value === 'string' &&
        (value.length === 0 || decodeStrictBase64(value) !== null)
      ) {
        continue;
      }
      const hit = inspectZeroKnowledgeViolation(value, depth + 1);
      if (hit) return hit;
    }
  }
  return null;
}

/**
 * 基于 ReadableStream 的严格流式限长读取，彻底杜绝 Chunked 大包引发 Worker 128 MB OOM。
 */
async function readBytesWithLimit(
  request: Request,
  maxBytes: number,
  tooLargeMessage = 'Request payload exceeds size limit.',
): Promise<{ ok: true; bytes: Uint8Array<ArrayBuffer> } | { ok: false; response: Response }> {
  const clHeader = request.headers.get('content-length');
  if (clHeader !== null) {
    const parsedLen = parseStrictNonNegativeInt(clHeader);
    if (parsedLen === null) {
      return {
        ok: false,
        response: errorResponse(400, 'BAD_REQUEST', 'Invalid Content-Length header.'),
      };
    }
    if (parsedLen > maxBytes) {
      return {
        ok: false,
        response: errorResponse(413, 'PAYLOAD_TOO_LARGE', tooLargeMessage),
      };
    }
  }

  if (!request.body) {
    return { ok: true, bytes: new Uint8Array(0) };
  }

  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let totalBytes = 0;

  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value || value.byteLength === 0) continue;
      totalBytes += value.byteLength;
      if (totalBytes > maxBytes) {
        await reader.cancel().catch(() => undefined);
        return {
          ok: false,
          response: errorResponse(413, 'PAYLOAD_TOO_LARGE', tooLargeMessage),
        };
      }
      chunks.push(value);
    }
  } catch {
    await reader.cancel().catch(() => undefined);
    return {
      ok: false,
      response: errorResponse(400, 'BAD_REQUEST', 'Failed to read request body stream.'),
    };
  } finally {
    try {
      reader.releaseLock();
    } catch {
      // 忽略已释放锁
    }
  }

  const combined = new Uint8Array(totalBytes);
  let offset = 0;
  for (const chunk of chunks) {
    combined.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { ok: true, bytes: combined };
}

async function readJsonBody(
  request: Request,
  options: { maxBytes?: number; allowEmpty?: boolean } = {},
): Promise<{ ok: true; data: Record<string, unknown> } | { ok: false; response: Response }> {
  const maxBytes = options.maxBytes ?? MAX_JSON_BODY_BYTES;
  const readRes = await readBytesWithLimit(request, maxBytes, 'JSON body exceeds limit.');
  if (!readRes.ok) return readRes;

  const raw = textDecoder.decode(readRes.bytes);
  if (options.allowEmpty && raw.trim().length === 0) {
    return { ok: true, data: {} };
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return {
      ok: false,
      response: errorResponse(400, 'BAD_REQUEST', 'Malformed JSON body.'),
    };
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return {
      ok: false,
      response: errorResponse(400, 'BAD_REQUEST', 'JSON body must be an object.'),
    };
  }
  const violation = inspectZeroKnowledgeViolation(parsed);
  if (violation === 'VAULT_ISOLATION_VIOLATION') {
    return {
      ok: false,
      response: errorResponse(
        400,
        'VAULT_ISOLATION_VIOLATION',
        'Vault payloads are strictly isolated and rejected from cloud sync.',
      ),
    };
  }
  if (violation === 'E2EE_PLAINTEXT_REJECTED') {
    return {
      ok: false,
      response: errorResponse(
        400,
        'E2EE_PLAINTEXT_REJECTED',
        'Plaintext business fields are forbidden; upload AES-256-GCM ciphertexts only.',
      ),
    };
  }
  if (violation === 'DEPTH_LIMIT_EXCEEDED') {
    return {
      ok: false,
      response: errorResponse(
        400,
        'BAD_REQUEST',
        'JSON payload nesting exceeds maximum allowed depth.',
      ),
    };
  }
  return { ok: true, data: parsed as Record<string, unknown> };
}

function validateEncryptedEnvelope(raw: unknown): EncryptedOpEnvelope | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const obj = raw as Record<string, unknown>;
  if (!hasOnlyAllowedKeys(obj, ALLOWED_ENVELOPE_KEYS)) {
    return null;
  }

  const protocolVersion = obj.protocolVersion;
  const opId = obj.opId;
  const hlc = obj.hlc;
  const senderMemberId = obj.senderMemberId;
  const senderDeviceId = obj.senderDeviceId;
  const keyVersion = obj.keyVersion;
  const nonceB64 = obj.nonceB64;
  const ciphertextB64 = obj.ciphertextB64;
  const aadB64 = obj.aadB64;
  const authTagB64 = obj.authTagB64;
  const sentAtMs = obj.sentAtMs;
  const opCount = obj.opCount;
  const contentDigest = obj.contentDigest;

  if (protocolVersion !== 1) return null;
  if (typeof opId !== 'string' || !OP_ID_RE.test(opId) || containsVaultOrTraversal(opId)) {
    return null;
  }
  if (typeof hlc !== 'string' || !HLC_RE.test(hlc) || containsVaultOrTraversal(hlc)) {
    return null;
  }
  if (typeof senderMemberId !== 'string' || !assertValidMemberOrDeviceId(senderMemberId)) {
    return null;
  }
  if (typeof senderDeviceId !== 'string' || !assertValidMemberOrDeviceId(senderDeviceId)) {
    return null;
  }
  if (typeof keyVersion !== 'number' || !Number.isInteger(keyVersion) || keyVersion < 1) {
    return null;
  }

  if (typeof nonceB64 !== 'string' || nonceB64.length < 16 || nonceB64.length > 32) {
    return null;
  }
  const nonceBytes = decodeStrictBase64(nonceB64);
  if (!nonceBytes || nonceBytes.byteLength !== 12) {
    return null;
  }

  if (
    typeof ciphertextB64 !== 'string' ||
    ciphertextB64.length < 24 ||
    ciphertextB64.length > MAX_ENVELOPE_CIPHERTEXT_B64
  ) {
    return null;
  }
  const ciphertextBytes = decodeStrictBase64(ciphertextB64);
  if (!ciphertextBytes || ciphertextBytes.byteLength < 16) {
    return null;
  }

  if (aadB64 !== undefined) {
    if (typeof aadB64 !== 'string' || aadB64.length > 1024) {
      return null;
    }
    if (aadB64.length > 0 && decodeStrictBase64(aadB64) === null) {
      return null;
    }
  }
  if (authTagB64 !== undefined) {
    if (typeof authTagB64 !== 'string' || authTagB64.length > 128) {
      return null;
    }
    if (authTagB64.length > 0) {
      const tagBytes = decodeStrictBase64(authTagB64);
      if (!tagBytes || tagBytes.byteLength !== 16) {
        return null;
      }
    }
  }
  if (sentAtMs !== undefined) {
    if (typeof sentAtMs !== 'number' || !Number.isInteger(sentAtMs) || sentAtMs < 0) {
      return null;
    }
  }
  if (opCount !== undefined) {
    if (typeof opCount !== 'number' || !Number.isInteger(opCount) || opCount < 0 || opCount > 500) {
      return null;
    }
  }
  if (contentDigest !== undefined) {
    if (typeof contentDigest !== 'string' || !SHA256_HEX_RE.test(contentDigest)) {
      return null;
    }
  }

  return {
    protocolVersion: 1,
    opId,
    hlc,
    senderMemberId,
    senderDeviceId,
    keyVersion,
    nonceB64,
    ciphertextB64,
    ...(aadB64 !== undefined && aadB64.length > 0 ? { aadB64 } : {}),
    ...(authTagB64 !== undefined && authTagB64.length > 0 ? { authTagB64 } : {}),
    ...(sentAtMs !== undefined ? { sentAtMs } : {}),
    ...(opCount !== undefined ? { opCount } : {}),
    ...(contentDigest !== undefined ? { contentDigest } : {}),
  };
}

function validatePairingCryptoFields(
  identityPublicKeyB64: string,
  handshakeCiphertextB64: string,
): boolean {
  if (identityPublicKeyB64.length < 40 || identityPublicKeyB64.length > 128) {
    return false;
  }
  const pubKeyBytes = decodeStrictBase64(identityPublicKeyB64);
  if (!pubKeyBytes || pubKeyBytes.byteLength !== 32) {
    return false;
  }
  if (handshakeCiphertextB64.length < 32 || handshakeCiphertextB64.length > 8192) {
    return false;
  }
  const handshakeBytes = decodeStrictBase64(handshakeCiphertextB64);
  if (!handshakeBytes || handshakeBytes.byteLength < 24 || handshakeBytes.byteLength > 6144) {
    return false;
  }
  return true;
}

// ============================================================================
// Web Crypto HKDF 领域分离、HS256 令牌与 AWS SigV4 R2 预签名工具（零第三方依赖）
// ============================================================================

function bytesToBase64(bytes: Uint8Array): string {
  let binary = '';
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i] ?? 0);
  }
  return btoa(binary);
}

function bytesToBase64Url(bytes: Uint8Array): string {
  return bytesToBase64(bytes).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
}

function hexToBytes(hex: string): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i += 1) {
    out[i] = Number.parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

function hexToBase64(hex: string): string {
  return bytesToBase64(hexToBytes(hex));
}

function bytesToHex(bytes: Uint8Array): string {
  let hex = '';
  for (let i = 0; i < bytes.length; i += 1) {
    hex += (bytes[i] ?? 0).toString(16).padStart(2, '0');
  }
  return hex;
}

function timingSafeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i += 1) {
    diff |= (a[i] ?? 0) ^ (b[i] ?? 0);
  }
  return diff === 0;
}

async function hmacSha256(keyBytes: Uint8Array, message: string): Promise<Uint8Array<ArrayBuffer>> {
  const cryptoKey = await crypto.subtle.importKey(
    'raw',
    toArrayBufferView(keyBytes),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sig = await crypto.subtle.sign('HMAC', cryptoKey, encodeUtf8(message));
  return new Uint8Array(sig);
}

async function sha256HexString(message: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', encodeUtf8(message));
  return bytesToHex(new Uint8Array(digest));
}

async function sha256HexBytes(bytes: Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', toArrayBufferView(bytes));
  return bytesToHex(new Uint8Array(digest));
}

function randomHex(byteCount: number): string {
  const bytes = new Uint8Array(byteCount);
  crypto.getRandomValues(bytes);
  return bytesToHex(bytes);
}

function generateRoomCode(): string {
  const bytes = new Uint8Array(8);
  crypto.getRandomValues(bytes);
  let code = '';
  for (let i = 0; i < bytes.length; i += 1) {
    code += ROOM_ALPHABET[(bytes[i] ?? 0) % ROOM_ALPHABET.length] ?? 'W';
  }
  return code;
}

function getMasterSecretBytes(env: Env): Uint8Array<ArrayBuffer> {
  if (!env.TOKEN_SIGNING_SECRET || env.TOKEN_SIGNING_SECRET.length < 32) {
    throw new Error('TOKEN_SIGNING_SECRET must be configured with at least 32 characters.');
  }
  return encodeUtf8(env.TOKEN_SIGNING_SECRET);
}

/**
 * 使用 HKDF-SHA256 从主密钥派生领域隔离的 256-bit 子密钥（隔离 JWT、Blob Relay 与 IP 哈希盐）。
 */
async function deriveDomainSubkey(env: Env, infoLabel: string): Promise<Uint8Array<ArrayBuffer>> {
  const baseKey = await crypto.subtle.importKey(
    'raw',
    getMasterSecretBytes(env),
    'HKDF',
    false,
    ['deriveBits'],
  );
  const bits = await crypto.subtle.deriveBits(
    {
      name: 'HKDF',
      hash: 'SHA-256',
      salt: encodeUtf8(HKDF_SALT),
      info: encodeUtf8(infoLabel),
    },
    baseKey,
    256,
  );
  return new Uint8Array(bits);
}

async function signCompactToken(payload: TokenPayload, env: Env): Promise<string> {
  const headerB64 = bytesToBase64Url(encodeUtf8(JSON.stringify({ alg: 'HS256', typ: 'WY' })));
  const bodyB64 = bytesToBase64Url(encodeUtf8(JSON.stringify(payload)));
  const signingInput = `${headerB64}.${bodyB64}`;
  const signingKey = await deriveDomainSubkey(env, HKDF_INFO_JWT);
  const sig = await hmacSha256(signingKey, signingInput);
  return `${signingInput}.${bytesToBase64Url(sig)}`;
}

async function verifyCompactToken(
  token: string,
  expectedType: 'access' | 'refresh',
  env: Env,
): Promise<{ ok: true; payload: TokenPayload } | { ok: false; code: string; message: string }> {
  if (token.length === 0 || token.length > MAX_TOKEN_LENGTH) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Invalid token length.' };
  }
  const parts = token.split('.');
  if (parts.length !== 3) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Malformed token.' };
  }
  const [headerB64, bodyB64, sigB64] = parts;
  if (!headerB64 || !bodyB64 || !sigB64) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Malformed token segments.' };
  }

  // 严格校验 Header JSON（固定 alg === 'HS256' 且 typ === 'WY'）
  const rawHeader = decodeStrictBase64(headerB64);
  if (!rawHeader || rawHeader.byteLength > 128) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Invalid token header encoding.' };
  }
  let parsedHeader: unknown;
  try {
    parsedHeader = JSON.parse(textDecoder.decode(rawHeader));
  } catch {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Invalid token header JSON.' };
  }
  if (!parsedHeader || typeof parsedHeader !== 'object' || Array.isArray(parsedHeader)) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Invalid token header object.' };
  }
  const headerObj = parsedHeader as Record<string, unknown>;
  if (
    headerObj.alg !== 'HS256' ||
    headerObj.typ !== 'WY' ||
    Object.keys(headerObj).length !== 2
  ) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Unsupported token header parameters.' };
  }

  const providedSig = decodeStrictBase64(sigB64);
  if (!providedSig || providedSig.byteLength !== 32) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Invalid signature encoding.' };
  }
  const signingKey = await deriveDomainSubkey(env, HKDF_INFO_JWT);
  const expectedSig = await hmacSha256(signingKey, `${headerB64}.${bodyB64}`);
  if (!timingSafeEqual(providedSig, expectedSig)) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Invalid token signature.' };
  }

  const rawBody = decodeStrictBase64(bodyB64);
  if (!rawBody) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Invalid token payload encoding.' };
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(textDecoder.decode(rawBody));
  } catch {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Invalid token payload JSON.' };
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Invalid token claims.' };
  }
  const payload = parsed as Partial<TokenPayload>;
  if (
    payload.typ !== expectedType ||
    typeof payload.jti !== 'string' ||
    payload.jti.length < 16 ||
    payload.jti.length > 64 ||
    typeof payload.sid !== 'string' ||
    assertValidSpaceId(payload.sid) !== null ||
    typeof payload.mid !== 'string' ||
    !assertValidMemberOrDeviceId(payload.mid) ||
    typeof payload.did !== 'string' ||
    !assertValidMemberOrDeviceId(payload.did) ||
    typeof payload.iat !== 'number' ||
    !Number.isFinite(payload.iat) ||
    typeof payload.exp !== 'number' ||
    !Number.isFinite(payload.exp)
  ) {
    return { ok: false, code: 'UNAUTHORIZED', message: 'Invalid token claims.' };
  }
  if (Date.now() >= payload.exp) {
    return { ok: false, code: 'TOKEN_EXPIRED', message: 'Token has expired.' };
  }
  return { ok: true, payload: payload as TokenPayload };
}

async function issueTokenPair(
  spaceId: string,
  memberId: string,
  deviceId: string,
  env: Env,
): Promise<{
  spaceId: string;
  memberId: string;
  deviceId: string;
  accessToken: string;
  refreshToken: string;
  refreshJti: string;
  accessTokenExpiresAtMs: number;
  refreshTokenExpiresAtMs: number;
}> {
  const now = Date.now();
  const accessTtlMs = parsePositiveInt(env.ACCESS_TOKEN_TTL_SECONDS, 900) * 1000;
  const refreshTtlMs = parsePositiveInt(env.REFRESH_TOKEN_TTL_SECONDS, 2_592_000) * 1000;
  const refreshJti = randomHex(16);

  const accessPayload: TokenPayload = {
    typ: 'access',
    jti: randomHex(16),
    sid: spaceId,
    mid: memberId,
    did: deviceId,
    iat: now,
    exp: now + accessTtlMs,
  };
  const refreshPayload: TokenPayload = {
    typ: 'refresh',
    jti: refreshJti,
    sid: spaceId,
    mid: memberId,
    did: deviceId,
    iat: now,
    exp: now + refreshTtlMs,
  };

  const [accessToken, refreshToken] = await Promise.all([
    signCompactToken(accessPayload, env),
    signCompactToken(refreshPayload, env),
  ]);

  return {
    spaceId,
    memberId,
    deviceId,
    accessToken,
    refreshToken,
    refreshJti,
    accessTokenExpiresAtMs: accessPayload.exp,
    refreshTokenExpiresAtMs: refreshPayload.exp,
  };
}

function parseWsSubprotocols(request: Request): string[] {
  const raw = request.headers.get('sec-websocket-protocol');
  if (!raw) return [];
  return raw
    .split(',')
    .map((segment) => segment.trim())
    .filter((segment) => segment.length > 0);
}

function extractBearerToken(
  request: Request,
  allowWsSubprotocol = false,
): { token: string; viaWsSubprotocol: boolean } | null {
  const auth = request.headers.get('authorization');
  if (auth && auth.toLowerCase().startsWith('bearer ')) {
    const token = auth.slice(7).trim();
    if (token.length > 0) return { token, viaWsSubprotocol: false };
  }
  if (allowWsSubprotocol) {
    for (const protocol of parseWsSubprotocols(request)) {
      if (protocol.startsWith('bearer.')) {
        const token = protocol.slice('bearer.'.length).trim();
        if (token.length > 0) return { token, viaWsSubprotocol: true };
      }
    }
  }
  return null;
}

function hasR2DirectPresignConfig(env: Env): boolean {
  return Boolean(
    env.R2_ACCOUNT_ID &&
      env.R2_S3_ACCESS_KEY_ID &&
      env.R2_S3_SECRET_ACCESS_KEY &&
      env.R2_BUCKET_NAME,
  );
}

function encodeRfc3986(value: string): string {
  return encodeURIComponent(value).replace(
    /[!'()*]/g,
    (ch) => `%${ch.charCodeAt(0).toString(16).toUpperCase()}`,
  );
}

function formatAmzDate(date: Date): { amzDate: string; dateStamp: string } {
  const iso = date.toISOString().replace(/[:-]|\.\d{3}/g, '');
  return { amzDate: iso, dateStamp: iso.slice(0, 8) };
}

/**
 * 使用纯 Web Crypto 生成标准 AWS SigV4 预签名 URL，供原生客户端直传/直拉 Cloudflare R2（0 Worker 代理流量，0 出口流量费）。
 * 对于 PUT 操作，强制将 `content-length`、`content-type`、`host`、`if-none-match: *` 与
 * `x-amz-checksum-sha256` 全部纳入签名头，由 R2 边缘强制校验实体摘要与不可变新建语义，彻底封堵 CAS 投毒与重复覆盖。
 */
async function createR2SigV4PresignedUrl(params: {
  method: 'PUT' | 'GET';
  objectKey: string;
  ttlSeconds: number;
  sha256Hex?: string;
  contentLength?: number;
  contentType?: string;
  env: Env;
}): Promise<{ url: string; requiredHeaders: Record<string, string> }> {
  const accountId = params.env.R2_ACCOUNT_ID!;
  const accessKeyId = params.env.R2_S3_ACCESS_KEY_ID!;
  const secretAccessKey = params.env.R2_S3_SECRET_ACCESS_KEY!;
  const bucket = params.env.R2_BUCKET_NAME ?? 'withyou-encrypted-blobs';
  const region = params.env.R2_REGION ?? 'auto';
  const service = 's3';

  const host = `${accountId}.r2.cloudflarestorage.com`;
  const encodedKey = params.objectKey
    .split('/')
    .map((segment) => encodeRfc3986(segment))
    .join('/');
  const canonicalUri = `/${encodeRfc3986(bucket)}/${encodedKey}`;
  const { amzDate, dateStamp } = formatAmzDate(new Date());
  const credentialScope = `${dateStamp}/${region}/${service}/aws4_request`;

  const signedHeaderPairs: Array<[string, string]> = [['host', host]];
  const requiredHeaders: Record<string, string> = {};

  if (params.method === 'PUT') {
    if (
      params.contentLength === undefined ||
      !Number.isInteger(params.contentLength) ||
      params.contentLength < MIN_E2EE_BLOB_BYTES ||
      !params.sha256Hex ||
      !SHA256_HEX_RE.test(params.sha256Hex)
    ) {
      throw new Error('PUT SigV4 presign requires valid encrypted contentLength and sha256.');
    }
    const contentType = params.contentType ?? 'application/octet-stream';
    const checksumSha256B64 = hexToBase64(params.sha256Hex);
    signedHeaderPairs.push(['content-length', String(params.contentLength)]);
    signedHeaderPairs.push(['content-type', contentType]);
    signedHeaderPairs.push(['if-none-match', '*']);
    signedHeaderPairs.push(['x-amz-checksum-sha256', checksumSha256B64]);

    requiredHeaders['Content-Type'] = contentType;
    requiredHeaders['Content-Length'] = String(params.contentLength);
    requiredHeaders['If-None-Match'] = '*';
    requiredHeaders['x-amz-checksum-sha256'] = checksumSha256B64;
  }
  signedHeaderPairs.sort((a, b) => a[0].localeCompare(b[0]));

  const signedHeaders = signedHeaderPairs.map(([k]) => k).join(';');
  const canonicalHeaders = signedHeaderPairs.map(([k, v]) => `${k}:${v}\n`).join('');

  const queryParams: Array<[string, string]> = [
    ['X-Amz-Algorithm', 'AWS4-HMAC-SHA256'],
    ['X-Amz-Credential', `${accessKeyId}/${credentialScope}`],
    ['X-Amz-Date', amzDate],
    ['X-Amz-Expires', String(params.ttlSeconds)],
    ['X-Amz-SignedHeaders', signedHeaders],
  ];
  queryParams.sort((a, b) => a[0].localeCompare(b[0]));
  const canonicalQuery = queryParams
    .map(([k, v]) => `${encodeRfc3986(k)}=${encodeRfc3986(v)}`)
    .join('&');

  const canonicalRequest = [
    params.method,
    canonicalUri,
    canonicalQuery,
    canonicalHeaders,
    signedHeaders,
    'UNSIGNED-PAYLOAD',
  ].join('\n');

  const stringToSign = [
    'AWS4-HMAC-SHA256',
    amzDate,
    credentialScope,
    await sha256HexString(canonicalRequest),
  ].join('\n');

  const kDate = await hmacSha256(encodeUtf8(`AWS4${secretAccessKey}`), dateStamp);
  const kRegion = await hmacSha256(kDate, region);
  const kService = await hmacSha256(kRegion, service);
  const kSigning = await hmacSha256(kService, 'aws4_request');
  const signature = bytesToHex(await hmacSha256(kSigning, stringToSign));

  return {
    url: `https://${host}${canonicalUri}?${canonicalQuery}&X-Amz-Signature=${signature}`,
    requiredHeaders,
  };
}

async function createWorkerSignedBlobUrl(params: {
  origin: string;
  spaceId: string;
  sha256: string;
  op: 'put' | 'get';
  expiresAtMs: number;
  contentLength: number;
  tier: BlobTier;
  memberId: string;
  deviceId: string;
  env: Env;
}): Promise<string> {
  const signingPayload = [
    params.op,
    params.spaceId,
    params.sha256,
    String(params.contentLength),
    params.tier,
    params.memberId,
    params.deviceId,
    String(params.expiresAtMs),
  ].join('|');
  const signingKey = await deriveDomainSubkey(params.env, HKDF_INFO_BLOB_RELAY);
  const sig = bytesToBase64Url(await hmacSha256(signingKey, signingPayload));
  const url = new URL(`/v1/spaces/${params.spaceId}/blobs/${params.sha256}`, params.origin);
  url.searchParams.set('op', params.op);
  url.searchParams.set('exp', String(params.expiresAtMs));
  url.searchParams.set('size', String(params.contentLength));
  url.searchParams.set('tier', params.tier);
  url.searchParams.set('mid', params.memberId);
  url.searchParams.set('did', params.deviceId);
  url.searchParams.set('sig', sig);
  return url.toString();
}

async function verifyWorkerSignedBlobUrl(
  url: URL,
  spaceId: string,
  sha256: string,
  expectedOp: 'put' | 'get',
  env: Env,
): Promise<
  | { ok: true; contentLength: number; tier: BlobTier; memberId: string; deviceId: string }
  | { ok: false; response: Response }
> {
  const op = url.searchParams.get('op');
  const expRaw = url.searchParams.get('exp');
  const sizeRaw = url.searchParams.get('size');
  const tierRaw = url.searchParams.get('tier');
  const memberId = url.searchParams.get('mid') ?? '';
  const deviceId = url.searchParams.get('did') ?? '';
  const sigB64 = url.searchParams.get('sig');

  if (op !== expectedOp || !expRaw || !sizeRaw || !tierRaw || !sigB64) {
    return {
      ok: false,
      response: errorResponse(401, 'UNAUTHORIZED', 'Missing signed blob parameters.'),
    };
  }
  const expMs = parseStrictNonNegativeInt(expRaw);
  const contentLength = parseStrictNonNegativeInt(sizeRaw);
  if (expMs === null || Date.now() > expMs) {
    return {
      ok: false,
      response: errorResponse(401, 'TOKEN_EXPIRED', 'Signed blob URL has expired.'),
    };
  }
  if (
    contentLength === null ||
    !ALLOWED_BLOB_TIERS.has(tierRaw) ||
    !assertValidMemberOrDeviceId(memberId) ||
    !assertValidMemberOrDeviceId(deviceId)
  ) {
    return {
      ok: false,
      response: errorResponse(400, 'BAD_REQUEST', 'Invalid signed blob metadata.'),
    };
  }
  const providedSig = decodeStrictBase64(sigB64);
  if (!providedSig || providedSig.byteLength !== 32) {
    return {
      ok: false,
      response: errorResponse(401, 'UNAUTHORIZED', 'Invalid blob URL signature.'),
    };
  }
  const signingPayload = [
    expectedOp,
    spaceId,
    sha256,
    String(contentLength),
    tierRaw,
    memberId,
    deviceId,
    String(expMs),
  ].join('|');
  const signingKey = await deriveDomainSubkey(env, HKDF_INFO_BLOB_RELAY);
  const expectedSig = await hmacSha256(signingKey, signingPayload);
  if (!timingSafeEqual(providedSig, expectedSig)) {
    return {
      ok: false,
      response: errorResponse(401, 'UNAUTHORIZED', 'Blob URL signature mismatch.'),
    };
  }
  return {
    ok: true,
    contentLength,
    tier: tierRaw as BlobTier,
    memberId,
    deviceId,
  };
}

function buildBlobObjectKey(spaceId: string, sha256: string): string {
  return `spaces/${spaceId}/blobs/${sha256}.enc`;
}

/**
 * 为 Worker / CoupleRoomDO 内部调用 MemberBindingRegistryDO 签发 HKDF 领域隔离鉴权头，
 * 彻底拒绝无鉴权外部直访与跨分片伪造。
 */
async function signInternalDoHeaders(
  env: Env,
  method: string,
  path: string,
  shard: string,
): Promise<Record<string, string>> {
  const ts = Date.now();
  const authKey = await deriveDomainSubkey(env, HKDF_INFO_INTERNAL_DO_AUTH);
  const sig = bytesToBase64Url(
    await hmacSha256(authKey, `${method.toUpperCase()}|${path}|${shard}|${ts}`),
  );
  return {
    [INTERNAL_DO_AUTH_HEADER]: sig,
    [INTERNAL_DO_AUTH_TS_HEADER]: String(ts),
    [INTERNAL_DO_AUTH_SHARD_HEADER]: shard,
  };
}

async function verifyInternalDoRequest(
  request: Request,
  env: Env,
  expectedPath: string,
  expectedShard?: string,
): Promise<{ ok: true; shard: string } | { ok: false; response: Response }> {
  const sigB64 = request.headers.get(INTERNAL_DO_AUTH_HEADER)?.trim() ?? '';
  const tsRaw = request.headers.get(INTERNAL_DO_AUTH_TS_HEADER)?.trim() ?? '';
  const shard = request.headers.get(INTERNAL_DO_AUTH_SHARD_HEADER)?.trim() ?? '';

  if (!sigB64 || !tsRaw || !shard) {
    return {
      ok: false,
      response: errorResponse(401, 'UNAUTHORIZED', 'Missing internal DO authentication headers.'),
    };
  }
  if (expectedShard && shard !== expectedShard) {
    return {
      ok: false,
      response: errorResponse(401, 'UNAUTHORIZED', 'Internal DO shard mismatch.'),
    };
  }
  const ts = parseStrictNonNegativeInt(tsRaw);
  if (ts === null || Math.abs(Date.now() - ts) > INTERNAL_DO_AUTH_MAX_SKEW_MS) {
    return {
      ok: false,
      response: errorResponse(401, 'UNAUTHORIZED', 'Internal DO authentication timestamp expired.'),
    };
  }
  const providedSig = decodeStrictBase64(sigB64);
  if (!providedSig || providedSig.byteLength !== 32) {
    return {
      ok: false,
      response: errorResponse(401, 'UNAUTHORIZED', 'Invalid internal DO authentication signature.'),
    };
  }
  const authKey = await deriveDomainSubkey(env, HKDF_INFO_INTERNAL_DO_AUTH);
  const expectedSig = await hmacSha256(
    authKey,
    `${request.method.toUpperCase()}|${expectedPath}|${shard}|${ts}`,
  );
  if (!timingSafeEqual(providedSig, expectedSig)) {
    return {
      ok: false,
      response: errorResponse(401, 'UNAUTHORIZED', 'Internal DO authentication signature mismatch.'),
    };
  }
  return { ok: true, shard };
}

async function signUnbindReleaseToken(
  env: Env,
  spaceId: string,
  memberId: string,
  unboundAtMs: number,
): Promise<string> {
  const key = await deriveDomainSubkey(env, HKDF_INFO_UNBIND_RELEASE);
  const sig = await hmacSha256(key, `unbind-release|${spaceId}|${memberId}|${unboundAtMs}`);
  return bytesToBase64Url(sig);
}

async function verifyUnbindReleaseToken(
  env: Env,
  spaceId: string,
  memberId: string,
  unboundAtMs: number,
  token: string,
): Promise<boolean> {
  if (!token || token.length > 128) return false;
  const provided = decodeStrictBase64(token);
  if (!provided || provided.byteLength !== 32) return false;
  const key = await deriveDomainSubkey(env, HKDF_INFO_UNBIND_RELEASE);
  const expected = await hmacSha256(key, `unbind-release|${spaceId}|${memberId}|${unboundAtMs}`);
  return timingSafeEqual(provided, expected);
}

async function claimMemberBinding(
  env: Env,
  params: {
    memberId: string;
    spaceId: string;
    partnerMemberId?: string;
    claimToken: string;
    confirm?: boolean;
    leaseTtlMs?: number;
  },
): Promise<
  | { ok: true; alreadyLocked: boolean; binding: StoredMemberExclusiveBinding }
  | { ok: false; response: Response }
> {
  if (!env.MEMBER_BINDINGS) {
    return {
      ok: false,
      response: errorResponse(
        503,
        'INTERNAL_ERROR',
        'Global member binding registry binding is not configured.',
      ),
    };
  }
  const shard = `member:${params.memberId}`;
  const stub = env.MEMBER_BINDINGS.get(env.MEMBER_BINDINGS.idFromName(shard));
  const authHeaders = await signInternalDoHeaders(env, 'POST', '/claim', shard);
  const resp = await stub.fetch('https://internal/claim', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      ...authHeaders,
    },
    body: JSON.stringify({
      memberId: params.memberId,
      spaceId: params.spaceId,
      ...(params.partnerMemberId ? { partnerMemberId: params.partnerMemberId } : {}),
      claimToken: params.claimToken,
      confirm: Boolean(params.confirm),
      leaseTtlMs: params.leaseTtlMs ?? DEFAULT_MEMBER_CLAIM_LEASE_TTL_MS,
    }),
  });
  if (!resp.ok) {
    return { ok: false, response: resp };
  }
  const data = (await resp.json()) as {
    ok: true;
    alreadyLocked?: boolean;
    binding: StoredMemberExclusiveBinding;
  };
  return {
    ok: true,
    alreadyLocked: Boolean(data.alreadyLocked),
    binding: data.binding,
  };
}

async function confirmMemberBinding(
  env: Env,
  params: {
    memberId: string;
    spaceId: string;
    claimToken: string;
    partnerMemberId?: string;
  },
): Promise<{ ok: true } | { ok: false; response: Response }> {
  if (!env.MEMBER_BINDINGS) {
    return {
      ok: false,
      response: errorResponse(
        503,
        'INTERNAL_ERROR',
        'Global member binding registry binding is not configured.',
      ),
    };
  }
  const shard = `member:${params.memberId}`;
  const stub = env.MEMBER_BINDINGS.get(env.MEMBER_BINDINGS.idFromName(shard));
  const authHeaders = await signInternalDoHeaders(env, 'POST', '/confirm', shard);
  const resp = await stub.fetch('https://internal/confirm', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      ...authHeaders,
    },
    body: JSON.stringify({
      memberId: params.memberId,
      spaceId: params.spaceId,
      claimToken: params.claimToken,
      ...(params.partnerMemberId ? { partnerMemberId: params.partnerMemberId } : {}),
    }),
  });
  if (!resp.ok) {
    return { ok: false, response: resp };
  }
  return { ok: true };
}

async function releaseMemberBindingByClaim(
  env: Env,
  params: {
    memberId: string;
    spaceId: string;
    claimToken: string;
  },
): Promise<boolean> {
  if (!env.MEMBER_BINDINGS) return false;
  const shard = `member:${params.memberId}`;
  const stub = env.MEMBER_BINDINGS.get(env.MEMBER_BINDINGS.idFromName(shard));
  const authHeaders = await signInternalDoHeaders(env, 'POST', '/release', shard);
  const resp = await stub.fetch('https://internal/release', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      ...authHeaders,
    },
    body: JSON.stringify({
      memberId: params.memberId,
      spaceId: params.spaceId,
      claimToken: params.claimToken,
    }),
  });
  return resp.ok;
}

async function releaseMemberBindingByUnbind(
  env: Env,
  params: {
    memberId: string;
    spaceId: string;
    unboundAtMs: number;
  },
): Promise<boolean> {
  if (!env.MEMBER_BINDINGS) return false;
  const shard = `member:${params.memberId}`;
  const stub = env.MEMBER_BINDINGS.get(env.MEMBER_BINDINGS.idFromName(shard));
  const authHeaders = await signInternalDoHeaders(env, 'POST', '/release', shard);
  const unbindToken = await signUnbindReleaseToken(
    env,
    params.spaceId,
    params.memberId,
    params.unboundAtMs,
  );
  const resp = await stub.fetch('https://internal/release', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      ...authHeaders,
    },
    body: JSON.stringify({
      memberId: params.memberId,
      spaceId: params.spaceId,
      unboundAtMs: params.unboundAtMs,
      unbindToken,
    }),
  });
  // 200 表示已释放或原本已空；409 SPACE_MISMATCH 表示该成员已不属于本空间，无需对本空间继续重试
  return resp.ok || resp.status === 409;
}

// ============================================================================
// Worker 主入口：严格路由分发与边缘安全门禁
// ============================================================================

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    try {
      const url = new URL(request.url);
      const path = normalizePath(url.pathname);

      // 接口 1：健康检查与协议协商
      if (path === '/v1/health') {
        if (request.method !== 'GET') {
          return methodNotAllowedResponse(['GET']);
        }
        return jsonResponse({
          status: 'ok',
          service: 'withyou-couple-sync',
          apiVersion: parsePositiveInt(env.API_VERSION, 1),
          protocolVersion: parsePositiveInt(env.PROTOCOL_VERSION, 1),
          e2eeRequired: true,
          zeroKnowledge: true,
          r2DirectPresignEnabled: hasR2DirectPresignConfig(env),
          serverTimeMs: Date.now(),
        });
      }

      // 接口 2：配对房间创建 / 加入 / 轮询
      if (path === '/v1/pairing/rooms') {
        if (request.method !== 'POST') {
          return methodNotAllowedResponse(['POST']);
        }
        return await handlePairingRooms(request, env);
      }

      // 接口 3：设备会话滚动换签
      if (path === '/v1/sessions/refresh') {
        if (request.method !== 'POST') {
          return methodNotAllowedResponse(['POST']);
        }
        return await handleSessionRefresh(request, env);
      }

      // 空间级路由：/v1/spaces/:spaceId/...
      const spaceMatch = path.match(
        /^\/v1\/spaces\/([^/]+)\/(ops|ws|quota|unbind|blobs\/presign|blobs\/commit|blobs\/([a-f0-9]{64})|devices\/([^/]+)\/revoke)$/,
      );
      if (!spaceMatch) {
        return errorResponse(404, 'NOT_FOUND', 'Endpoint not found.');
      }

      const spaceId = spaceMatch[1] ?? '';
      const subroute = spaceMatch[2] ?? '';
      const blobSha256 = spaceMatch[3];
      const revokeTargetDeviceId = spaceMatch[4];

      const spaceIdErr = assertValidSpaceId(spaceId);
      if (spaceIdErr === 'VAULT_ISOLATION_VIOLATION') {
        return errorResponse(
          400,
          'VAULT_ISOLATION_VIOLATION',
          'Vault identifiers are forbidden in cloud sync routes.',
        );
      }
      if (spaceIdErr) {
        return errorResponse(400, 'BAD_REQUEST', spaceIdErr);
      }

      // 内部签名直传兜底端点（未配置 R2 S3 API Token 时由 /blobs/presign 签发指向此处）
      if (blobSha256) {
        if (request.method !== 'PUT' && request.method !== 'GET') {
          return methodNotAllowedResponse(['GET', 'PUT']);
        }
        return await handleWorkerSignedBlobRelay(request, env, url, spaceId, blobSha256);
      }

      // 先校验 HTTP Method，对不支持的方法明确返回 405 + Allow
      if (subroute === 'ops' && request.method !== 'GET' && request.method !== 'POST') {
        return methodNotAllowedResponse(['GET', 'POST']);
      }
      if (subroute === 'ws' && request.method !== 'GET') {
        return methodNotAllowedResponse(['GET']);
      }
      if (subroute === 'quota' && request.method !== 'GET') {
        return methodNotAllowedResponse(['GET']);
      }
      if (
        (subroute === 'unbind' ||
          subroute === 'blobs/presign' ||
          subroute === 'blobs/commit' ||
          revokeTargetDeviceId !== undefined) &&
        request.method !== 'POST'
      ) {
        return methodNotAllowedResponse(['POST']);
      }

      if (revokeTargetDeviceId !== undefined) {
        if (containsVaultOrTraversal(revokeTargetDeviceId)) {
          return errorResponse(
            400,
            'VAULT_ISOLATION_VIOLATION',
            'Vault identifiers are forbidden in device revoke routes.',
          );
        }
        if (!assertValidMemberOrDeviceId(revokeTargetDeviceId)) {
          return errorResponse(400, 'BAD_REQUEST', 'Invalid target deviceId format.');
        }
      }

      // 以下空间端点均要求 Bearer Access Token 鉴权且严格绑定路径 spaceId
      const isWs = subroute === 'ws';
      const extracted = extractBearerToken(request, isWs);
      if (!extracted) {
        return errorResponse(401, 'UNAUTHORIZED', 'Missing Bearer access token.');
      }
      if (isWs) {
        const wsProtocols = parseWsSubprotocols(request);
        if (wsProtocols.length > 0 && !wsProtocols.includes('withyou.v1')) {
          return errorResponse(
            400,
            'BAD_REQUEST',
            "Sec-WebSocket-Protocol must include 'withyou.v1'.",
          );
        }
      }

      const verified = await verifyCompactToken(extracted.token, 'access', env);
      if (!verified.ok) {
        return errorResponse(401, verified.code, verified.message);
      }
      if (verified.payload.sid !== spaceId) {
        return errorResponse(403, 'FORBIDDEN', 'Token spaceId does not match target space.');
      }

      const roomStub = env.COUPLE_ROOMS.get(env.COUPLE_ROOMS.idFromName(`space:${spaceId}`));

      // 接口 4：OpLog 增量游标推拉（GET / POST）
      if (subroute === 'ops') {
        const normalizedUrl = new URL(request.url);
        normalizedUrl.pathname = path;
        const forwarded = new Request(normalizedUrl.toString(), request);
        forwarded.headers.set('x-wy-space-id', verified.payload.sid);
        forwarded.headers.set('x-wy-member-id', verified.payload.mid);
        forwarded.headers.set('x-wy-device-id', verified.payload.did);
        return await roomStub.fetch(forwarded);
      }

      // 接口 5：WebSocket 实时广播与同屏信令
      if (subroute === 'ws') {
        if (request.headers.get('upgrade')?.toLowerCase() !== 'websocket') {
          return errorResponse(426, 'UPGRADE_REQUIRED', 'Expected Upgrade: websocket.');
        }
        const normalizedUrl = new URL(request.url);
        normalizedUrl.pathname = path;
        const forwarded = new Request(normalizedUrl.toString(), request);
        forwarded.headers.set('x-wy-space-id', verified.payload.sid);
        forwarded.headers.set('x-wy-member-id', verified.payload.mid);
        forwarded.headers.set('x-wy-device-id', verified.payload.did);
        forwarded.headers.set('x-wy-token-exp-ms', String(verified.payload.exp));
        return await roomStub.fetch(forwarded);
      }

      // 接口 6：R2 密文块预签名上传/下载 URL 签发
      if (subroute === 'blobs/presign') {
        return await handleBlobPresign(request, env, url.origin, verified.payload, roomStub);
      }

      // 接口 6b：原生 R2 直传显式配额转正
      if (subroute === 'blobs/commit') {
        return await handleBlobCommit(request, verified.payload, roomStub);
      }

      // 接口 7：空间配额查询
      if (subroute === 'quota') {
        const forwarded = new Request('https://internal/quota', {
          method: 'GET',
          headers: {
            'x-wy-space-id': verified.payload.sid,
            'x-wy-member-id': verified.payload.mid,
            'x-wy-device-id': verified.payload.did,
          },
        });
        return await roomStub.fetch(forwarded);
      }

      // 接口 7b：云端单设备吊销（仅允许同 memberId 的其他活跃设备调用，立刻吊销会话并踢断目标设备 WS）
      if (revokeTargetDeviceId !== undefined) {
        const parsed = await readJsonBody(request, {
          maxBytes: MAX_UNBIND_BODY_BYTES,
          allowEmpty: true,
        });
        if (!parsed.ok) return parsed.response;
        const body = parsed.data;
        if (!hasOnlyAllowedKeys(body, ALLOWED_DEVICE_REVOKE_KEYS)) {
          return errorResponse(
            400,
            'BAD_REQUEST',
            'Device revoke request contains unsupported fields.',
          );
        }
        if (body.reason !== undefined) {
          if (typeof body.reason !== 'string' || body.reason.length > 120) {
            return errorResponse(
              400,
              'BAD_REQUEST',
              'reason must be a string with at most 120 characters.',
            );
          }
        }
        const forwarded = new Request('https://internal/revoke-device', {
          method: 'POST',
          headers: {
            'content-type': 'application/json',
            'x-wy-space-id': verified.payload.sid,
            'x-wy-member-id': verified.payload.mid,
            'x-wy-device-id': verified.payload.did,
          },
          body: JSON.stringify({
            targetDeviceId: revokeTargetDeviceId,
            ...(typeof body.reason === 'string' && body.reason.length > 0
              ? { reason: body.reason }
              : {}),
          }),
        });
        return await roomStub.fetch(forwarded);
      }

      // 接口 8：空间体面解绑（流式限长读取 + 严白名单 + 可选 64-hex unbindProof + 持久化墓碑 + 双人锁释放 + 延迟清理）
      if (subroute === 'unbind') {
        const parsed = await readJsonBody(request, {
          maxBytes: MAX_UNBIND_BODY_BYTES,
          allowEmpty: true,
        });
        if (!parsed.ok) return parsed.response;
        const body = parsed.data;
        if (!hasOnlyAllowedKeys(body, ALLOWED_UNBIND_KEYS)) {
          return errorResponse(400, 'BAD_REQUEST', 'Unbind request contains unsupported fields.');
        }
        if (
          body.keepCompleteLocalCopy !== undefined &&
          typeof body.keepCompleteLocalCopy !== 'boolean'
        ) {
          return errorResponse(400, 'BAD_REQUEST', 'keepCompleteLocalCopy must be a boolean.');
        }
        if (body.reason !== undefined) {
          if (typeof body.reason !== 'string' || body.reason.length > 120) {
            return errorResponse(
              400,
              'BAD_REQUEST',
              'reason must be a string with at most 120 characters.',
            );
          }
        }
        let normalizedUnbindProof: string | undefined;
        if (body.unbindProof !== undefined) {
          if (typeof body.unbindProof !== 'string') {
            return errorResponse(
              400,
              'BAD_REQUEST',
              'unbindProof must be a 64-char lowercase hex HMAC-SHA256 digest.',
            );
          }
          const candidateProof = body.unbindProof.trim().toLowerCase();
          if (!SHA256_HEX_RE.test(candidateProof)) {
            return errorResponse(
              400,
              'BAD_REQUEST',
              'unbindProof must be a 64-char lowercase hex HMAC-SHA256 digest.',
            );
          }
          normalizedUnbindProof = candidateProof;
        }
        let validatedUnboundAtMs: number | undefined;
        if (body.unboundAtMs !== undefined) {
          if (
            typeof body.unboundAtMs !== 'number' ||
            !Number.isSafeInteger(body.unboundAtMs) ||
            body.unboundAtMs <= 0
          ) {
            return errorResponse(
              400,
              'BAD_REQUEST',
              'unboundAtMs must be a positive safe integer.',
            );
          }
          validatedUnboundAtMs = body.unboundAtMs;
        }
        const forwarded = new Request('https://internal/unbind', {
          method: 'POST',
          headers: {
            'content-type': 'application/json',
            'x-wy-space-id': verified.payload.sid,
            'x-wy-member-id': verified.payload.mid,
            'x-wy-device-id': verified.payload.did,
          },
          body: JSON.stringify({
            keepCompleteLocalCopy: body.keepCompleteLocalCopy ?? true,
            ...(typeof body.reason === 'string' && body.reason.length > 0
              ? { reason: body.reason }
              : {}),
            ...(normalizedUnbindProof ? { unbindProof: normalizedUnbindProof } : {}),
            ...(validatedUnboundAtMs !== undefined ? { unboundAtMs: validatedUnboundAtMs } : {}),
          }),
        });
        return await roomStub.fetch(forwarded);
      }

      return errorResponse(404, 'NOT_FOUND', 'Endpoint not found.');
    } catch (err) {
      // 严禁向公网透传内部错误消息或配置细节
      console.error('Worker unhandled error:', err instanceof Error ? err.name : 'unknown');
      return errorResponse(500, 'INTERNAL_ERROR', 'Internal server error.');
    }
  },
};

async function enforcePairingIpRateLimit(
  request: Request,
  env: Env,
  action: 'create' | 'join',
  limitPerMin: number,
): Promise<Response | null> {
  const cfIp = request.headers.get('cf-connecting-ip')?.trim();
  let effectiveIp = cfIp ?? '';
  if (!effectiveIp) {
    if (!isDevEnvironment(env)) {
      return errorResponse(
        400,
        'BAD_REQUEST',
        'Missing edge client IP header for pairing rate limit.',
      );
    }
    const forwarded = request.headers.get('x-forwarded-for')?.split(',')[0]?.trim();
    effectiveIp = forwarded && forwarded.length > 0 ? forwarded : 'dev-local';
  }

  // 使用 HKDF 派生的领域盐对客户端 IP 做 HMAC-SHA256，避免明文公网 IP 持久化为 DO 名称
  const saltKey = await deriveDomainSubkey(env, HKDF_INFO_IP_RL_SALT);
  const ipHash = bytesToHex(await hmacSha256(saltKey, `pairing:${action}:${effectiveIp}`));
  const ipBucketStub = env.PAIRING_ROOMS.get(env.PAIRING_ROOMS.idFromName(`ip-rl:${ipHash}`));
  const ipLimitResp = await ipBucketStub.fetch('https://internal/ip-rate-limit', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ limit: limitPerMin, windowMs: 60_000 }),
  });
  if (ipLimitResp.status === 429) {
    return ipLimitResp;
  }
  return null;
}

async function handlePairingRooms(request: Request, env: Env): Promise<Response> {
  const parsed = await readJsonBody(request);
  if (!parsed.ok) return parsed.response;
  const body = parsed.data;
  const action = body.action;

  if (action === 'create') {
    if (!hasOnlyAllowedKeys(body, ALLOWED_PAIRING_CREATE_KEYS)) {
      return errorResponse(400, 'BAD_REQUEST', 'Pairing create payload contains unsupported fields.');
    }
    const rlResp = await enforcePairingIpRateLimit(request, env, 'create', 10);
    if (rlResp) return rlResp;

    const spaceId = typeof body.spaceId === 'string' ? body.spaceId : '';
    const memberId = typeof body.memberId === 'string' ? body.memberId : '';
    const deviceId = typeof body.deviceId === 'string' ? body.deviceId : '';
    const identityPublicKeyB64 =
      typeof body.identityPublicKeyB64 === 'string' ? body.identityPublicKeyB64 : '';
    const handshakeCiphertextB64 =
      typeof body.handshakeCiphertextB64 === 'string' ? body.handshakeCiphertextB64 : '';
    const securityEmblemHash =
      typeof body.securityEmblemHash === 'string' ? body.securityEmblemHash : '';

    if (
      body.ttlSeconds !== undefined &&
      (typeof body.ttlSeconds !== 'number' || !Number.isInteger(body.ttlSeconds))
    ) {
      return errorResponse(400, 'BAD_REQUEST', 'ttlSeconds must be an integer.');
    }
    const requestedTtl =
      typeof body.ttlSeconds === 'number'
        ? body.ttlSeconds
        : parsePositiveInt(env.PAIRING_ROOM_TTL_SECONDS, 600);
    const ttlSeconds = Math.max(60, Math.min(600, requestedTtl));

    const spaceErr = assertValidSpaceId(spaceId);
    if (spaceErr === 'VAULT_ISOLATION_VIOLATION') {
      return errorResponse(400, 'VAULT_ISOLATION_VIOLATION', 'Vault spaceId is forbidden.');
    }
    if (
      spaceErr ||
      !assertValidMemberOrDeviceId(memberId) ||
      !assertValidMemberOrDeviceId(deviceId) ||
      !validatePairingCryptoFields(identityPublicKeyB64, handshakeCiphertextB64) ||
      !SHA256_HEX_RE.test(securityEmblemHash)
    ) {
      return errorResponse(400, 'BAD_REQUEST', 'Invalid pairing create payload.');
    }

    // 严格防空间劫持与跨设备覆盖：
    // - 匿名 create 仅允许全新 spaceId；
    // - 携带 Bearer 时必须严格匹配 sid === spaceId && mid === memberId && did === deviceId。
    const extractedAuth = extractBearerToken(request);
    let registerMode: 'create_new_space' | 'authenticated_existing_space' = 'create_new_space';
    let authenticatedDeviceId: string | undefined;
    if (extractedAuth) {
      const verified = await verifyCompactToken(extractedAuth.token, 'access', env);
      if (!verified.ok) {
        return errorResponse(401, verified.code, verified.message);
      }
      if (
        verified.payload.sid !== spaceId ||
        verified.payload.mid !== memberId ||
        verified.payload.did !== deviceId
      ) {
        return errorResponse(
          403,
          'FORBIDDEN',
          'Bearer token must match requested spaceId, memberId, and deviceId.',
        );
      }
      registerMode = 'authenticated_existing_space';
      authenticatedDeviceId = verified.payload.did;
    }

    const hostClaimToken = randomHex(16);
    const hostClaim = await claimMemberBinding(env, {
      memberId,
      spaceId,
      claimToken: hostClaimToken,
      confirm: false,
    });
    if (!hostClaim.ok) {
      return hostClaim.response;
    }
    const acquiredNewHostLock = !hostClaim.alreadyLocked;
    const rollbackHostLock = async (): Promise<void> => {
      if (!acquiredNewHostLock) return;
      await releaseMemberBindingByClaim(env, {
        memberId,
        spaceId,
        claimToken: hostClaimToken,
      }).catch(() => undefined);
    };

    const tokens = await issueTokenPair(spaceId, memberId, deviceId, env);

    // 在空间 DO 注册/验证发起方成员与 Refresh Token（匿名针对已存在空间将被 409 SPACE_ALREADY_EXISTS 拦截）
    const spaceStub = env.COUPLE_ROOMS.get(env.COUPLE_ROOMS.idFromName(`space:${spaceId}`));
    let registerResp: Response;
    try {
      registerResp = await spaceStub.fetch('https://internal/register-device', {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          mode: registerMode,
          authenticatedDeviceId,
          spaceId,
          memberId,
          deviceId,
          refreshJti: tokens.refreshJti,
          refreshExpiresAtMs: tokens.refreshTokenExpiresAtMs,
        }),
      });
    } catch (err) {
      await rollbackHostLock();
      throw err;
    }
    if (!registerResp.ok) {
      await rollbackHostLock();
      return registerResp;
    }

    // 创建一次性 PairingRoomDO，带碰撞检测重试与失败补偿回滚（防止产生孤儿空间与全局锁死锁）
    let createdRoomCode = '';
    let createdExpiresAtMs = 0;
    let lastCreateError: Response | null = null;

    for (let attempt = 0; attempt < MAX_PAIRING_CREATE_RETRIES; attempt += 1) {
      const candidateCode = generateRoomCode();
      const pairingStub = env.PAIRING_ROOMS.get(
        env.PAIRING_ROOMS.idFromName(`room:${candidateCode}`),
      );
      const createResp = await pairingStub.fetch('https://internal/create', {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          roomCode: candidateCode,
          spaceId,
          hostMemberId: memberId,
          hostDeviceId: deviceId,
          hostIdentityPublicKeyB64: identityPublicKeyB64,
          hostHandshakeCiphertextB64: handshakeCiphertextB64,
          securityEmblemHash,
          expiresAtMs: Date.now() + ttlSeconds * 1000,
        }),
      });
      if (createResp.ok) {
        const created = (await createResp.json()) as { expiresAtMs: number };
        createdRoomCode = candidateCode;
        createdExpiresAtMs = created.expiresAtMs;
        break;
      }
      lastCreateError = createResp;
      if (createResp.status !== 409) {
        break;
      }
    }

    if (!createdRoomCode) {
      if (registerMode === 'create_new_space') {
        await spaceStub
          .fetch('https://internal/rollback-create', {
            method: 'POST',
            headers: { 'content-type': 'application/json' },
            body: JSON.stringify({
              spaceId,
              memberId,
              deviceId,
              refreshJti: tokens.refreshJti,
              ...(acquiredNewHostLock ? { claimToken: hostClaimToken } : {}),
            }),
          })
          .catch(() => undefined);
      }
      await rollbackHostLock();
      return (
        lastCreateError ??
        errorResponse(503, 'INTERNAL_ERROR', 'Failed to allocate unique pairing room code.')
      );
    }

    // 将新申请的房主全局排他锁从临时租约转正为永久绑定
    if (acquiredNewHostLock) {
      const confirmRes = await confirmMemberBinding(env, {
        memberId,
        spaceId,
        claimToken: hostClaimToken,
      });
      if (!confirmRes.ok) {
        if (registerMode === 'create_new_space') {
          await spaceStub
            .fetch('https://internal/rollback-create', {
              method: 'POST',
              headers: { 'content-type': 'application/json' },
              body: JSON.stringify({
                spaceId,
                memberId,
                deviceId,
                refreshJti: tokens.refreshJti,
                claimToken: hostClaimToken,
              }),
            })
            .catch(() => undefined);
        }
        await rollbackHostLock();
        return confirmRes.response;
      }
    }

    return jsonResponse(
      {
        roomCode: createdRoomCode,
        expiresAtMs: createdExpiresAtMs,
        spaceId: tokens.spaceId,
        memberId: tokens.memberId,
        deviceId: tokens.deviceId,
        accessToken: tokens.accessToken,
        refreshToken: tokens.refreshToken,
        accessTokenExpiresAtMs: tokens.accessTokenExpiresAtMs,
        refreshTokenExpiresAtMs: tokens.refreshTokenExpiresAtMs,
      },
      201,
    );
  }

  if (action === 'join') {
    if (!hasOnlyAllowedKeys(body, ALLOWED_PAIRING_JOIN_KEYS)) {
      return errorResponse(400, 'BAD_REQUEST', 'Pairing join payload contains unsupported fields.');
    }
    const rlResp = await enforcePairingIpRateLimit(request, env, 'join', 15);
    if (rlResp) return rlResp;

    const roomCode = typeof body.roomCode === 'string' ? body.roomCode.toUpperCase() : '';
    const memberId = typeof body.memberId === 'string' ? body.memberId : '';
    const deviceId = typeof body.deviceId === 'string' ? body.deviceId : '';
    const identityPublicKeyB64 =
      typeof body.identityPublicKeyB64 === 'string' ? body.identityPublicKeyB64 : '';
    const handshakeCiphertextB64 =
      typeof body.handshakeCiphertextB64 === 'string' ? body.handshakeCiphertextB64 : '';
    const securityEmblemHash =
      typeof body.securityEmblemHash === 'string' ? body.securityEmblemHash : '';
    const rawJoinMode = body.joinMode;

    if (
      rawJoinMode !== undefined &&
      rawJoinMode !== 'partner' &&
      rawJoinMode !== 'same_member_device'
    ) {
      return errorResponse(400, 'BAD_REQUEST', 'joinMode must be partner or same_member_device.');
    }
    const joinMode: PairingJoinMode = (rawJoinMode as PairingJoinMode | undefined) ?? 'partner';

    if (
      !ROOM_CODE_RE.test(roomCode) ||
      !assertValidMemberOrDeviceId(memberId) ||
      !assertValidMemberOrDeviceId(deviceId) ||
      !validatePairingCryptoFields(identityPublicKeyB64, handshakeCiphertextB64) ||
      !SHA256_HEX_RE.test(securityEmblemHash)
    ) {
      return errorResponse(400, 'BAD_REQUEST', 'Invalid pairing join payload.');
    }

    // 若为同成员添加第二台设备模式，强制校验原成员 Bearer Access Token 且禁止复用原 deviceId
    let verifiedSameMember: TokenPayload | null = null;
    if (joinMode === 'same_member_device') {
      const extractedAuth = extractBearerToken(request);
      if (!extractedAuth) {
        return errorResponse(
          401,
          'UNAUTHORIZED',
          'same_member_device join requires an active Bearer token from an existing device.',
        );
      }
      const verified = await verifyCompactToken(extractedAuth.token, 'access', env);
      if (!verified.ok) {
        return errorResponse(401, verified.code, verified.message);
      }
      if (verified.payload.mid !== memberId) {
        return errorResponse(403, 'FORBIDDEN', 'Bearer token memberId mismatch.');
      }
      if (verified.payload.did === deviceId) {
        return errorResponse(
          409,
          'DEVICE_ALREADY_EXISTS',
          'Pairing join cannot reuse an existing deviceId; generate a new deviceId.',
        );
      }
      verifiedSameMember = verified.payload;
    }

    // 1. 先原子抢占 PairingRoomDO（storage.get 与 storage.put 之间零非 storage await，彻底消除 Input Gate 重入）
    const claimToken = randomHex(16);
    const pairingStub = env.PAIRING_ROOMS.get(env.PAIRING_ROOMS.idFromName(`room:${roomCode}`));
    const joinResp = await pairingStub.fetch('https://internal/join', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        claimToken,
        joinMode,
        memberId,
        deviceId,
        identityPublicKeyB64,
        handshakeCiphertextB64,
        securityEmblemHash,
      }),
    });
    if (!joinResp.ok) {
      return joinResp;
    }
    const roomData = (await joinResp.json()) as {
      roomCode: string;
      spaceId: string;
      hostMemberId: string;
      hostDeviceId: string;
      hostIdentityPublicKeyB64: string;
      hostHandshakeCiphertextB64: string;
      securityEmblemHash: string;
      pairedAtMs: number;
    };

    const rollbackJoin = async (): Promise<void> => {
      await pairingStub
        .fetch('https://internal/rollback-join', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ claimToken }),
        })
        .catch(() => undefined);
    };

    // 同成员模式复核空间归属
    if (verifiedSameMember && verifiedSameMember.sid !== roomData.spaceId) {
      await rollbackJoin();
      return errorResponse(
        403,
        'FORBIDDEN',
        'Bearer token spaceId does not match pairing room spaceId.',
      );
    }

    // 2. 先原子抢房后立即 claim 加入者的全局 1v1 排他锁（partner 与 same_member_device 均受保护）
    const guestClaimToken = randomHex(16);
    let guestClaim: Awaited<ReturnType<typeof claimMemberBinding>>;
    try {
      guestClaim = await claimMemberBinding(env, {
        memberId,
        spaceId: roomData.spaceId,
        ...(joinMode === 'partner' ? { partnerMemberId: roomData.hostMemberId } : {}),
        claimToken: guestClaimToken,
        confirm: false,
      });
    } catch (err) {
      await rollbackJoin();
      throw err;
    }
    if (!guestClaim.ok) {
      await rollbackJoin();
      return guestClaim.response;
    }
    const acquiredNewGuestLock = !guestClaim.alreadyLocked;
    const rollbackGuestLockThenRoom = async (): Promise<void> => {
      // 严格按 claimToken 逆序回滚：先释放加入者全局锁，再回滚配对房
      if (acquiredNewGuestLock) {
        await releaseMemberBindingByClaim(env, {
          memberId,
          spaceId: roomData.spaceId,
          claimToken: guestClaimToken,
        }).catch(() => undefined);
      }
      await rollbackJoin();
    };

    // 3. 在 CoupleRoomDO 注册新设备（任何失败立即逆序回滚 CoupleRoomDO 设备、全局锁与 PairingRoomDO）
    const spaceStub = env.COUPLE_ROOMS.get(
      env.COUPLE_ROOMS.idFromName(`space:${roomData.spaceId}`),
    );
    const rollbackRegisteredDevice = async (refreshJti: string): Promise<void> => {
      if (!refreshJti) return;
      await spaceStub
        .fetch('https://internal/rollback-device', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({
            spaceId: roomData.spaceId,
            memberId,
            deviceId,
            refreshJti,
          }),
        })
        .catch(() => undefined);
    };

    let tokens: Awaited<ReturnType<typeof issueTokenPair>> | undefined;
    let registerResp: Response;
    try {
      tokens = await issueTokenPair(roomData.spaceId, memberId, deviceId, env);
      registerResp = await spaceStub.fetch('https://internal/register-device', {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          mode: joinMode === 'same_member_device' ? 'pairing_join_same_member' : 'pairing_join',
          authenticatedDeviceId: verifiedSameMember?.did,
          hostMemberId: roomData.hostMemberId,
          spaceId: roomData.spaceId,
          memberId,
          deviceId,
          refreshJti: tokens.refreshJti,
          refreshExpiresAtMs: tokens.refreshTokenExpiresAtMs,
          pairingJoinedNotice: {
            roomCode: roomData.roomCode,
            guestMemberId: memberId,
            guestDeviceId: deviceId,
            guestIdentityPublicKeyB64: identityPublicKeyB64,
            guestHandshakeCiphertextB64: handshakeCiphertextB64,
          },
        }),
      });
    } catch (err) {
      if (tokens?.refreshJti) {
        await rollbackRegisteredDevice(tokens.refreshJti);
      }
      await rollbackGuestLockThenRoom();
      throw err;
    }

    if (!registerResp.ok) {
      await rollbackGuestLockThenRoom();
      return registerResp;
    }

    // 4. 注册设备成功后将加入者锁转正，并向房主锁不可变回填 partnerMemberId
    if (acquiredNewGuestLock) {
      let confirmGuest: Awaited<ReturnType<typeof confirmMemberBinding>>;
      try {
        confirmGuest = await confirmMemberBinding(env, {
          memberId,
          spaceId: roomData.spaceId,
          claimToken: guestClaimToken,
          ...(joinMode === 'partner' ? { partnerMemberId: roomData.hostMemberId } : {}),
        });
      } catch (err) {
        await rollbackRegisteredDevice(tokens.refreshJti);
        await rollbackGuestLockThenRoom();
        throw err;
      }
      if (!confirmGuest.ok) {
        await rollbackRegisteredDevice(tokens.refreshJti);
        await rollbackGuestLockThenRoom();
        return confirmGuest.response;
      }
    }
    if (joinMode === 'partner') {
      // 房主建房时尚未知晓伴侣 ID，伴侣加入成功后为房主补齐不可变 partnerMemberId
      await claimMemberBinding(env, {
        memberId: roomData.hostMemberId,
        spaceId: roomData.spaceId,
        partnerMemberId: memberId,
        claimToken: randomHex(16),
        confirm: true,
      }).catch(() => undefined);
    }

    return jsonResponse({
      ...roomData,
      memberId: tokens.memberId,
      deviceId: tokens.deviceId,
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      accessTokenExpiresAtMs: tokens.accessTokenExpiresAtMs,
      refreshTokenExpiresAtMs: tokens.refreshTokenExpiresAtMs,
    });
  }

  if (action === 'poll') {
    if (!hasOnlyAllowedKeys(body, ALLOWED_PAIRING_POLL_KEYS)) {
      return errorResponse(400, 'BAD_REQUEST', 'Pairing poll payload contains unsupported fields.');
    }
    const extractedAuth = extractBearerToken(request);
    if (!extractedAuth) {
      return errorResponse(401, 'UNAUTHORIZED', 'Bearer token is required to poll pairing room.');
    }
    const verified = await verifyCompactToken(extractedAuth.token, 'access', env);
    if (!verified.ok) {
      return errorResponse(401, verified.code, verified.message);
    }
    const roomCode = typeof body.roomCode === 'string' ? body.roomCode.toUpperCase() : '';
    if (!ROOM_CODE_RE.test(roomCode)) {
      return errorResponse(400, 'BAD_REQUEST', 'Invalid roomCode.');
    }

    // 在 CoupleRoomDO 校验空间未解绑、房主设备仍处于激活态，并按 roomCode/spaceId 独立限流（30 req/min，不与同 Wi-Fi join 抢桶）
    const spaceStub = env.COUPLE_ROOMS.get(
      env.COUPLE_ROOMS.idFromName(`space:${verified.payload.sid}`),
    );
    const verifyResp = await spaceStub.fetch('https://internal/verify-poll', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        spaceId: verified.payload.sid,
        memberId: verified.payload.mid,
        deviceId: verified.payload.did,
        roomCode,
      }),
    });
    if (!verifyResp.ok) {
      return verifyResp;
    }

    const pairingStub = env.PAIRING_ROOMS.get(env.PAIRING_ROOMS.idFromName(`room:${roomCode}`));
    return await pairingStub.fetch('https://internal/poll', {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'x-wy-space-id': verified.payload.sid,
        'x-wy-member-id': verified.payload.mid,
      },
      body: JSON.stringify({ roomCode }),
    });
  }

  return errorResponse(400, 'BAD_REQUEST', 'action must be create, join, or poll.');
}

async function handleSessionRefresh(request: Request, env: Env): Promise<Response> {
  const parsed = await readJsonBody(request);
  if (!parsed.ok) return parsed.response;
  const body = parsed.data;
  if (!hasOnlyAllowedKeys(body, ALLOWED_REFRESH_KEYS)) {
    return errorResponse(400, 'BAD_REQUEST', 'Refresh payload contains unsupported fields.');
  }

  const spaceId = typeof body.spaceId === 'string' ? body.spaceId : '';
  const memberId = typeof body.memberId === 'string' ? body.memberId : '';
  const deviceId = typeof body.deviceId === 'string' ? body.deviceId : '';
  const refreshToken = typeof body.refreshToken === 'string' ? body.refreshToken : '';

  if (
    assertValidSpaceId(spaceId) !== null ||
    !assertValidMemberOrDeviceId(memberId) ||
    !assertValidMemberOrDeviceId(deviceId) ||
    refreshToken.length < 32 ||
    refreshToken.length > MAX_TOKEN_LENGTH
  ) {
    return errorResponse(400, 'BAD_REQUEST', 'Invalid refresh request parameters.');
  }

  const verified = await verifyCompactToken(refreshToken, 'refresh', env);
  if (!verified.ok) {
    return errorResponse(401, verified.code, verified.message);
  }
  if (
    verified.payload.sid !== spaceId ||
    verified.payload.mid !== memberId ||
    verified.payload.did !== deviceId
  ) {
    return errorResponse(401, 'UNAUTHORIZED', 'Refresh token claims mismatch.');
  }

  const nextTokens = await issueTokenPair(spaceId, memberId, deviceId, env);
  const spaceStub = env.COUPLE_ROOMS.get(env.COUPLE_ROOMS.idFromName(`space:${spaceId}`));
  const rotateResp = await spaceStub.fetch('https://internal/rotate-refresh', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({
      spaceId,
      memberId,
      deviceId,
      previousJti: verified.payload.jti,
      nextJti: nextTokens.refreshJti,
      nextExpiresAtMs: nextTokens.refreshTokenExpiresAtMs,
    }),
  });
  if (!rotateResp.ok) {
    return rotateResp;
  }

  return jsonResponse({
    spaceId: nextTokens.spaceId,
    memberId: nextTokens.memberId,
    deviceId: nextTokens.deviceId,
    accessToken: nextTokens.accessToken,
    refreshToken: nextTokens.refreshToken,
    accessTokenExpiresAtMs: nextTokens.accessTokenExpiresAtMs,
    refreshTokenExpiresAtMs: nextTokens.refreshTokenExpiresAtMs,
  });
}

async function handleBlobPresign(
  request: Request,
  env: Env,
  origin: string,
  claims: TokenPayload,
  roomStub: DurableObjectStub,
): Promise<Response> {
  const parsed = await readJsonBody(request);
  if (!parsed.ok) return parsed.response;
  const body = parsed.data;
  if (!hasOnlyAllowedKeys(body, ALLOWED_BLOB_PRESIGN_KEYS)) {
    return errorResponse(400, 'BAD_REQUEST', 'Blob presign payload contains unsupported fields.');
  }

  const operation = body.operation;
  const sha256 = typeof body.sha256 === 'string' ? body.sha256.toLowerCase() : '';
  const contentType = typeof body.contentType === 'string' ? body.contentType : '';
  const contentLengthRaw = body.contentLength;
  const tierRaw = body.tier === undefined ? 'thumb' : typeof body.tier === 'string' ? body.tier : '';

  if (operation !== 'put' && operation !== 'get') {
    return errorResponse(400, 'BAD_REQUEST', 'operation must be put or get.');
  }
  if (!SHA256_HEX_RE.test(sha256)) {
    return errorResponse(400, 'BAD_REQUEST', 'sha256 must be a 64-char lowercase hex digest.');
  }
  if (contentType !== 'application/octet-stream') {
    return errorResponse(
      400,
      'E2EE_PLAINTEXT_REJECTED',
      'Only application/octet-stream encrypted blobs are accepted.',
    );
  }
  if (!ALLOWED_BLOB_TIERS.has(tierRaw)) {
    return errorResponse(400, 'BAD_REQUEST', 'Unsupported blob tier.');
  }
  const tier = tierRaw as BlobTier;

  const maxBlobBytes = parsePositiveInt(env.MAX_BLOB_BYTES, 52_428_800);
  const ttlSeconds = clampPresignTtlSeconds(env);
  const objectKey = buildBlobObjectKey(claims.sid, sha256);

  let contentLength = 0;
  if (operation === 'put') {
    if (
      typeof contentLengthRaw !== 'number' ||
      !Number.isInteger(contentLengthRaw) ||
      contentLengthRaw < MIN_E2EE_BLOB_BYTES
    ) {
      return errorResponse(
        400,
        'E2EE_PLAINTEXT_REJECTED',
        `Encrypted blob must be at least ${MIN_E2EE_BLOB_BYTES} bytes (12B nonce + 16B tag).`,
      );
    }
    if (contentLengthRaw > maxBlobBytes) {
      return errorResponse(413, 'PAYLOAD_TOO_LARGE', 'Blob exceeds MAX_BLOB_BYTES.');
    }
    contentLength = contentLengthRaw;
  }

  // 向 CoupleRoomDO 传递 memberId 与 deviceId：
  // 严格按序执行：解绑墓碑校验(410) -> 设备激活校验(403) -> 设备限流(429) -> R2 实存与 CAS 秒传检查 -> 对账后配额预留与 Alarm 调度
  const expiresAtMs = Date.now() + ttlSeconds * 1000;
  const gateResp = await roomStub.fetch('https://internal/presign-gate', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-wy-space-id': claims.sid,
      'x-wy-member-id': claims.mid,
      'x-wy-device-id': claims.did,
    },
    body: JSON.stringify({
      spaceId: claims.sid,
      memberId: claims.mid,
      deviceId: claims.did,
      operation,
      sha256,
      contentLength,
      tier,
      reservationExpiresAtMs: expiresAtMs,
    }),
  });
  if (!gateResp.ok) {
    return gateResp;
  }
  const gateResult = (await gateResp.json()) as {
    ok: true;
    alreadyExists: boolean;
    sizeBytes?: number;
  };

  if (operation === 'put' && gateResult.alreadyExists) {
    return jsonResponse({
      spaceId: claims.sid,
      sha256,
      objectKey,
      operation: 'put',
      alreadyExists: true,
      url: null,
      method: 'PUT',
      requiredHeaders: {},
      expiresAtMs,
      mode: 'cas_dedup_hit',
    });
  }

  const method = operation === 'put' ? 'PUT' : 'GET';
  const useSigV4 = hasR2DirectPresignConfig(env);

  if (useSigV4) {
    const signed = await createR2SigV4PresignedUrl({
      method,
      objectKey,
      ttlSeconds,
      ...(operation === 'put'
        ? { sha256Hex: sha256, contentLength, contentType: 'application/octet-stream' }
        : {}),
      env,
    });
    return jsonResponse({
      spaceId: claims.sid,
      sha256,
      objectKey,
      operation,
      alreadyExists: operation === 'get',
      url: signed.url,
      method,
      requiredHeaders: signed.requiredHeaders,
      expiresAtMs,
      mode: 'r2_sigv4',
    });
  }

  const relayUrl = await createWorkerSignedBlobUrl({
    origin,
    spaceId: claims.sid,
    sha256,
    op: operation,
    expiresAtMs,
    contentLength: operation === 'put' ? contentLength : (gateResult.sizeBytes ?? 0),
    tier,
    memberId: claims.mid,
    deviceId: claims.did,
    env,
  });

  return jsonResponse({
    spaceId: claims.sid,
    sha256,
    objectKey,
    operation,
    alreadyExists: operation === 'get',
    url: relayUrl,
    method,
    requiredHeaders:
      operation === 'put'
        ? {
            'Content-Type': 'application/octet-stream',
            'Content-Length': String(contentLength),
          }
        : {},
    expiresAtMs,
    mode: 'worker_signed_relay',
  });
}

async function handleBlobCommit(
  request: Request,
  claims: TokenPayload,
  roomStub: DurableObjectStub,
): Promise<Response> {
  const parsed = await readJsonBody(request, { maxBytes: 4096 });
  if (!parsed.ok) return parsed.response;
  const body = parsed.data;
  if (!hasOnlyAllowedKeys(body, ALLOWED_BLOB_COMMIT_KEYS)) {
    return errorResponse(400, 'BAD_REQUEST', 'Blob commit payload contains unsupported fields.');
  }

  const sha256 = typeof body.sha256 === 'string' ? body.sha256.toLowerCase() : '';
  const tierRaw =
    body.tier === undefined ? undefined : typeof body.tier === 'string' ? body.tier : '';
  if (!SHA256_HEX_RE.test(sha256)) {
    return errorResponse(400, 'BAD_REQUEST', 'sha256 must be a 64-char lowercase hex digest.');
  }
  if (tierRaw !== undefined && !ALLOWED_BLOB_TIERS.has(tierRaw)) {
    return errorResponse(400, 'BAD_REQUEST', 'Unsupported blob tier.');
  }

  return await roomStub.fetch('https://internal/commit-blob', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-wy-space-id': claims.sid,
      'x-wy-member-id': claims.mid,
      'x-wy-device-id': claims.did,
    },
    body: JSON.stringify({
      spaceId: claims.sid,
      memberId: claims.mid,
      deviceId: claims.did,
      sha256,
      ...(tierRaw ? { tier: tierRaw } : {}),
    }),
  });
}

async function handleWorkerSignedBlobRelay(
  request: Request,
  env: Env,
  url: URL,
  spaceId: string,
  sha256: string,
): Promise<Response> {
  const objectKey = buildBlobObjectKey(spaceId, sha256);
  const roomStub = env.COUPLE_ROOMS.get(env.COUPLE_ROOMS.idFromName(`space:${spaceId}`));

  if (request.method === 'PUT') {
    const check = await verifyWorkerSignedBlobUrl(url, spaceId, sha256, 'put', env);
    if (!check.ok) return check.response;

    // 校验空间未解绑（410）且签发该 URL 的设备仍处于激活态（403）
    const accessResp = await roomStub.fetch('https://internal/verify-blob-access', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        spaceId,
        memberId: check.memberId,
        deviceId: check.deviceId,
      }),
    });
    if (!accessResp.ok) return accessResp;

    const rawContentType = request.headers.get('content-type') ?? '';
    const mediaType = rawContentType.split(';')[0]?.trim().toLowerCase() ?? '';
    if (mediaType !== 'application/octet-stream') {
      return errorResponse(
        400,
        'E2EE_PLAINTEXT_REJECTED',
        'PUT blob must use Content-Type: application/octet-stream.',
      );
    }

    // 流式限长读取，杜绝超长流触发 Worker 128 MB OOM
    const readRes = await readBytesWithLimit(
      request,
      check.contentLength,
      'Uploaded ciphertext exceeds signed contentLength.',
    );
    if (!readRes.ok) return readRes.response;

    const bytes = readRes.bytes;
    if (bytes.byteLength < MIN_E2EE_BLOB_BYTES || bytes.byteLength !== check.contentLength) {
      return errorResponse(400, 'BAD_REQUEST', 'Uploaded ciphertext byte length mismatch.');
    }

    // CAS 完整性强闭环：计算真实 SHA-256 并与路径摘要严格比对
    const actualSha256 = await sha256HexBytes(bytes);
    if (actualSha256 !== sha256) {
      return errorResponse(
        400,
        'BAD_REQUEST',
        'Uploaded ciphertext SHA-256 digest does not match path sha256.',
      );
    }

    // 强制不可变条件写（If-None-Match: *），严禁覆写已有 CAS 对象
    const putResult = await env.BLOB_BUCKET.put(objectKey, bytes, {
      onlyIf: { etagDoesNotMatch: '*' },
      httpMetadata: {
        contentType: 'application/octet-stream',
        cacheControl: 'private, max-age=31536000, immutable',
      },
      customMetadata: {
        e2ee: 'aes-256-gcm',
        spaceId,
        sha256,
      },
    });

    let committedSize = bytes.byteLength;
    if (putResult === null) {
      const existingHead = await env.BLOB_BUCKET.head(objectKey);
      if (!existingHead) {
        return errorResponse(409, 'CONFLICT', 'Concurrent blob write conflict.');
      }
      committedSize = existingHead.size;
    }

    const recordResp = await roomStub.fetch('https://internal/record-blob', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        spaceId,
        memberId: check.memberId,
        deviceId: check.deviceId,
        sha256,
        sizeBytes: committedSize,
        tier: check.tier,
        status: 'committed',
      }),
    });
    if (!recordResp.ok) {
      return recordResp;
    }

    return jsonResponse({ ok: true, objectKey, sizeBytes: committedSize }, 200);
  }

  if (request.method === 'GET') {
    const check = await verifyWorkerSignedBlobUrl(url, spaceId, sha256, 'get', env);
    if (!check.ok) return check.response;

    // 校验空间未解绑（410）且签发该 URL 的设备仍处于激活态（403）
    const accessResp = await roomStub.fetch('https://internal/verify-blob-access', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        spaceId,
        memberId: check.memberId,
        deviceId: check.deviceId,
      }),
    });
    if (!accessResp.ok) return accessResp;

    const obj = await env.BLOB_BUCKET.get(objectKey);
    if (!obj) {
      return errorResponse(404, 'NOT_FOUND', 'Encrypted blob not found.');
    }
    return new Response(obj.body, {
      status: 200,
      headers: {
        'content-type': 'application/octet-stream',
        'content-length': String(obj.size),
        'cache-control': 'private, max-age=31536000, immutable',
        'x-content-type-options': 'nosniff',
      },
    });
  }

  return methodNotAllowedResponse(['GET', 'PUT']);
}

// ============================================================================
// Durable Object 1：CoupleRoomDO（单空间强一致 OpLog + 配额对账 + WebSocket Hibernation）
// ============================================================================

export class CoupleRoomDO implements DurableObject {
  private readonly state: DurableObjectState;
  private readonly env: Env;
  private readonly sql: SqlStorage;
  private initialized = false;
  // 按 deviceId 维度内存聚合 WS 每秒帧限流，既防多连接绕过又避免每帧 serializeAttachment 开销
  private readonly wsFrameBuckets = new Map<string, { windowStartMs: number; count: number }>();

  constructor(state: DurableObjectState, env: Env) {
    this.state = state;
    this.env = env;
    this.sql = state.storage.sql;
  }

  private ensureSchema(): void {
    if (this.initialized) return;
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS ops (
        server_cursor INTEGER PRIMARY KEY AUTOINCREMENT,
        op_id TEXT NOT NULL UNIQUE,
        hlc TEXT NOT NULL,
        sender_member_id TEXT NOT NULL,
        sender_device_id TEXT NOT NULL,
        received_at_ms INTEGER NOT NULL,
        envelope_json TEXT NOT NULL
      );
      CREATE TABLE IF NOT EXISTS devices (
        device_id TEXT PRIMARY KEY,
        member_id TEXT NOT NULL,
        current_refresh_jti TEXT NOT NULL,
        refresh_expires_at_ms INTEGER NOT NULL,
        revoked INTEGER NOT NULL DEFAULT 0,
        updated_at_ms INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS used_refresh_jtis (
        jti TEXT PRIMARY KEY,
        device_id TEXT NOT NULL,
        used_at_ms INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS blobs (
        sha256 TEXT PRIMARY KEY,
        size_bytes INTEGER NOT NULL,
        tier TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'committed',
        expires_at_ms INTEGER,
        recorded_at_ms INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS rate_limits (
        bucket TEXT PRIMARY KEY,
        window_start_ms INTEGER NOT NULL,
        count INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
    `);
    this.initialized = true;
  }

  /**
   * 固定时间窗口限流（Fixed-Window Rate Limiting），按业务动作与 deviceId/roomCode 隔离桶。
   */
  private checkRateLimit(bucket: string, limit: number, windowMs: number): number | null {
    const now = Date.now();
    const row = this.sql
      .exec<{ window_start_ms: number; count: number }>(
        'SELECT window_start_ms, count FROM rate_limits WHERE bucket = ?',
        bucket,
      )
      .toArray()[0];

    if (!row || now - row.window_start_ms >= windowMs) {
      this.sql.exec(
        'INSERT OR REPLACE INTO rate_limits (bucket, window_start_ms, count) VALUES (?, ?, 1)',
        bucket,
        now,
      );
      return null;
    }
    if (row.count >= limit) {
      return Math.max(1, Math.ceil((row.window_start_ms + windowMs - now) / 1000));
    }
    this.sql.exec('UPDATE rate_limits SET count = count + 1 WHERE bucket = ?', bucket);
    return null;
  }

  private checkWsDeviceFrameLimit(deviceId: string, maxFps: number, now: number): boolean {
    const bucket = this.wsFrameBuckets.get(deviceId);
    if (!bucket || now - bucket.windowStartMs >= 1000) {
      this.wsFrameBuckets.set(deviceId, { windowStartMs: now, count: 1 });
      return true;
    }
    bucket.count += 1;
    return bucket.count <= maxFps;
  }

  private isDeviceActive(memberId: string, deviceId: string): boolean {
    const row = this.sql
      .exec<{ member_id: string; revoked: number }>(
        'SELECT member_id, revoked FROM devices WHERE device_id = ?',
        deviceId,
      )
      .toArray()[0];
    return Boolean(row && row.revoked === 0 && row.member_id === memberId);
  }

  /**
   * 区分「单设备已被吊销（403 DEVICE_REVOKED）」与「非本空间活跃设备（403 FORBIDDEN）」，
   * 确保单设备吊销后一切 /ops、/blobs、/unbind、/ws、/quota 请求均精准拦截返回 403 DEVICE_REVOKED。
   */
  private checkDeviceAccessError(memberId: string, deviceId: string): Response | null {
    const row = this.sql
      .exec<{ member_id: string; revoked: number }>(
        'SELECT member_id, revoked FROM devices WHERE device_id = ?',
        deviceId,
      )
      .toArray()[0];
    if (!row || row.member_id !== memberId) {
      return errorResponse(403, 'FORBIDDEN', 'Device session is not active.');
    }
    if (row.revoked !== 0) {
      return errorResponse(
        403,
        'DEVICE_REVOKED',
        'Device session has been revoked from this couple space.',
      );
    }
    return null;
  }

  private getMetaValue(key: string): string | null {
    const row = this.sql
      .exec<{ value: string }>('SELECT value FROM meta WHERE key = ?', key)
      .toArray()[0];
    return row?.value ?? null;
  }

  private getPendingBindingReleaseMembers(): string[] {
    const raw = this.getMetaValue('pending_binding_releases');
    if (!raw) return [];
    try {
      const parsed: unknown = JSON.parse(raw);
      if (!Array.isArray(parsed)) return [];
      return parsed.filter((item): item is string => typeof item === 'string' && assertValidMemberOrDeviceId(item));
    } catch {
      return [];
    }
  }

  private savePendingBindingReleaseMembers(memberIds: string[]): void {
    const unique = Array.from(new Set(memberIds.filter((id) => assertValidMemberOrDeviceId(id))));
    this.sql.exec(
      "INSERT OR REPLACE INTO meta (key, value) VALUES ('pending_binding_releases', ?)",
      JSON.stringify(unique),
    );
  }

  private async retryPendingBindingReleases(
    spaceId: string,
    unboundAtMs: number,
  ): Promise<boolean> {
    const pending = this.getPendingBindingReleaseMembers();
    if (pending.length === 0) return false;
    const remaining: string[] = [];
    for (const targetMemberId of pending) {
      let released = false;
      try {
        released = await releaseMemberBindingByUnbind(this.env, {
          memberId: targetMemberId,
          spaceId,
          unboundAtMs,
        });
      } catch {
        released = false;
      }
      if (!released) {
        remaining.push(targetMemberId);
      }
    }
    this.savePendingBindingReleaseMembers(remaining);
    return remaining.length > 0;
  }

  private getLatestCursor(): number {
    const row = this.sql
      .exec<{ max_cursor: number | null }>('SELECT MAX(server_cursor) AS max_cursor FROM ops')
      .toArray()[0];
    return row?.max_cursor ?? 0;
  }

  private countUniqueOnlineDevices(excludeWs?: WebSocket): number {
    const devices = new Set<string>();
    for (const ws of this.state.getWebSockets()) {
      if (excludeWs && ws === excludeWs) continue;
      const attachment = ws.deserializeAttachment() as WsAttachment | null;
      if (attachment?.deviceId) {
        devices.add(attachment.deviceId);
      }
    }
    return devices.size;
  }

  private getUnboundState(): {
    unboundByMemberId: string;
    unboundByDeviceId: string;
    unboundAtMs: number;
    unbindProof?: string;
  } | null {
    if (this.getMetaValue('unbound') !== '1') return null;
    const rawProof = this.getMetaValue('unbind_proof')?.trim().toLowerCase() ?? '';
    return {
      unboundByMemberId: this.getMetaValue('unbound_by_member_id') ?? '',
      unboundByDeviceId: this.getMetaValue('unbound_by_device_id') ?? '',
      unboundAtMs: Number.parseInt(this.getMetaValue('unbound_at_ms') ?? '0', 10) || 0,
      ...(SHA256_HEX_RE.test(rawProof) ? { unbindProof: rawProof } : {}),
    };
  }

  private buildSpaceUnboundResponse(spaceId: string): Response | null {
    const unbound = this.getUnboundState();
    if (!unbound) return null;
    // 严格遵守零知识红线：仅原样回传发起方计算的 unbindProof，服务端绝不输出密码学验签布尔声称
    return jsonResponse(
      {
        error: 'SPACE_UNBOUND',
        message: 'Couple space has been unbound.',
        spaceId,
        unboundByMemberId: unbound.unboundByMemberId,
        unboundAtMs: unbound.unboundAtMs,
        ...(unbound.unbindProof ? { unbindProof: unbound.unbindProof } : {}),
      },
      410,
      { 'X-WithYou-Status': 'SPACE_UNBOUND' },
    );
  }

  private closeDeviceWebSockets(
    deviceId: string,
    code: number,
    reason: string,
    finalFrame?: Record<string, unknown>,
  ): void {
    const serializedFrame = finalFrame ? JSON.stringify(finalFrame) : null;
    for (const ws of this.state.getWebSockets(`device:${deviceId}`)) {
      if (serializedFrame) {
        try {
          ws.send(serializedFrame);
        } catch {
          // 忽略发送失败
        }
      }
      try {
        ws.close(code, reason);
      } catch {
        // 忽略已关闭连接
      }
    }
    this.wsFrameBuckets.delete(deviceId);
  }

  private broadcastToSpace(payload: Record<string, unknown>, excludeDeviceId?: string): void {
    const text = JSON.stringify(payload);
    for (const ws of this.state.getWebSockets()) {
      const attachment = ws.deserializeAttachment() as WsAttachment | null;
      if (excludeDeviceId && attachment?.deviceId === excludeDeviceId) {
        continue;
      }
      try {
        ws.send(text);
      } catch {
        // 连接已失效时静默忽略，由 webSocketClose 清理
      }
    }
  }

  /**
   * 对到期 `reserved` 记录逐条调用 `BLOB_BUCKET.head` 对账：
   * - R2 实存则升级为 `committed` 并记账真实 `head.size`（彻底封堵原生 SigV4 5 分钟后配额归零白嫖）；
   * - R2 确实未上传且已过预留期才删除预留释放配额。
   */
  private async reconcileExpiredReservations(spaceId: string, maxBatch = 20): Promise<boolean> {
    if (!spaceId) return false;
    const now = Date.now();
    const expiredRows = this.sql
      .exec<{ sha256: string; expires_at_ms: number }>(
        `SELECT sha256, expires_at_ms
         FROM blobs
         WHERE status = 'reserved' AND expires_at_ms IS NOT NULL AND expires_at_ms <= ?
         ORDER BY expires_at_ms ASC
         LIMIT ?`,
        now,
        maxBatch,
      )
      .toArray();

    for (const row of expiredRows) {
      const head = await this.env.BLOB_BUCKET.head(buildBlobObjectKey(spaceId, row.sha256));
      const ts = Date.now();
      if (head) {
        this.sql.exec(
          `UPDATE blobs
           SET status = 'committed', size_bytes = ?, expires_at_ms = NULL, recorded_at_ms = ?
           WHERE sha256 = ?`,
          head.size,
          ts,
          row.sha256,
        );
      } else {
        // 仅在仍为同批次过期 reserved 时才安全删除，避免误删并发续约的新预留
        this.sql.exec(
          `DELETE FROM blobs
           WHERE sha256 = ? AND status = 'reserved' AND expires_at_ms = ?`,
          row.sha256,
          row.expires_at_ms,
        );
      }
    }

    const remaining =
      this.sql
        .exec<{ cnt: number }>(
          "SELECT COUNT(*) AS cnt FROM blobs WHERE status = 'reserved' AND expires_at_ms IS NOT NULL AND expires_at_ms <= ?",
          Date.now(),
        )
        .toArray()[0]?.cnt ?? 0;
    return remaining > 0;
  }

  private async scheduleNextAlarm(): Promise<void> {
    const now = Date.now();
    const candidates: number[] = [];

    const cleanupDone = this.getMetaValue('cleanup_done');
    const cleanupAtRaw = this.getMetaValue('cleanup_at_ms');
    if (cleanupDone !== '1' && cleanupAtRaw) {
      const cleanupAt = Number.parseInt(cleanupAtRaw, 10);
      if (Number.isFinite(cleanupAt) && cleanupAt > 0) {
        candidates.push(cleanupAt);
      }
    }

    const nextReserved = this.sql
      .exec<{ next_exp: number | null }>(
        "SELECT MIN(expires_at_ms) AS next_exp FROM blobs WHERE status = 'reserved' AND expires_at_ms IS NOT NULL",
      )
      .toArray()[0]?.next_exp;
    if (typeof nextReserved === 'number' && Number.isFinite(nextReserved)) {
      candidates.push(nextReserved + 5_000);
    }

    const pendingBindingReleases = this.getPendingBindingReleaseMembers();
    if (pendingBindingReleases.length > 0) {
      candidates.push(now + 10_000);
    }

    if (candidates.length === 0) return;
    const earliest = Math.max(now + 1_000, Math.min(...candidates));
    await this.state.storage.setAlarm(earliest);
  }

  async alarm(): Promise<void> {
    this.ensureSchema();
    const spaceId = this.getMetaValue('space_id');
    if (!spaceId) return;

    const now = Date.now();
    const unbound = this.getUnboundState();

    // 场景 0：已解绑空间若有尚未释放完成的 MemberBindingRegistryDO 锁，优先幂等重试直至全部释放
    let hasPendingBindingReleases = false;
    if (unbound) {
      hasPendingBindingReleases = await this.retryPendingBindingReleases(
        spaceId,
        unbound.unboundAtMs || now,
      );
    }

    const cleanupDone = this.getMetaValue('cleanup_done');
    const cleanupAtRaw = this.getMetaValue('cleanup_at_ms');
    const cleanupAtMs = cleanupAtRaw ? Number.parseInt(cleanupAtRaw, 10) : 0;

    // 场景 1：已解绑空间到期物理清理 R2 密文对象与 ops 表（仅保留极简 410 墓碑与 unbindProof）
    if (unbound && cleanupDone !== '1' && cleanupAtMs > 0 && now >= cleanupAtMs) {
      const prefix = `spaces/${spaceId}/blobs/`;
      const listed = await this.env.BLOB_BUCKET.list({ prefix, limit: 100 });
      if (listed.objects.length > 0) {
        await this.env.BLOB_BUCKET.delete(listed.objects.map((o) => o.key));
      }
      if (listed.truncated) {
        await this.state.storage.setAlarm(Date.now() + 5_000);
        return;
      }

      this.state.storage.transactionSync(() => {
        this.sql.exec('DELETE FROM ops');
        this.sql.exec('DELETE FROM blobs');
        this.sql.exec('DELETE FROM used_refresh_jtis');
        this.sql.exec('DELETE FROM rate_limits');
        this.sql.exec("INSERT OR REPLACE INTO meta (key, value) VALUES ('cleanup_done', '1')");
        this.sql.exec(
          "INSERT OR REPLACE INTO meta (key, value) VALUES ('cleanup_completed_at_ms', ?)",
          String(Date.now()),
        );
      });
      if (hasPendingBindingReleases) {
        await this.state.storage.setAlarm(Date.now() + 30_000);
      }
      return;
    }

    if (hasPendingBindingReleases) {
      await this.state.storage.setAlarm(Date.now() + 30_000);
      return;
    }

    // 场景 2：常规空间对账到期的 reserved R2 配额预留
    const hasMoreExpired = await this.reconcileExpiredReservations(spaceId, 40);
    if (hasMoreExpired) {
      await this.state.storage.setAlarm(Date.now() + 5_000);
      return;
    }
    await this.scheduleNextAlarm();
  }

  async fetch(request: Request): Promise<Response> {
    this.ensureSchema();
    const url = new URL(request.url);
    const path = normalizePath(url.pathname);

    if (path === '/register-device' && request.method === 'POST') {
      const body = (await request.json()) as {
        mode:
          | 'create_new_space'
          | 'authenticated_existing_space'
          | 'pairing_join'
          | 'pairing_join_same_member';
        authenticatedDeviceId?: string;
        hostMemberId?: string;
        spaceId: string;
        memberId: string;
        deviceId: string;
        refreshJti: string;
        refreshExpiresAtMs: number;
        pairingJoinedNotice?: Record<string, unknown>;
      };

      // 顶部强制解绑墓碑检查：已解绑空间永久返回 410 SPACE_UNBOUND
      const unboundResp = this.buildSpaceUnboundResponse(body.spaceId);
      if (unboundResp) return unboundResp;

      const existingSpaceMeta = this.getMetaValue('space_id');
      const existingDeviceCount =
        this.sql.exec<{ cnt: number }>('SELECT COUNT(*) AS cnt FROM devices').toArray()[0]?.cnt ??
        0;
      const spaceInitialized = Boolean(existingSpaceMeta || existingDeviceCount > 0);

      if (body.mode === 'create_new_space' && spaceInitialized) {
        return errorResponse(
          409,
          'SPACE_ALREADY_EXISTS',
          'Space already initialized; authenticate with an existing active device token to pair additional devices.',
        );
      }

      if (body.mode === 'authenticated_existing_space') {
        if (
          !spaceInitialized ||
          !body.authenticatedDeviceId ||
          body.authenticatedDeviceId !== body.deviceId
        ) {
          return errorResponse(403, 'FORBIDDEN', 'Existing space authorization required.');
        }
        const authErr = this.checkDeviceAccessError(body.memberId, body.authenticatedDeviceId);
        if (authErr) return authErr;
      }

      if (body.mode === 'pairing_join' || body.mode === 'pairing_join_same_member') {
        if (!spaceInitialized || !body.hostMemberId) {
          return errorResponse(403, 'FORBIDDEN', 'Pairing join requires an initialized host space.');
        }
        const hostActive = this.sql
          .exec<{ cnt: number }>(
            'SELECT COUNT(*) AS cnt FROM devices WHERE member_id = ? AND revoked = 0',
            body.hostMemberId,
          )
          .toArray()[0]?.cnt;
        if (!hostActive || hostActive <= 0) {
          return errorResponse(403, 'FORBIDDEN', 'Host member is no longer active in this space.');
        }
        if (body.mode === 'pairing_join' && body.memberId === body.hostMemberId) {
          return errorResponse(
            409,
            'SELF_PAIRING_FORBIDDEN',
            'Partner join requires a different memberId; use same_member_device with Bearer auth to add your own device.',
          );
        }
        if (body.mode === 'pairing_join_same_member') {
          if (
            body.memberId !== body.hostMemberId ||
            !body.authenticatedDeviceId ||
            body.authenticatedDeviceId === body.deviceId
          ) {
            return errorResponse(
              403,
              'FORBIDDEN',
              'same_member_device join requires an active authenticated device of the same member.',
            );
          }
          const authErr = this.checkDeviceAccessError(body.memberId, body.authenticatedDeviceId);
          if (authErr) return authErr;
        }
      }

      // P0-4 防跨成员踢人、防设备身份接管、防已吊销设备复活：写前显式查询现有 device_id
      const existingDevice = this.sql
        .exec<{ member_id: string; revoked: number }>(
          'SELECT member_id, revoked FROM devices WHERE device_id = ?',
          body.deviceId,
        )
        .toArray()[0];

      if (existingDevice) {
        if (existingDevice.member_id !== body.memberId) {
          return errorResponse(
            409,
            'DEVICE_OWNERSHIP_CONFLICT',
            'deviceId is already bound to another member in this space.',
          );
        }
        if (existingDevice.revoked !== 0) {
          return errorResponse(
            403,
            'DEVICE_REVOKED',
            'Revoked deviceId cannot be reactivated; generate a new deviceId.',
          );
        }
        if (body.mode === 'pairing_join' || body.mode === 'pairing_join_same_member') {
          return errorResponse(
            409,
            'DEVICE_ALREADY_EXISTS',
            'Pairing join cannot reuse an existing deviceId; generate a new deviceId.',
          );
        }
      }

      const members = this.sql
        .exec<{ member_id: string }>('SELECT DISTINCT member_id FROM devices WHERE revoked = 0')
        .toArray()
        .map((r) => r.member_id);

      if (!members.includes(body.memberId) && members.length >= MAX_MEMBERS_PER_SPACE) {
        return errorResponse(
          409,
          'SPACE_MEMBER_LIMIT_REACHED',
          'A couple space allows at most 2 members.',
        );
      }

      const memberDevices = this.sql
        .exec<{ device_id: string }>(
          'SELECT device_id FROM devices WHERE member_id = ? AND revoked = 0',
          body.memberId,
        )
        .toArray()
        .map((r) => r.device_id);

      if (!memberDevices.includes(body.deviceId) && memberDevices.length >= MAX_DEVICES_PER_MEMBER) {
        return errorResponse(
          409,
          'SPACE_MEMBER_LIMIT_REACHED',
          'Active device limit per member reached.',
        );
      }

      const now = Date.now();
      this.state.storage.transactionSync(() => {
        this.sql.exec(
          'INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)',
          'space_id',
          body.spaceId,
        );
        if (existingDevice) {
          this.sql.exec(
            `UPDATE devices
             SET current_refresh_jti = ?, refresh_expires_at_ms = ?, updated_at_ms = ?
             WHERE device_id = ? AND member_id = ? AND revoked = 0`,
            body.refreshJti,
            body.refreshExpiresAtMs,
            now,
            body.deviceId,
            body.memberId,
          );
        } else {
          this.sql.exec(
            `INSERT INTO devices
              (device_id, member_id, current_refresh_jti, refresh_expires_at_ms, revoked, updated_at_ms)
             VALUES (?, ?, ?, ?, 0, ?)`,
            body.deviceId,
            body.memberId,
            body.refreshJti,
            body.refreshExpiresAtMs,
            now,
          );
        }
      });

      if (body.pairingJoinedNotice) {
        this.broadcastToSpace(
          {
            type: 'pairing_joined',
            ...body.pairingJoinedNotice,
            serverTimeMs: now,
          },
          body.deviceId,
        );
      }

      if (body.mode !== 'create_new_space') {
        this.broadcastToSpace(
          {
            type: 'device_registered',
            spaceId: body.spaceId,
            memberId: body.memberId,
            deviceId: body.deviceId,
            mode: body.mode,
            memberDeviceCount: existingDevice ? memberDevices.length : memberDevices.length + 1,
            serverTimeMs: now,
          },
          body.deviceId,
        );
      }

      return jsonResponse({ ok: true });
    }

    if (path === '/rollback-create' && request.method === 'POST') {
      const body = (await request.json()) as {
        spaceId: string;
        memberId?: string;
        deviceId: string;
        refreshJti: string;
        claimToken?: string;
      };
      const rollbackResult = this.state.storage.transactionSync((): {
        rolledBack: boolean;
        memberId: string;
      } => {
        const deviceCount =
          this.sql.exec<{ cnt: number }>('SELECT COUNT(*) AS cnt FROM devices').toArray()[0]
            ?.cnt ?? 0;
        const opsCount =
          this.sql.exec<{ cnt: number }>('SELECT COUNT(*) AS cnt FROM ops').toArray()[0]?.cnt ?? 0;
        const blobsCount =
          this.sql.exec<{ cnt: number }>('SELECT COUNT(*) AS cnt FROM blobs').toArray()[0]?.cnt ??
          0;
        if (deviceCount !== 1 || opsCount !== 0 || blobsCount !== 0 || this.getUnboundState()) {
          return { rolledBack: false, memberId: '' };
        }
        const matched = this.sql
          .exec<{ device_id: string; member_id: string }>(
            'SELECT device_id, member_id FROM devices WHERE device_id = ? AND current_refresh_jti = ?',
            body.deviceId,
            body.refreshJti,
          )
          .toArray()[0];
        if (!matched) return { rolledBack: false, memberId: '' };
        this.sql.exec('DELETE FROM devices WHERE device_id = ?', body.deviceId);
        this.sql.exec("DELETE FROM meta WHERE key = 'space_id'");
        return { rolledBack: true, memberId: matched.member_id };
      });
      const releaseMemberId = rollbackResult.memberId || body.memberId || '';
      if (rollbackResult.rolledBack && releaseMemberId && body.claimToken) {
        await releaseMemberBindingByClaim(this.env, {
          memberId: releaseMemberId,
          spaceId: body.spaceId,
          claimToken: body.claimToken,
        }).catch(() => undefined);
      }
      return jsonResponse({ ok: true, rolledBack: rollbackResult.rolledBack });
    }

    if (path === '/rollback-device' && request.method === 'POST') {
      const body = (await request.json()) as {
        spaceId?: string;
        memberId?: string;
        deviceId?: string;
        refreshJti?: string;
      };
      const deviceId = typeof body.deviceId === 'string' ? body.deviceId.trim() : '';
      const refreshJti = typeof body.refreshJti === 'string' ? body.refreshJti.trim() : '';
      const expectedMemberId = typeof body.memberId === 'string' ? body.memberId.trim() : '';
      if (!deviceId || !refreshJti) {
        return jsonResponse({ ok: true, rolledBack: false });
      }
      const rolledBack = this.state.storage.transactionSync((): boolean => {
        if (this.getUnboundState()) {
          return false;
        }
        const matched = this.sql
          .exec<{ device_id: string; member_id: string; revoked: number }>(
            'SELECT device_id, member_id, revoked FROM devices WHERE device_id = ? AND current_refresh_jti = ?',
            deviceId,
            refreshJti,
          )
          .toArray()[0];
        if (!matched || matched.revoked !== 0) {
          return false;
        }
        if (expectedMemberId && matched.member_id !== expectedMemberId) {
          return false;
        }
        const deviceOpsCount =
          this.sql
            .exec<{ cnt: number }>(
              'SELECT COUNT(*) AS cnt FROM ops WHERE sender_device_id = ?',
              deviceId,
            )
            .toArray()[0]?.cnt ?? 0;
        if (deviceOpsCount !== 0) {
          return false;
        }
        // 精确删除刚加入的单设备记录，保留房主与空间内其他所有设备及 meta.space_id
        this.sql.exec(
          'DELETE FROM devices WHERE device_id = ? AND current_refresh_jti = ?',
          deviceId,
          refreshJti,
        );
        return true;
      });
      return jsonResponse({ ok: true, rolledBack });
    }

    if (path === '/revoke-device' && request.method === 'POST') {
      const spaceId = request.headers.get('x-wy-space-id') ?? '';
      const callerMemberId = request.headers.get('x-wy-member-id') ?? '';
      const callerDeviceId = request.headers.get('x-wy-device-id') ?? '';
      const body = (await request.json()) as { targetDeviceId?: string };
      const targetDeviceId = typeof body.targetDeviceId === 'string' ? body.targetDeviceId : '';

      const unboundResp = this.buildSpaceUnboundResponse(spaceId);
      if (unboundResp) return unboundResp;

      const accessErr = this.checkDeviceAccessError(callerMemberId, callerDeviceId);
      if (accessErr) return accessErr;

      const retry = this.checkRateLimit(`revoke:${callerDeviceId}`, 20, 60_000);
      if (retry !== null) {
        return errorResponse(429, 'RATE_LIMITED', 'Device revoke rate limit exceeded.', retry);
      }

      if (!assertValidMemberOrDeviceId(targetDeviceId)) {
        return errorResponse(400, 'BAD_REQUEST', 'Invalid target deviceId.');
      }
      if (targetDeviceId === callerDeviceId) {
        return errorResponse(
          400,
          'BAD_REQUEST',
          'Cannot revoke the current active device; invoke from another active device or unbind the space.',
        );
      }

      const target = this.sql
        .exec<{ member_id: string; current_refresh_jti: string; revoked: number }>(
          'SELECT member_id, current_refresh_jti, revoked FROM devices WHERE device_id = ?',
          targetDeviceId,
        )
        .toArray()[0];

      if (!target) {
        return errorResponse(404, 'NOT_FOUND', 'Target device not found in this space.');
      }
      if (target.member_id !== callerMemberId) {
        return errorResponse(
          403,
          'FORBIDDEN',
          'Only another active device of the same member can revoke this device.',
        );
      }

      const now = Date.now();
      const alreadyRevoked = target.revoked !== 0;

      this.state.storage.transactionSync(() => {
        if (target.current_refresh_jti) {
          this.sql.exec(
            'INSERT OR IGNORE INTO used_refresh_jtis (jti, device_id, used_at_ms) VALUES (?, ?, ?)',
            target.current_refresh_jti,
            targetDeviceId,
            now,
          );
        }
        this.sql.exec(
          `UPDATE devices
           SET revoked = 1, current_refresh_jti = '', updated_at_ms = ?
           WHERE device_id = ? AND member_id = ?`,
          now,
          targetDeviceId,
          callerMemberId,
        );
      });

      // 立刻推送 DEVICE_REVOKED 并踢断目标设备全部 WebSocket
      this.closeDeviceWebSockets(targetDeviceId, 4401, 'DEVICE_REVOKED', {
        type: 'error',
        code: 'DEVICE_REVOKED',
        statusCode: 403,
        message: 'This device has been revoked by another active device of the same member.',
      });

      this.broadcastToSpace(
        {
          type: 'device_revoked',
          spaceId,
          memberId: callerMemberId,
          revokedDeviceId: targetDeviceId,
          revokedByDeviceId: callerDeviceId,
          revokedAtMs: now,
          serverTimeMs: now,
        },
        targetDeviceId,
      );

      return jsonResponse({
        ok: true,
        spaceId,
        memberId: callerMemberId,
        revokedDeviceId: targetDeviceId,
        revokedByDeviceId: callerDeviceId,
        alreadyRevoked,
        revokedAtMs: now,
        serverTimeMs: now,
      });
    }

    if (path === '/verify-poll' && request.method === 'POST') {
      const body = (await request.json()) as {
        spaceId: string;
        memberId: string;
        deviceId: string;
        roomCode: string;
      };
      const unboundResp = this.buildSpaceUnboundResponse(body.spaceId);
      if (unboundResp) return unboundResp;
      const accessErr = this.checkDeviceAccessError(body.memberId, body.deviceId);
      if (accessErr) return accessErr;
      const retry = this.checkRateLimit(`pairing-poll:${body.roomCode}`, 30, 60_000);
      if (retry !== null) {
        return errorResponse(429, 'RATE_LIMITED', 'Pairing poll rate limit exceeded.', retry);
      }
      return jsonResponse({ ok: true });
    }

    if (path === '/verify-blob-access' && request.method === 'POST') {
      const body = (await request.json()) as {
        spaceId: string;
        memberId: string;
        deviceId: string;
      };
      const unboundResp = this.buildSpaceUnboundResponse(body.spaceId);
      if (unboundResp) return unboundResp;
      const accessErr = this.checkDeviceAccessError(body.memberId, body.deviceId);
      if (accessErr) return accessErr;
      return jsonResponse({ ok: true });
    }

    if (path === '/rotate-refresh' && request.method === 'POST') {
      const body = (await request.json()) as {
        spaceId?: string;
        memberId: string;
        deviceId: string;
        previousJti: string;
        nextJti: string;
        nextExpiresAtMs: number;
      };
      // 按 deviceId 隔离刷新限流桶，防止单设备重放拖垮伴侣正常换签
      const retry = this.checkRateLimit(`refresh:${body.deviceId}`, 30, 60_000);
      if (retry !== null) {
        return errorResponse(429, 'RATE_LIMITED', 'Refresh rate limit exceeded.', retry);
      }
      const unboundResp = this.buildSpaceUnboundResponse(body.spaceId ?? '');
      if (unboundResp) return unboundResp;

      const now = Date.now();
      const refreshTtlMs = parsePositiveInt(this.env.REFRESH_TOKEN_TTL_SECONDS, 2_592_000) * 1000;
      // 顺手清理已超过 Refresh Token 有效期的历史 jti，避免表无限增长
      this.sql.exec('DELETE FROM used_refresh_jtis WHERE used_at_ms < ?', now - refreshTtlMs);

      const used = this.sql
        .exec<{ jti: string }>('SELECT jti FROM used_refresh_jtis WHERE jti = ?', body.previousJti)
        .toArray()[0];

      if (used) {
        // 检测到 Refresh Token 重放攻击：立刻吊销该设备会话并强制断开其全部活跃 WS 连接
        this.sql.exec(
          'UPDATE devices SET revoked = 1, updated_at_ms = ? WHERE device_id = ?',
          now,
          body.deviceId,
        );
        this.closeDeviceWebSockets(body.deviceId, 4401, 'DEVICE_REVOKED');
        return errorResponse(
          401,
          'TOKEN_REUSE_DETECTED',
          'Refresh token reuse detected; device session revoked.',
        );
      }

      const device = this.sql
        .exec<{ member_id: string; current_refresh_jti: string; revoked: number }>(
          'SELECT member_id, current_refresh_jti, revoked FROM devices WHERE device_id = ?',
          body.deviceId,
        )
        .toArray()[0];

      if (device && device.member_id === body.memberId && device.revoked !== 0) {
        return errorResponse(401, 'DEVICE_REVOKED', 'Device session has been revoked.');
      }
      if (
        !device ||
        device.member_id !== body.memberId ||
        device.current_refresh_jti !== body.previousJti
      ) {
        return errorResponse(401, 'UNAUTHORIZED', 'Device session is revoked or invalid.');
      }

      this.state.storage.transactionSync(() => {
        this.sql.exec(
          'INSERT INTO used_refresh_jtis (jti, device_id, used_at_ms) VALUES (?, ?, ?)',
          body.previousJti,
          body.deviceId,
          now,
        );
        this.sql.exec(
          `UPDATE devices
           SET current_refresh_jti = ?, refresh_expires_at_ms = ?, updated_at_ms = ?
           WHERE device_id = ? AND revoked = 0`,
          body.nextJti,
          body.nextExpiresAtMs,
          now,
          body.deviceId,
        );
      });

      return jsonResponse({ ok: true });
    }

    if (path === '/presign-gate' && request.method === 'POST') {
      const body = (await request.json()) as {
        spaceId: string;
        memberId: string;
        deviceId: string;
        operation: 'put' | 'get';
        sha256: string;
        contentLength: number;
        tier: BlobTier;
        reservationExpiresAtMs: number;
      };
      const spaceId = body.spaceId || request.headers.get('x-wy-space-id') || '';
      const memberId = body.memberId || request.headers.get('x-wy-member-id') || '';
      const deviceId = body.deviceId || request.headers.get('x-wy-device-id') || '';

      // 1. 优先校验解绑墓碑（410）与设备激活状态（已吊销返 403 DEVICE_REVOKED）
      const unboundResp = this.buildSpaceUnboundResponse(spaceId);
      if (unboundResp) return unboundResp;
      const accessErr = this.checkDeviceAccessError(memberId, deviceId);
      if (accessErr) return accessErr;

      // 2. 按 deviceId 隔离预签名限流桶
      const limit = parsePositiveInt(this.env.RATE_LIMIT_PRESIGN_PER_MINUTE, 120);
      const retry = this.checkRateLimit(`presign:${deviceId}`, limit, 60_000);
      if (retry !== null) {
        return errorResponse(429, 'RATE_LIMITED', 'Presign rate limit exceeded.', retry);
      }

      const objectKey = buildBlobObjectKey(spaceId, body.sha256);

      // 3. 查询 R2 实存状态：对 PUT 优先判断 CAS 秒传命中，避免满配额时误拦重复块
      const head = await this.env.BLOB_BUCKET.head(objectKey);

      // R2 I/O 后复核解绑与设备状态防竞态
      const unboundAfterHead = this.buildSpaceUnboundResponse(spaceId);
      if (unboundAfterHead) return unboundAfterHead;
      const accessErrAfterHead = this.checkDeviceAccessError(memberId, deviceId);
      if (accessErrAfterHead) return accessErrAfterHead;

      if (body.operation === 'get') {
        if (!head) {
          return errorResponse(404, 'NOT_FOUND', 'Encrypted blob does not exist.');
        }
        this.sql.exec(
          `INSERT INTO blobs (sha256, size_bytes, tier, status, expires_at_ms, recorded_at_ms)
           VALUES (?, ?, ?, 'committed', NULL, ?)
           ON CONFLICT(sha256) DO UPDATE SET
             size_bytes = excluded.size_bytes,
             status = 'committed',
             expires_at_ms = NULL,
             recorded_at_ms = excluded.recorded_at_ms`,
          body.sha256,
          head.size,
          body.tier,
          Date.now(),
        );
        return jsonResponse({ ok: true, alreadyExists: true, sizeBytes: head.size });
      }

      // operation === 'put'
      if (head) {
        this.sql.exec(
          `INSERT INTO blobs (sha256, size_bytes, tier, status, expires_at_ms, recorded_at_ms)
           VALUES (?, ?, ?, 'committed', NULL, ?)
           ON CONFLICT(sha256) DO UPDATE SET
             size_bytes = excluded.size_bytes,
             status = 'committed',
             expires_at_ms = NULL,
             recorded_at_ms = excluded.recorded_at_ms`,
          body.sha256,
          head.size,
          body.tier,
          Date.now(),
        );
        return jsonResponse({ ok: true, alreadyExists: true, sizeBytes: head.size });
      }

      // 仅对经过 R2 head 确认的到期预留执行对账（绝不盲删，防 SigV4 5 分钟后配额归零漏洞）
      await this.reconcileExpiredReservations(spaceId, 16);

      const unboundAfterReconcile = this.buildSpaceUnboundResponse(spaceId);
      if (unboundAfterReconcile) return unboundAfterReconcile;
      const accessErrAfterReconcile = this.checkDeviceAccessError(memberId, deviceId);
      if (accessErrAfterReconcile) return accessErrAfterReconcile;

      const now = Date.now();
      const quotaBytes = parsePositiveInt(this.env.DEFAULT_SPACE_QUOTA_BYTES, 5_368_709_120);
      const reserveUntil =
        body.reservationExpiresAtMs || now + clampPresignTtlSeconds(this.env) * 1000;

      const outcome = this.state.storage.transactionSync((): 'committed' | 'reserved' | 'quota' => {
        const existing = this.sql
          .exec<{ status: string }>('SELECT status FROM blobs WHERE sha256 = ?', body.sha256)
          .toArray()[0];
        if (existing?.status === 'committed') {
          return 'committed';
        }
        const usedRow = this.sql
          .exec<{ total: number | null }>(
            'SELECT SUM(size_bytes) AS total FROM blobs WHERE sha256 != ?',
            body.sha256,
          )
          .toArray()[0];
        const usedBytes = usedRow?.total ?? 0;
        if (usedBytes + body.contentLength > quotaBytes) {
          return 'quota';
        }
        this.sql.exec(
          `INSERT INTO blobs (sha256, size_bytes, tier, status, expires_at_ms, recorded_at_ms)
           VALUES (?, ?, ?, 'reserved', ?, ?)
           ON CONFLICT(sha256) DO UPDATE SET
             size_bytes = excluded.size_bytes,
             tier = excluded.tier,
             status = 'reserved',
             expires_at_ms = excluded.expires_at_ms,
             recorded_at_ms = excluded.recorded_at_ms`,
          body.sha256,
          body.contentLength,
          body.tier,
          reserveUntil,
          now,
        );
        return 'reserved';
      });

      if (outcome === 'quota') {
        return errorResponse(413, 'QUOTA_EXCEEDED', 'Couple space storage quota exceeded.');
      }
      if (outcome === 'committed') {
        return jsonResponse({ ok: true, alreadyExists: true });
      }

      await this.scheduleNextAlarm();
      return jsonResponse({ ok: true, alreadyExists: false });
    }

    if (path === '/commit-blob' && request.method === 'POST') {
      const body = (await request.json()) as {
        spaceId: string;
        memberId: string;
        deviceId: string;
        sha256: string;
        tier?: BlobTier;
      };
      const unboundResp = this.buildSpaceUnboundResponse(body.spaceId);
      if (unboundResp) return unboundResp;
      const accessErr = this.checkDeviceAccessError(body.memberId, body.deviceId);
      if (accessErr) return accessErr;
      const limit = parsePositiveInt(this.env.RATE_LIMIT_PRESIGN_PER_MINUTE, 120);
      const retry = this.checkRateLimit(`presign:${body.deviceId}`, limit, 60_000);
      if (retry !== null) {
        return errorResponse(429, 'RATE_LIMITED', 'Blob commit rate limit exceeded.', retry);
      }

      const objectKey = buildBlobObjectKey(body.spaceId, body.sha256);
      const head = await this.env.BLOB_BUCKET.head(objectKey);
      const unboundAfter = this.buildSpaceUnboundResponse(body.spaceId);
      if (unboundAfter) return unboundAfter;
      const accessErrAfter = this.checkDeviceAccessError(body.memberId, body.deviceId);
      if (accessErrAfter) return accessErrAfter;
      if (!head) {
        return errorResponse(404, 'NOT_FOUND', 'Encrypted blob not found in R2 storage.');
      }

      const now = Date.now();
      this.sql.exec(
        `INSERT INTO blobs (sha256, size_bytes, tier, status, expires_at_ms, recorded_at_ms)
         VALUES (?, ?, ?, 'committed', NULL, ?)
         ON CONFLICT(sha256) DO UPDATE SET
           size_bytes = excluded.size_bytes,
           status = 'committed',
           expires_at_ms = NULL,
           recorded_at_ms = excluded.recorded_at_ms`,
        body.sha256,
        head.size,
        body.tier ?? 'thumb',
        now,
      );
      return jsonResponse({
        spaceId: body.spaceId,
        sha256: body.sha256,
        objectKey,
        sizeBytes: head.size,
        status: 'committed',
        serverTimeMs: now,
      });
    }

    if (path === '/record-blob' && request.method === 'POST') {
      const body = (await request.json()) as {
        spaceId?: string;
        memberId?: string;
        deviceId?: string;
        sha256: string;
        sizeBytes: number;
        tier: BlobTier;
        status?: 'committed' | 'reserved';
      };
      const spaceId = body.spaceId ?? this.getMetaValue('space_id') ?? '';
      const unboundResp = this.buildSpaceUnboundResponse(spaceId);
      if (unboundResp) return unboundResp;
      if (body.memberId && body.deviceId) {
        const accessErr = this.checkDeviceAccessError(body.memberId, body.deviceId);
        if (accessErr) return accessErr;
      }
      const status = body.status ?? 'committed';
      this.sql.exec(
        `INSERT INTO blobs (sha256, size_bytes, tier, status, expires_at_ms, recorded_at_ms)
         VALUES (?, ?, ?, ?, NULL, ?)
         ON CONFLICT(sha256) DO UPDATE SET
           size_bytes = excluded.size_bytes,
           tier = CASE WHEN blobs.tier IS NOT NULL AND blobs.tier != '' THEN blobs.tier ELSE excluded.tier END,
           status = 'committed',
           expires_at_ms = NULL,
           recorded_at_ms = excluded.recorded_at_ms`,
        body.sha256,
        body.sizeBytes,
        body.tier,
        status,
        Date.now(),
      );
      return jsonResponse({ ok: true });
    }

    if (path === '/unbind' && request.method === 'POST') {
      const spaceId = request.headers.get('x-wy-space-id') ?? '';
      const memberId = request.headers.get('x-wy-member-id') ?? '';
      const deviceId = request.headers.get('x-wy-device-id') ?? '';

      const retry = this.checkRateLimit(`unbind:${deviceId}`, 10, 60_000);
      if (retry !== null) {
        return errorResponse(429, 'RATE_LIMITED', 'Unbind rate limit exceeded.', retry);
      }

      const body = (await request.json().catch(() => ({}))) as {
        keepCompleteLocalCopy?: boolean;
        reason?: string;
        unbindProof?: string;
        unboundAtMs?: number;
      };

      const existingUnbound = this.getUnboundState();
      if (existingUnbound) {
        const deviceRow = this.sql
          .exec<{ member_id: string; revoked: number }>(
            'SELECT member_id, revoked FROM devices WHERE device_id = ?',
            deviceId,
          )
          .toArray()[0];
        if (!deviceRow || deviceRow.member_id !== memberId) {
          return errorResponse(403, 'FORBIDDEN', 'Only members of this space can query unbind state.');
        }
        if (deviceRow.revoked === 1) {
          return errorResponse(
            403,
            'DEVICE_REVOKED',
            'Device session has been revoked from this couple space.',
          );
        }
        return jsonResponse({
          spaceId,
          unbound: true,
          unboundByMemberId: existingUnbound.unboundByMemberId,
          unboundByDeviceId: existingUnbound.unboundByDeviceId,
          unboundAtMs: existingUnbound.unboundAtMs,
          ...(existingUnbound.unbindProof ? { unbindProof: existingUnbound.unbindProof } : {}),
          serverTimeMs: Date.now(),
        });
      }
      const accessErr = this.checkDeviceAccessError(memberId, deviceId);
      if (accessErr) return accessErr;

      const rawProof =
        typeof body.unbindProof === 'string' ? body.unbindProof.trim().toLowerCase() : '';
      if (rawProof.length > 0 && !SHA256_HEX_RE.test(rawProof)) {
        return errorResponse(
          400,
          'BAD_REQUEST',
          'unbindProof must be a 64-char lowercase hex HMAC-SHA256 digest.',
        );
      }
      const now = Date.now();
      const effectiveUnboundAtMs =
        typeof body.unboundAtMs === 'number' &&
        Number.isSafeInteger(body.unboundAtMs) &&
        body.unboundAtMs > 0
          ? body.unboundAtMs
          : now;
      const graceSeconds = parsePositiveInt(
        this.env.UNBIND_CLEANUP_GRACE_SECONDS,
        DEFAULT_UNBIND_CLEANUP_GRACE_SECONDS,
      );
      const cleanupAtMs = now + graceSeconds * 1000;

      // 查询本空间所有成员（包括发起方与伴侣），持久化待释放列表供即时释放 + alarm 幂等重试
      const allMemberIds = Array.from(
        new Set<string>([
          memberId,
          ...this.sql
            .exec<{ member_id: string }>('SELECT DISTINCT member_id FROM devices')
            .toArray()
            .map((r) => r.member_id),
        ]),
      ).filter((id) => assertValidMemberOrDeviceId(id));

      this.state.storage.transactionSync(() => {
        this.sql.exec("INSERT OR REPLACE INTO meta (key, value) VALUES ('space_id', ?)", spaceId);
        this.sql.exec("INSERT OR REPLACE INTO meta (key, value) VALUES ('unbound', '1')");
        this.sql.exec(
          "INSERT OR REPLACE INTO meta (key, value) VALUES ('unbound_by_member_id', ?)",
          memberId,
        );
        this.sql.exec(
          "INSERT OR REPLACE INTO meta (key, value) VALUES ('unbound_by_device_id', ?)",
          deviceId,
        );
        this.sql.exec(
          "INSERT OR REPLACE INTO meta (key, value) VALUES ('unbound_at_ms', ?)",
          String(effectiveUnboundAtMs),
        );
        if (rawProof.length > 0) {
          this.sql.exec(
            "INSERT OR REPLACE INTO meta (key, value) VALUES ('unbind_proof', ?)",
            rawProof,
          );
        }
        this.sql.exec(
          "INSERT OR REPLACE INTO meta (key, value) VALUES ('pending_binding_releases', ?)",
          JSON.stringify(allMemberIds),
        );
        this.sql.exec(
          "INSERT OR REPLACE INTO meta (key, value) VALUES ('cleanup_at_ms', ?)",
          String(cleanupAtMs),
        );
        this.sql.exec("INSERT OR REPLACE INTO meta (key, value) VALUES ('cleanup_done', '0')");
        // revoked = 2 表示因空间解绑停用（7 天宽限期内可只读拉取最终加密 spaceUnbind OpLog），
        // 保持此前已被单设备吊销的设备为 revoked = 1（持续被 403 DEVICE_REVOKED 硬拦截）。
        this.sql.exec('UPDATE devices SET revoked = 2, updated_at_ms = ? WHERE revoked = 0', now);
      });

      this.broadcastToSpace(
        {
          type: 'space_unbound',
          spaceId,
          unboundByMemberId: memberId,
          unboundByDeviceId: deviceId,
          unboundAtMs: effectiveUnboundAtMs,
          ...(rawProof.length > 0 ? { unbindProof: rawProof } : {}),
          serverTimeMs: now,
        },
        deviceId,
      );
      for (const ws of this.state.getWebSockets()) {
        try {
          ws.close(4410, 'SPACE_UNBOUND');
        } catch {
          // 忽略已关闭连接
        }
      }
      this.wsFrameBuckets.clear();

      // 即时释放双方全局 1v1 排他锁；若任一成员释放失败，保留在 pending_binding_releases 中由 alarm 幂等重试
      await this.retryPendingBindingReleases(spaceId, effectiveUnboundAtMs);

      // 调度 DO Alarm 延迟物理清理 R2 密文对象与 ops 表（以及失败项的全局锁释放重试）
      await this.scheduleNextAlarm();

      return jsonResponse({
        spaceId,
        unbound: true,
        unboundByMemberId: memberId,
        unboundByDeviceId: deviceId,
        unboundAtMs: effectiveUnboundAtMs,
        ...(rawProof.length > 0 ? { unbindProof: rawProof } : {}),
        serverTimeMs: now,
      });
    }

    if (path === '/quota' && request.method === 'GET') {
      const spaceId = request.headers.get('x-wy-space-id') ?? '';
      const memberId = request.headers.get('x-wy-member-id') ?? '';
      const deviceId = request.headers.get('x-wy-device-id') ?? '';
      const unboundResp = this.buildSpaceUnboundResponse(spaceId);
      if (unboundResp) return unboundResp;
      const accessErr = this.checkDeviceAccessError(memberId, deviceId);
      if (accessErr) return accessErr;

      const retry = this.checkRateLimit(`quota:${deviceId}`, 60, 60_000);
      if (retry !== null) {
        return errorResponse(429, 'RATE_LIMITED', 'Quota query rate limit exceeded.', retry);
      }

      // 通过 R2 head 对账到期预留，绝不盲删已实际写入 R2 的对象记账
      await this.reconcileExpiredReservations(spaceId, 16);

      const blobStats = this.sql
        .exec<{ total: number | null; count: number }>(
          'SELECT SUM(size_bytes) AS total, COUNT(*) AS count FROM blobs',
        )
        .toArray()[0];
      const memberStats = this.sql
        .exec<{ member_count: number; device_count: number }>(
          `SELECT COUNT(DISTINCT member_id) AS member_count, COUNT(*) AS device_count
           FROM devices WHERE revoked = 0`,
        )
        .toArray()[0];

      const quotaBytes = parsePositiveInt(this.env.DEFAULT_SPACE_QUOTA_BYTES, 5_368_709_120);
      const usedBytes = blobStats?.total ?? 0;

      return jsonResponse({
        spaceId,
        usedBytes,
        quotaBytes,
        remainingBytes: Math.max(0, quotaBytes - usedBytes),
        blobCount: blobStats?.count ?? 0,
        latestCursor: this.getLatestCursor(),
        memberCount: memberStats?.member_count ?? 0,
        activeDeviceCount: memberStats?.device_count ?? 0,
        onlineWsCount: this.countUniqueOnlineDevices(),
        maxMembers: MAX_MEMBERS_PER_SPACE,
        e2eeZeroKnowledge: true,
        serverTimeMs: Date.now(),
      });
    }

    // 空间业务路由（ops / ws）
    const spaceId = request.headers.get('x-wy-space-id') ?? '';
    const memberId = request.headers.get('x-wy-member-id') ?? '';
    const deviceId = request.headers.get('x-wy-device-id') ?? '';

    if (path.endsWith('/ops') && request.method === 'GET') {
      const unbound = this.getUnboundState();
      if (unbound) {
        // 已过 7 天宽限期并完成物理清理：直接返回 410 SPACE_UNBOUND + unbindProof
        if (this.getMetaValue('cleanup_done') === '1') {
          return this.buildSpaceUnboundResponse(spaceId)!;
        }
        // 宽限期内仅放行解绑时仍为合法成员的设备（解绑前已被单设备吊销的设备仍拦截 403 DEVICE_REVOKED）
        const deviceRow = this.sql
          .exec<{ member_id: string; revoked: number }>(
            'SELECT member_id, revoked FROM devices WHERE device_id = ?',
            deviceId,
          )
          .toArray()[0];
        if (!deviceRow || deviceRow.member_id !== memberId) {
          return errorResponse(403, 'FORBIDDEN', 'Device session is not active.');
        }
        if (deviceRow.revoked === 1) {
          return errorResponse(
            403,
            'DEVICE_REVOKED',
            'Device session has been revoked from this couple space.',
          );
        }
      } else {
        const accessErr = this.checkDeviceAccessError(memberId, deviceId);
        if (accessErr) return accessErr;
      }

      const limitPerMin = parsePositiveInt(this.env.RATE_LIMIT_OPS_PER_MINUTE, 60);
      const retry = this.checkRateLimit(`ops:${deviceId}`, limitPerMin, 60_000);
      if (retry !== null) {
        return errorResponse(429, 'RATE_LIMITED', 'OpLog pull rate limit exceeded.', retry);
      }

      const rawSince = url.searchParams.get('sinceCursor');
      const rawLimit = url.searchParams.get('limit');
      const rawIncludeUnbound = (url.searchParams.get('includeUnboundFinalOps') ?? '')
        .trim()
        .toLowerCase();
      const includeUnboundFinalOps = rawIncludeUnbound === '1' || rawIncludeUnbound === 'true';
      const sinceCursor = rawSince === null ? 0 : parseStrictNonNegativeInt(rawSince);
      const parsedLimit = rawLimit === null ? 100 : parseStrictNonNegativeInt(rawLimit);
      if (sinceCursor === null || parsedLimit === null || parsedLimit < 1 || parsedLimit > 200) {
        return errorResponse(
          400,
          'BAD_REQUEST',
          'sinceCursor must be a non-negative integer and limit must be an integer in 1..200.',
        );
      }

      const latestCursor = this.getLatestCursor();
      // 空间已解绑且客户端已追平至最后一条 OpLog（无未读加密 spaceUnbind OpLog）且未显式请求 includeUnboundFinalOps=1 时，
      // 返回标准 410 SPACE_UNBOUND 并原样附带 unbindProof 供离线验签
      if (unbound && sinceCursor >= latestCursor && !includeUnboundFinalOps) {
        return this.buildSpaceUnboundResponse(spaceId)!;
      }

      const rows = this.sql
        .exec<{ server_cursor: number; received_at_ms: number; envelope_json: string }>(
          `SELECT server_cursor, received_at_ms, envelope_json
           FROM ops
           WHERE server_cursor > ?
           ORDER BY server_cursor ASC
           LIMIT ?`,
          sinceCursor,
          parsedLimit + 1,
        )
        .toArray();

      const hasMore = rows.length > parsedLimit;
      const sliced = hasMore ? rows.slice(0, parsedLimit) : rows;
      const items = sliced.map((row) => ({
        serverCursor: row.server_cursor,
        receivedAtMs: row.received_at_ms,
        envelope: JSON.parse(row.envelope_json) as EncryptedOpEnvelope,
      }));
      const nextCursor =
        sliced.length > 0 ? (sliced[sliced.length - 1]?.server_cursor ?? sinceCursor) : sinceCursor;

      return jsonResponse({
        spaceId,
        sinceCursor,
        nextCursor,
        latestCursor,
        hasMore,
        items,
        ...(unbound
          ? {
              spaceUnbound: true,
              unboundByMemberId: unbound.unboundByMemberId,
              unboundAtMs: unbound.unboundAtMs,
              ...(unbound.unbindProof ? { unbindProof: unbound.unbindProof } : {}),
            }
          : {}),
        serverTimeMs: Date.now(),
      });
    }

    // 其余空间路由（POST /ops、GET /ws）：严格先检查解绑墓碑（410 + unbindProof）与设备激活状态（403 DEVICE_REVOKED / FORBIDDEN）
    const unboundResp = this.buildSpaceUnboundResponse(spaceId);
    if (unboundResp) return unboundResp;
    const accessErr = this.checkDeviceAccessError(memberId, deviceId);
    if (accessErr) return accessErr;

    if (path.endsWith('/ops') && request.method === 'POST') {
      const limitPerMin = parsePositiveInt(this.env.RATE_LIMIT_OPS_PER_MINUTE, 60);
      const retry = this.checkRateLimit(`ops:${deviceId}`, limitPerMin, 60_000);
      if (retry !== null) {
        return errorResponse(429, 'RATE_LIMITED', 'OpLog push rate limit exceeded.', retry);
      }

      const parsed = await readJsonBody(request);
      if (!parsed.ok) return parsed.response;
      const body = parsed.data;
      if (!hasOnlyAllowedKeys(body, ALLOWED_OP_PUSH_KEYS)) {
        return errorResponse(400, 'BAD_REQUEST', 'OpLog push payload contains unsupported fields.');
      }
      if (body.protocolVersion !== 1 || !Array.isArray(body.envelopes)) {
        return errorResponse(400, 'BAD_REQUEST', 'protocolVersion=1 and envelopes[] are required.');
      }
      if (typeof body.deviceId !== 'string' || !assertValidMemberOrDeviceId(body.deviceId)) {
        return errorResponse(400, 'BAD_REQUEST', 'Valid deviceId is required.');
      }
      if (body.deviceId !== deviceId) {
        return errorResponse(403, 'FORBIDDEN', 'Request deviceId does not match authenticated device.');
      }
      if (
        body.clientCursor !== undefined &&
        (typeof body.clientCursor !== 'number' ||
          !Number.isInteger(body.clientCursor) ||
          body.clientCursor < 0)
      ) {
        return errorResponse(400, 'BAD_REQUEST', 'clientCursor must be a non-negative integer.');
      }
      if (body.envelopes.length === 0 || body.envelopes.length > 100) {
        return errorResponse(400, 'BAD_REQUEST', 'envelopes length must be between 1 and 100.');
      }

      const result = this.safeAppendEnvelopes(body.envelopes, memberId, deviceId);
      if (!result.ok) {
        return errorResponse(result.status, result.code, result.message);
      }

      return jsonResponse({
        spaceId,
        acceptedOpIds: result.acceptedOpIds,
        duplicateOpIds: result.duplicateOpIds,
        latestCursor: result.latestCursor,
        serverTimeMs: Date.now(),
      });
    }

    if (path.endsWith('/ws') && request.method === 'GET') {
      const tokenExpMs = parseStrictNonNegativeInt(request.headers.get('x-wy-token-exp-ms'));
      const now = Date.now();
      if (tokenExpMs === null || now >= tokenExpMs) {
        return errorResponse(401, 'TOKEN_EXPIRED', 'WebSocket access token has expired.');
      }

      // 每个 deviceId 仅允许保留 1 条活跃 WS 连接：新连先关闭同设备旧连接（4409 REPLACED）
      this.closeDeviceWebSockets(deviceId, 4409, 'REPLACED');

      // 校验单空间最大活跃 WS 连接数硬上限（10 条）
      let otherActiveSockets = 0;
      for (const existingWs of this.state.getWebSockets()) {
        const existingAttachment = existingWs.deserializeAttachment() as WsAttachment | null;
        if (existingAttachment?.deviceId !== deviceId) {
          otherActiveSockets += 1;
        }
      }
      if (otherActiveSockets >= MAX_WS_CONNECTIONS_PER_SPACE) {
        return errorResponse(
          429,
          'RATE_LIMITED',
          'Maximum active WebSocket connections for this couple space reached.',
          10,
        );
      }

      const pair = new WebSocketPair();
      const [client, server] = [pair[0], pair[1]];

      const attachment: WsAttachment = {
        spaceId,
        memberId,
        deviceId,
        connectedAtMs: now,
        tokenExpiresAtMs: tokenExpMs,
      };
      this.state.acceptWebSocket(server, [`member:${memberId}`, `device:${deviceId}`]);
      server.serializeAttachment(attachment);

      this.broadcastToSpace(
        {
          type: 'presence',
          event: 'connected',
          memberId,
          deviceId,
          onlineDeviceCount: this.countUniqueOnlineDevices(),
          serverTimeMs: now,
        },
        deviceId,
      );

      // 按 RFC 6455 精确拆分匹配子协议，避免子串误判
      const headers = new Headers();
      const requestedProtocols = parseWsSubprotocols(request);
      if (requestedProtocols.includes('withyou.v1')) {
        headers.set('sec-websocket-protocol', 'withyou.v1');
      }

      return new Response(null, {
        status: 101,
        webSocket: client,
        headers,
      });
    }

    return errorResponse(404, 'NOT_FOUND', 'Unsupported space DO route.');
  }

  private appendEnvelopes(
    rawEnvelopes: unknown[],
    authMemberId: string,
    authDeviceId: string,
  ):
    | {
        ok: true;
        acceptedOpIds: string[];
        duplicateOpIds: string[];
        latestCursor: number;
      }
    | { ok: false; status: number; code: string; message: string } {
    const validated: Array<{ envelope: EncryptedOpEnvelope; json: string; byteLength: number }> =
      [];
    for (const raw of rawEnvelopes) {
      const envItem = validateEncryptedEnvelope(raw);
      if (!envItem) {
        return {
          ok: false,
          status: 400,
          code: 'E2EE_PLAINTEXT_REJECTED',
          message: 'Envelope failed strict E2EE schema validation.',
        };
      }
      if (envItem.senderMemberId !== authMemberId || envItem.senderDeviceId !== authDeviceId) {
        return {
          ok: false,
          status: 403,
          code: 'FORBIDDEN',
          message: 'Envelope sender does not match authenticated device.',
        };
      }
      const json = JSON.stringify(envItem);
      validated.push({
        envelope: envItem,
        json,
        byteLength: textEncoder.encode(json).byteLength,
      });
    }

    const now = Date.now();
    const txResult = this.state.storage.transactionSync(
      ():
        | {
            ok: true;
            acceptedOpIds: string[];
            duplicateOpIds: string[];
            broadcastItems: Array<{
              serverCursor: number;
              receivedAtMs: number;
              envelope: EncryptedOpEnvelope;
            }>;
            latestCursor: number;
          }
        | { ok: false; status: number; code: string; message: string } => {
        const stats = this.sql
          .exec<{ cnt: number; total_bytes: number | null }>(
            'SELECT COUNT(*) AS cnt, SUM(LENGTH(CAST(envelope_json AS BLOB))) AS total_bytes FROM ops',
          )
          .toArray()[0];
        let currentRows = stats?.cnt ?? 0;
        let currentBytes = stats?.total_bytes ?? 0;

        const acceptedOpIds: string[] = [];
        const duplicateOpIds: string[] = [];
        const broadcastItems: Array<{
          serverCursor: number;
          receivedAtMs: number;
          envelope: EncryptedOpEnvelope;
        }> = [];
        const batchSeen = new Set<string>();

        for (const item of validated) {
          const { envelope, json, byteLength } = item;
          if (batchSeen.has(envelope.opId)) {
            duplicateOpIds.push(envelope.opId);
            continue;
          }
          batchSeen.add(envelope.opId);

          const exists = this.sql
            .exec<{ server_cursor: number }>(
              'SELECT server_cursor FROM ops WHERE op_id = ?',
              envelope.opId,
            )
            .toArray()[0];
          if (exists) {
            duplicateOpIds.push(envelope.opId);
            continue;
          }

          if (
            currentRows + 1 > MAX_OPS_ROWS_PER_SPACE ||
            currentBytes + byteLength > MAX_OPS_BYTES_PER_SPACE
          ) {
            throw new Error('OPS_QUOTA_EXCEEDED');
          }

          const inserted = this.sql
            .exec<{ server_cursor: number }>(
              `INSERT OR IGNORE INTO ops
                (op_id, hlc, sender_member_id, sender_device_id, received_at_ms, envelope_json)
               VALUES (?, ?, ?, ?, ?, ?)
               RETURNING server_cursor`,
              envelope.opId,
              envelope.hlc,
              envelope.senderMemberId,
              envelope.senderDeviceId,
              now,
              json,
            )
            .toArray()[0];

          if (!inserted) {
            duplicateOpIds.push(envelope.opId);
            continue;
          }

          currentRows += 1;
          currentBytes += byteLength;
          acceptedOpIds.push(envelope.opId);
          broadcastItems.push({
            serverCursor: inserted.server_cursor,
            receivedAtMs: now,
            envelope,
          });
        }

        return {
          ok: true,
          acceptedOpIds,
          duplicateOpIds,
          broadcastItems,
          latestCursor: this.getLatestCursor(),
        };
      },
    );

    if (!txResult.ok) {
      return txResult;
    }

    if (txResult.broadcastItems.length > 0) {
      this.broadcastToSpace(
        {
          type: 'op_broadcast',
          items: txResult.broadcastItems,
          latestCursor: txResult.latestCursor,
          serverTimeMs: now,
        },
        authDeviceId,
      );
    }

    return {
      ok: true,
      acceptedOpIds: txResult.acceptedOpIds,
      duplicateOpIds: txResult.duplicateOpIds,
      latestCursor: txResult.latestCursor,
    };
  }

  private safeAppendEnvelopes(
    rawEnvelopes: unknown[],
    authMemberId: string,
    authDeviceId: string,
  ):
    | {
        ok: true;
        acceptedOpIds: string[];
        duplicateOpIds: string[];
        latestCursor: number;
      }
    | { ok: false; status: number; code: string; message: string } {
    try {
      return this.appendEnvelopes(rawEnvelopes, authMemberId, authDeviceId);
    } catch (err) {
      if (err instanceof Error && err.message === 'OPS_QUOTA_EXCEEDED') {
        return {
          ok: false,
          status: 413,
          code: 'QUOTA_EXCEEDED',
          message: 'Couple space OpLog storage quota exceeded.',
        };
      }
      throw err;
    }
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    this.ensureSchema();
    const attachment = ws.deserializeAttachment() as WsAttachment | null;
    if (!attachment) {
      ws.close(1008, 'Missing session attachment');
      return;
    }

    const now = Date.now();

    // P0-2 入口强复核：空间解绑墓碑、设备激活/未吊销、Access Token 有效期
    const unbound = this.getUnboundState();
    if (unbound) {
      try {
        ws.send(
          JSON.stringify({
            type: 'space_unbound',
            spaceId: attachment.spaceId,
            unboundByMemberId: unbound.unboundByMemberId,
            unboundByDeviceId: unbound.unboundByDeviceId,
            unboundAtMs: unbound.unboundAtMs,
            ...(unbound.unbindProof ? { unbindProof: unbound.unbindProof } : {}),
            serverTimeMs: now,
          }),
        );
      } catch {
        // 忽略发送失败
      }
      ws.close(4410, 'SPACE_UNBOUND');
      return;
    }

    if (!this.isDeviceActive(attachment.memberId, attachment.deviceId)) {
      try {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'DEVICE_REVOKED',
            message: 'Device session is not active or has been revoked.',
          }),
        );
      } catch {
        // 忽略发送失败
      }
      ws.close(4401, 'DEVICE_REVOKED');
      return;
    }

    if (now >= attachment.tokenExpiresAtMs) {
      try {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'TOKEN_EXPIRED',
            message: 'Access token expired; reconnect with a refreshed token.',
          }),
        );
      } catch {
        // 忽略发送失败
      }
      ws.close(4401, 'TOKEN_EXPIRED');
      return;
    }

    const byteLength =
      typeof message === 'string' ? textEncoder.encode(message).byteLength : message.byteLength;
    if (byteLength > MAX_WS_FRAME_BYTES) {
      ws.send(
        JSON.stringify({
          type: 'error',
          code: 'FRAME_TOO_LARGE',
          message: 'WebSocket frame exceeds 256 KiB limit.',
        }),
      );
      return;
    }

    // P1-2 按 deviceId 聚合的帧速率限流（无需每帧调用 serializeAttachment）
    const maxFps = parsePositiveInt(this.env.RATE_LIMIT_WS_FRAMES_PER_SECOND, 30);
    if (!this.checkWsDeviceFrameLimit(attachment.deviceId, maxFps, now)) {
      ws.send(
        JSON.stringify({
          type: 'error',
          code: 'RATE_LIMITED',
          message: 'WebSocket frame rate limit exceeded.',
          retryAfterMs: 1000,
        }),
      );
      return;
    }

    const text = typeof message === 'string' ? message : textDecoder.decode(message);
    let frame: Record<string, unknown>;
    try {
      const parsed: unknown = JSON.parse(text);
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
        throw new Error('Not object');
      }
      frame = parsed as Record<string, unknown>;
    } catch {
      ws.send(
        JSON.stringify({ type: 'error', code: 'BAD_REQUEST', message: 'Invalid JSON frame.' }),
      );
      return;
    }

    const violation = inspectZeroKnowledgeViolation(frame);
    if (violation) {
      ws.send(
        JSON.stringify({
          type: 'error',
          code: violation === 'DEPTH_LIMIT_EXCEEDED' ? 'BAD_REQUEST' : violation,
          message:
            violation === 'DEPTH_LIMIT_EXCEEDED'
              ? 'WebSocket JSON nesting exceeds maximum allowed depth.'
              : 'Plaintext or vault content is strictly rejected on WebSocket.',
        }),
      );
      return;
    }

    const frameType = frame.type;
    if (frameType === 'ping') {
      if (!hasOnlyAllowedKeys(frame, ALLOWED_WS_PING_KEYS)) {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'BAD_REQUEST',
            message: 'Unsupported fields in ping frame.',
          }),
        );
        return;
      }
      ws.send(
        JSON.stringify({
          type: 'pong',
          clientTimeMs: typeof frame.clientTimeMs === 'number' ? frame.clientTimeMs : now,
          serverTimeMs: now,
        }),
      );
      return;
    }

    if (frameType === 'op_push') {
      if (!hasOnlyAllowedKeys(frame, ALLOWED_WS_OP_PUSH_KEYS)) {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'BAD_REQUEST',
            message: 'Unsupported fields in op_push frame.',
          }),
        );
        return;
      }
      // P0-2 对 WS op_push 施加与 REST 一致的按 deviceId OpLog 限流与容量上限
      const limitPerMin = parsePositiveInt(this.env.RATE_LIMIT_OPS_PER_MINUTE, 60);
      const retry = this.checkRateLimit(`ops:${attachment.deviceId}`, limitPerMin, 60_000);
      if (retry !== null) {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'RATE_LIMITED',
            message: 'OpLog push rate limit exceeded.',
            retryAfterMs: retry * 1000,
          }),
        );
        return;
      }

      const envelopes = Array.isArray(frame.envelopes) ? frame.envelopes : [];
      if (envelopes.length === 0 || envelopes.length > 50) {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'BAD_REQUEST',
            message: 'op_push requires 1..50 envelopes.',
          }),
        );
        return;
      }
      if (
        frame.requestId !== undefined &&
        (typeof frame.requestId !== 'string' || frame.requestId.length > 128)
      ) {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'BAD_REQUEST',
            message: 'Invalid requestId.',
          }),
        );
        return;
      }

      const res = this.safeAppendEnvelopes(envelopes, attachment.memberId, attachment.deviceId);
      if (!res.ok) {
        ws.send(JSON.stringify({ type: 'error', code: res.code, message: res.message }));
        return;
      }
      ws.send(
        JSON.stringify({
          type: 'op_ack',
          requestId: typeof frame.requestId === 'string' ? frame.requestId : '',
          acceptedOpIds: res.acceptedOpIds,
          duplicateOpIds: res.duplicateOpIds,
          latestCursor: res.latestCursor,
          serverTimeMs: now,
        }),
      );
      return;
    }

    if (frameType === 'co_view_signal') {
      if (!hasOnlyAllowedKeys(frame, ALLOWED_WS_CO_VIEW_KEYS)) {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'BAD_REQUEST',
            message: 'Unsupported fields in co_view_signal frame.',
          }),
        );
        return;
      }
      if (
        (frame.senderMemberId !== undefined && frame.senderMemberId !== attachment.memberId) ||
        (frame.senderDeviceId !== undefined && frame.senderDeviceId !== attachment.deviceId)
      ) {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'FORBIDDEN',
            message: 'co_view_signal sender does not match authenticated device.',
          }),
        );
        return;
      }

      const signalId = typeof frame.signalId === 'string' ? frame.signalId : '';
      const nonceB64 = typeof frame.nonceB64 === 'string' ? frame.nonceB64 : '';
      const ciphertextB64 = typeof frame.ciphertextB64 === 'string' ? frame.ciphertextB64 : '';
      const authTagB64 = typeof frame.authTagB64 === 'string' ? frame.authTagB64 : '';
      const aadB64 = typeof frame.aadB64 === 'string' ? frame.aadB64 : '';
      const keyVersion =
        typeof frame.keyVersion === 'number' &&
        Number.isInteger(frame.keyVersion) &&
        frame.keyVersion >= 1
          ? frame.keyVersion
          : 1;
      const rawTtlMs = frame.ttlMs;
      if (
        rawTtlMs !== undefined &&
        (typeof rawTtlMs !== 'number' || !Number.isInteger(rawTtlMs) || rawTtlMs < 100 || rawTtlMs > 60_000)
      ) {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'BAD_REQUEST',
            message: 'co_view_signal ttlMs must be an integer in 100..60000.',
          }),
        );
        return;
      }
      const ttlMs = typeof rawTtlMs === 'number' ? rawTtlMs : 2400;
      const rawSentAtMs = frame.sentAtMs;
      if (
        rawSentAtMs !== undefined &&
        (typeof rawSentAtMs !== 'number' || !Number.isSafeInteger(rawSentAtMs) || rawSentAtMs <= 0)
      ) {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'BAD_REQUEST',
            message: 'co_view_signal sentAtMs must be a positive safe integer.',
          }),
        );
        return;
      }
      const sentAtMs = typeof rawSentAtMs === 'number' ? rawSentAtMs : now;

      const nonceBytes = decodeStrictBase64(nonceB64);
      const ciphertextBytes = decodeStrictBase64(ciphertextB64);
      const authTagBytes = decodeStrictBase64(authTagB64);
      const validAad =
        aadB64.length === 0 || (aadB64.length <= 1024 && decodeStrictBase64(aadB64) !== null);

      if (
        !SIGNAL_ID_RE.test(signalId) ||
        containsVaultOrTraversal(signalId) ||
        nonceB64.length < 16 ||
        nonceB64.length > 32 ||
        !nonceBytes ||
        nonceBytes.byteLength !== 12 ||
        ciphertextB64.length < 24 ||
        ciphertextB64.length > MAX_CO_VIEW_CIPHERTEXT_B64 ||
        !ciphertextBytes ||
        ciphertextBytes.byteLength < 16 ||
        authTagB64.length < 20 ||
        authTagB64.length > 128 ||
        !authTagBytes ||
        authTagBytes.byteLength !== 16 ||
        !validAad
      ) {
        ws.send(
          JSON.stringify({
            type: 'error',
            code: 'E2EE_PLAINTEXT_REJECTED',
            message:
              'co_view_signal must carry standard AES-256-GCM 12B nonceB64, ciphertextB64, and 16B authTagB64.',
          }),
        );
        return;
      }

      this.broadcastToSpace(
        {
          type: 'co_view_signal',
          signalId,
          senderMemberId: attachment.memberId,
          senderDeviceId: attachment.deviceId,
          keyVersion,
          nonceB64,
          ciphertextB64,
          authTagB64,
          ...(aadB64.length > 0 ? { aadB64 } : {}),
          ttlMs,
          sentAtMs,
          serverTimeMs: now,
        },
        attachment.deviceId,
      );
      return;
    }

    ws.send(
      JSON.stringify({
        type: 'error',
        code: 'BAD_REQUEST',
        message: 'Unsupported WebSocket frame type.',
      }),
    );
  }

  async webSocketClose(ws: WebSocket): Promise<void> {
    const attachment = ws.deserializeAttachment() as WsAttachment | null;
    if (!attachment) return;
    this.wsFrameBuckets.delete(attachment.deviceId);
    this.broadcastToSpace(
      {
        type: 'presence',
        event: 'disconnected',
        memberId: attachment.memberId,
        deviceId: attachment.deviceId,
        onlineDeviceCount: this.countUniqueOnlineDevices(ws),
        serverTimeMs: Date.now(),
      },
      attachment.deviceId,
    );
  }
}

// ============================================================================
// Durable Object 2：PairingRoomDO（10 分钟强一致火漆配对房间 + 加盐哈希 IP 限流）
// ============================================================================

interface StoredPairingRoom {
  roomCode: string;
  spaceId: string;
  hostMemberId: string;
  hostDeviceId: string;
  hostIdentityPublicKeyB64: string;
  hostHandshakeCiphertextB64: string;
  securityEmblemHash: string;
  expiresAtMs: number;
  joined: boolean;
  failedJoinAttempts: number;
  claimToken?: string;
  guestMemberId?: string;
  guestDeviceId?: string;
  guestIdentityPublicKeyB64?: string;
  guestHandshakeCiphertextB64?: string;
  guestSecurityEmblemHash?: string;
  pairedAtMs?: number;
}

export class PairingRoomDO implements DurableObject {
  private readonly state: DurableObjectState;

  constructor(state: DurableObjectState) {
    this.state = state;
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const path = normalizePath(url.pathname);
    const now = Date.now();

    if (path === '/ip-rate-limit' && request.method === 'POST') {
      // 严守 Input Gate 规则：非 storage I/O（request.json）必须在 storage.get 之前完成
      const body = (await request.json().catch(() => ({}))) as {
        limit?: number;
        windowMs?: number;
      };
      const limit =
        typeof body.limit === 'number' && Number.isInteger(body.limit) && body.limit > 0
          ? body.limit
          : 10;
      const windowMs =
        typeof body.windowMs === 'number' && Number.isInteger(body.windowMs) && body.windowMs > 0
          ? body.windowMs
          : 60_000;

      const bucket = (await this.state.storage.get<{ startMs: number; count: number }>('rl')) ?? {
        startMs: now,
        count: 0,
      };
      if (now - bucket.startMs >= windowMs) {
        await this.state.storage.put('rl', { startMs: now, count: 1 });
        await this.state.storage.setAlarm(now + 120_000);
        return jsonResponse({ ok: true });
      }
      if (bucket.count >= limit) {
        const retry = Math.max(1, Math.ceil((bucket.startMs + windowMs - now) / 1000));
        await this.state.storage.setAlarm(now + 120_000);
        return errorResponse(429, 'RATE_LIMITED', 'Pairing IP rate limit exceeded.', retry);
      }
      await this.state.storage.put('rl', { startMs: bucket.startMs, count: bucket.count + 1 });
      await this.state.storage.setAlarm(now + 120_000);
      return jsonResponse({ ok: true });
    }

    if (path === '/create' && request.method === 'POST') {
      const payload = (await request.json()) as Omit<
        StoredPairingRoom,
        'joined' | 'failedJoinAttempts'
      >;
      const existing = await this.state.storage.get<StoredPairingRoom>('room');
      if (existing && now < existing.expiresAtMs) {
        return errorResponse(409, 'ROOM_CODE_COLLISION', 'Pairing room code collision.');
      }
      const room: StoredPairingRoom = {
        ...payload,
        joined: false,
        failedJoinAttempts: 0,
      };
      await this.state.storage.put('room', room);
      await this.state.storage.setAlarm(room.expiresAtMs);
      return jsonResponse({ ok: true, expiresAtMs: room.expiresAtMs });
    }

    if (path === '/join' && request.method === 'POST') {
      // P0-6：将 request.json() 放在 storage.get 之前，确保 storage.get 到 storage.put 之间零非 storage await
      const body = (await request.json()) as {
        claimToken: string;
        joinMode?: PairingJoinMode;
        memberId: string;
        deviceId: string;
        identityPublicKeyB64: string;
        handshakeCiphertextB64: string;
        securityEmblemHash: string;
      };
      const joinMode: PairingJoinMode = body.joinMode ?? 'partner';

      const room = await this.state.storage.get<StoredPairingRoom>('room');
      if (!room || now >= room.expiresAtMs) {
        await this.state.storage.delete('room');
        return errorResponse(404, 'NOT_FOUND', 'Pairing room not found or expired.');
      }
      if (room.joined) {
        return errorResponse(409, 'ROOM_ALREADY_JOINED', 'Pairing room has already been claimed.');
      }
      if (room.failedJoinAttempts >= MAX_PAIRING_FAILED_JOIN_ATTEMPTS) {
        await this.state.storage.delete('room');
        return errorResponse(
          429,
          'RATE_LIMITED',
          'Pairing room closed due to excessive invalid join attempts.',
          60,
        );
      }

      if (body.deviceId === room.hostDeviceId) {
        room.failedJoinAttempts += 1;
        await this.state.storage.put('room', room);
        return errorResponse(
          409,
          'DEVICE_ALREADY_EXISTS',
          'Pairing join cannot reuse the host deviceId.',
        );
      }
      if (joinMode === 'partner' && body.memberId === room.hostMemberId) {
        room.failedJoinAttempts += 1;
        await this.state.storage.put('room', room);
        return errorResponse(
          409,
          'SELF_PAIRING_FORBIDDEN',
          'Host member cannot join own pairing room as partner.',
        );
      }
      if (joinMode === 'same_member_device' && body.memberId !== room.hostMemberId) {
        room.failedJoinAttempts += 1;
        await this.state.storage.put('room', room);
        return errorResponse(
          403,
          'FORBIDDEN',
          'same_member_device join requires matching host memberId.',
        );
      }

      room.joined = true;
      room.claimToken = body.claimToken;
      room.guestMemberId = body.memberId;
      room.guestDeviceId = body.deviceId;
      room.guestIdentityPublicKeyB64 = body.identityPublicKeyB64;
      room.guestHandshakeCiphertextB64 = body.handshakeCiphertextB64;
      room.guestSecurityEmblemHash = body.securityEmblemHash;
      room.pairedAtMs = now;
      await this.state.storage.put('room', room);
      // 加入成功后仅保留 2 分钟供房主轮询，随后由 alarm 彻底销毁
      await this.state.storage.setAlarm(Math.min(room.expiresAtMs, now + 120_000));

      return jsonResponse({
        roomCode: room.roomCode,
        spaceId: room.spaceId,
        hostMemberId: room.hostMemberId,
        hostDeviceId: room.hostDeviceId,
        hostIdentityPublicKeyB64: room.hostIdentityPublicKeyB64,
        hostHandshakeCiphertextB64: room.hostHandshakeCiphertextB64,
        securityEmblemHash: room.securityEmblemHash,
        pairedAtMs: room.pairedAtMs,
      });
    }

    if (path === '/rollback-join' && request.method === 'POST') {
      const body = (await request.json()) as { claimToken?: string };
      const room = await this.state.storage.get<StoredPairingRoom>('room');
      if (
        !room ||
        !room.joined ||
        !body.claimToken ||
        room.claimToken !== body.claimToken ||
        now >= room.expiresAtMs
      ) {
        return jsonResponse({ ok: true, rolledBack: false });
      }
      room.joined = false;
      room.failedJoinAttempts += 1;
      delete room.claimToken;
      delete room.guestMemberId;
      delete room.guestDeviceId;
      delete room.guestIdentityPublicKeyB64;
      delete room.guestHandshakeCiphertextB64;
      delete room.guestSecurityEmblemHash;
      delete room.pairedAtMs;
      await this.state.storage.put('room', room);
      await this.state.storage.setAlarm(room.expiresAtMs);
      return jsonResponse({ ok: true, rolledBack: true });
    }

    if (path === '/poll' && request.method === 'POST') {
      const room = await this.state.storage.get<StoredPairingRoom>('room');
      if (!room || now >= room.expiresAtMs) {
        await this.state.storage.delete('room');
        return errorResponse(404, 'NOT_FOUND', 'Pairing room not found or expired.');
      }
      const spaceId = request.headers.get('x-wy-space-id') ?? '';
      const memberId = request.headers.get('x-wy-member-id') ?? '';
      if (room.spaceId !== spaceId || room.hostMemberId !== memberId) {
        return errorResponse(403, 'FORBIDDEN', 'Only the room creator can poll this pairing room.');
      }
      return jsonResponse({
        roomCode: room.roomCode,
        spaceId: room.spaceId,
        status: room.joined ? 'joined' : 'waiting',
        expiresAtMs: room.expiresAtMs,
        ...(room.joined
          ? {
              guestMemberId: room.guestMemberId,
              guestDeviceId: room.guestDeviceId,
              guestIdentityPublicKeyB64: room.guestIdentityPublicKeyB64,
              guestHandshakeCiphertextB64: room.guestHandshakeCiphertextB64,
              guestSecurityEmblemHash: room.guestSecurityEmblemHash,
              pairedAtMs: room.pairedAtMs,
            }
          : {}),
      });
    }

    return errorResponse(404, 'NOT_FOUND', 'Unsupported pairing DO route.');
  }

  async alarm(): Promise<void> {
    await this.state.storage.deleteAll();
  }
}

// ============================================================================
// Durable Object 3：MemberBindingRegistryDO（全局成员级 1v1 单偶制排他绑定锁）
// ============================================================================
// 架构说明：
// - 以 `member:<memberId>` 作为本 Durable Object 的分片键，在 wrangler.toml 顶层与 [env.dev] 正式绑定迁移；
// - 全部接口强制校验基于 TOKEN_SIGNING_SECRET 的 HKDF 内部服务签名头与分片一致性，拒绝无鉴权外部直访；
// - 通过 claimToken 临时租约 + /confirm 转正 + alarm 孤儿租约自清理消除并发死锁与误回滚；
// - 强校验 partnerMemberId 不可变性与 existing.memberId === body.memberId；
// - /release 强制校验合法 memberId/spaceId 与 claimToken（回滚路径）或 HKDF 签名 unbindToken（CoupleRoomDO 410 解绑路径）。

interface StoredMemberExclusiveBinding {
  memberId: string;
  activeSpaceId: string;
  partnerMemberId: string;
  claimToken: string;
  confirmed: boolean;
  claimLeaseExpiresAtMs?: number;
  lockedAtMs: number;
  releasedAtMs?: number;
}

export class MemberBindingRegistryDO implements DurableObject {
  private readonly state: DurableObjectState;
  private readonly env: Env;

  constructor(state: DurableObjectState, env: Env) {
    this.state = state;
    this.env = env;
  }

  private isExpiredUnconfirmedLease(
    binding: StoredMemberExclusiveBinding | undefined,
    now: number,
  ): boolean {
    if (!binding) return false;
    return (
      !binding.confirmed &&
      typeof binding.claimLeaseExpiresAtMs === 'number' &&
      binding.claimLeaseExpiresAtMs > 0 &&
      now >= binding.claimLeaseExpiresAtMs
    );
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const path = normalizePath(url.pathname);
    const now = Date.now();

    // 严守内部 HKDF 鉴权红线：拒绝一切无内部签名头的直访请求
    const internalAuth = await verifyInternalDoRequest(request, this.env, path);
    if (!internalAuth.ok) {
      return internalAuth.response;
    }

    if (path === '/status' && request.method === 'GET') {
      const existing = await this.state.storage.get<StoredMemberExclusiveBinding>('binding');
      const binding = this.isExpiredUnconfirmedLease(existing, now) ? undefined : existing;
      return jsonResponse({
        locked: Boolean(binding && binding.activeSpaceId),
        binding: binding ?? null,
      });
    }

    if (path === '/claim' && request.method === 'POST') {
      // 严守 DO Input Gate 规则：先解析请求体与验参，storage.get 与 storage.put 之间零非 storage await
      const body = (await request.json().catch(() => ({}))) as {
        memberId?: string;
        spaceId?: string;
        partnerMemberId?: string;
        claimToken?: string;
        confirm?: boolean;
        leaseTtlMs?: number;
      };
      const memberId = typeof body.memberId === 'string' ? body.memberId : '';
      const spaceId = typeof body.spaceId === 'string' ? body.spaceId : '';
      const partnerMemberId = typeof body.partnerMemberId === 'string' ? body.partnerMemberId : '';
      const claimToken = typeof body.claimToken === 'string' ? body.claimToken : '';
      const confirm = body.confirm === true;
      const leaseTtlMs =
        typeof body.leaseTtlMs === 'number' &&
        Number.isSafeInteger(body.leaseTtlMs) &&
        body.leaseTtlMs >= 5_000 &&
        body.leaseTtlMs <= 300_000
          ? body.leaseTtlMs
          : DEFAULT_MEMBER_CLAIM_LEASE_TTL_MS;

      if (
        !assertValidMemberOrDeviceId(memberId) ||
        assertValidSpaceId(spaceId) !== null ||
        claimToken.length < 16 ||
        claimToken.length > 128
      ) {
        return errorResponse(
          400,
          'BAD_REQUEST',
          'Invalid memberId, spaceId, or claimToken for global binding claim.',
        );
      }
      if (internalAuth.shard !== `member:${memberId}`) {
        return errorResponse(403, 'FORBIDDEN', 'Internal shard does not match target memberId.');
      }
      if (
        partnerMemberId.length > 0 &&
        (!assertValidMemberOrDeviceId(partnerMemberId) || partnerMemberId === memberId)
      ) {
        return errorResponse(400, 'BAD_REQUEST', 'Invalid partnerMemberId for global binding claim.');
      }

      const rawExisting = await this.state.storage.get<StoredMemberExclusiveBinding>('binding');
      const existing = this.isExpiredUnconfirmedLease(rawExisting, now) ? undefined : rawExisting;

      if (existing && existing.activeSpaceId) {
        if (existing.memberId !== memberId) {
          return errorResponse(
            409,
            'SPACE_MISMATCH',
            'Global binding lock belongs to a different memberId.',
          );
        }
        if (existing.activeSpaceId !== spaceId) {
          return errorResponse(
            409,
            'ACCOUNT_ALREADY_PAIRED',
            'This account is already exclusively bound to another couple space. Unbind before pairing with someone else.',
          );
        }
        // 不可变 partnerMemberId 校验：严禁覆盖已绑定的伴侣 ID
        if (
          existing.partnerMemberId &&
          partnerMemberId &&
          existing.partnerMemberId !== partnerMemberId
        ) {
          return errorResponse(
            409,
            'ACCOUNT_ALREADY_PAIRED',
            'Cannot overwrite an immutable partnerMemberId on an active global binding.',
          );
        }
        // 未确认临时租约仅允许持有同一 claimToken 的调用方重入，防并发同 spaceId 互踩
        if (!existing.confirmed && existing.claimToken !== claimToken) {
          return errorResponse(
            409,
            'ACCOUNT_ALREADY_PAIRED',
            'A concurrent pairing claim is already in progress for this member.',
          );
        }

        const nextConfirmed = existing.confirmed || confirm;
        const nextPartner = existing.partnerMemberId || partnerMemberId;
        const next: StoredMemberExclusiveBinding = {
          memberId: existing.memberId,
          activeSpaceId: existing.activeSpaceId,
          partnerMemberId: nextPartner,
          claimToken: existing.claimToken,
          confirmed: nextConfirmed,
          ...(nextConfirmed
            ? {}
            : { claimLeaseExpiresAtMs: existing.claimLeaseExpiresAtMs ?? now + leaseTtlMs }),
          lockedAtMs: existing.lockedAtMs,
        };
        await this.state.storage.put('binding', next);
        return jsonResponse({ ok: true, alreadyLocked: true, binding: next });
      }

      const next: StoredMemberExclusiveBinding = {
        memberId,
        activeSpaceId: spaceId,
        partnerMemberId,
        claimToken,
        confirmed: confirm,
        ...(confirm ? {} : { claimLeaseExpiresAtMs: now + leaseTtlMs }),
        lockedAtMs: now,
      };
      await this.state.storage.put('binding', next);
      if (!confirm && next.claimLeaseExpiresAtMs) {
        await this.state.storage.setAlarm(next.claimLeaseExpiresAtMs);
      }
      return jsonResponse({ ok: true, alreadyLocked: false, binding: next });
    }

    if (path === '/confirm' && request.method === 'POST') {
      const body = (await request.json().catch(() => ({}))) as {
        memberId?: string;
        spaceId?: string;
        claimToken?: string;
        partnerMemberId?: string;
      };
      const memberId = typeof body.memberId === 'string' ? body.memberId : '';
      const spaceId = typeof body.spaceId === 'string' ? body.spaceId : '';
      const claimToken = typeof body.claimToken === 'string' ? body.claimToken : '';
      const partnerMemberId = typeof body.partnerMemberId === 'string' ? body.partnerMemberId : '';

      if (
        !assertValidMemberOrDeviceId(memberId) ||
        assertValidSpaceId(spaceId) !== null ||
        claimToken.length < 16 ||
        claimToken.length > 128
      ) {
        return errorResponse(400, 'BAD_REQUEST', 'Invalid parameters for binding confirmation.');
      }
      if (internalAuth.shard !== `member:${memberId}`) {
        return errorResponse(403, 'FORBIDDEN', 'Internal shard does not match target memberId.');
      }
      if (
        partnerMemberId.length > 0 &&
        (!assertValidMemberOrDeviceId(partnerMemberId) || partnerMemberId === memberId)
      ) {
        return errorResponse(400, 'BAD_REQUEST', 'Invalid partnerMemberId for binding confirmation.');
      }

      const existing = await this.state.storage.get<StoredMemberExclusiveBinding>('binding');
      if (
        !existing ||
        !existing.activeSpaceId ||
        this.isExpiredUnconfirmedLease(existing, now) ||
        existing.memberId !== memberId ||
        existing.activeSpaceId !== spaceId
      ) {
        return errorResponse(
          409,
          'SPACE_MISMATCH',
          'No matching active binding lease found to confirm.',
        );
      }
      if (!existing.confirmed && existing.claimToken !== claimToken) {
        return errorResponse(409, 'SPACE_MISMATCH', 'Binding claimToken mismatch.');
      }
      if (
        existing.partnerMemberId &&
        partnerMemberId &&
        existing.partnerMemberId !== partnerMemberId
      ) {
        return errorResponse(
          409,
          'ACCOUNT_ALREADY_PAIRED',
          'Cannot overwrite an immutable partnerMemberId during confirmation.',
        );
      }

      const confirmedBinding: StoredMemberExclusiveBinding = {
        memberId: existing.memberId,
        activeSpaceId: existing.activeSpaceId,
        partnerMemberId: existing.partnerMemberId || partnerMemberId,
        claimToken: existing.claimToken,
        confirmed: true,
        lockedAtMs: existing.lockedAtMs,
      };
      await this.state.storage.put('binding', confirmedBinding);
      return jsonResponse({ ok: true, binding: confirmedBinding });
    }

    if (path === '/release' && request.method === 'POST') {
      const body = (await request.json().catch(() => ({}))) as {
        memberId?: string;
        spaceId?: string;
        claimToken?: string;
        unbindToken?: string;
        unboundAtMs?: number;
      };
      const memberId = typeof body.memberId === 'string' ? body.memberId : '';
      const spaceId = typeof body.spaceId === 'string' ? body.spaceId : '';
      const claimToken = typeof body.claimToken === 'string' ? body.claimToken : '';
      const unbindToken = typeof body.unbindToken === 'string' ? body.unbindToken : '';
      const unboundAtMs =
        typeof body.unboundAtMs === 'number' &&
        Number.isSafeInteger(body.unboundAtMs) &&
        body.unboundAtMs > 0
          ? body.unboundAtMs
          : 0;

      if (!assertValidMemberOrDeviceId(memberId) || assertValidSpaceId(spaceId) !== null) {
        return errorResponse(
          400,
          'BAD_REQUEST',
          'Invalid memberId or spaceId for global binding release.',
        );
      }
      if (internalAuth.shard !== `member:${memberId}`) {
        return errorResponse(403, 'FORBIDDEN', 'Internal shard does not match target memberId.');
      }

      // 必须在 storage.get 之前完成非 storage 异步加密验签，严格守住 DO Input Gate 串行语义
      let verifiedByUnbindToken = false;
      if (unbindToken.length > 0) {
        if (unboundAtMs <= 0) {
          return errorResponse(400, 'BAD_REQUEST', 'unboundAtMs is required with unbindToken.');
        }
        verifiedByUnbindToken = await verifyUnbindReleaseToken(
          this.env,
          spaceId,
          memberId,
          unboundAtMs,
          unbindToken,
        );
        if (!verifiedByUnbindToken) {
          return errorResponse(403, 'FORBIDDEN', 'Invalid unbind release token.');
        }
      } else if (claimToken.length < 16 || claimToken.length > 128) {
        return errorResponse(
          403,
          'FORBIDDEN',
          'Release requires a valid claimToken or signed unbindToken.',
        );
      }

      const existing = await this.state.storage.get<StoredMemberExclusiveBinding>('binding');
      if (!existing || !existing.activeSpaceId) {
        return jsonResponse({ ok: true, released: false });
      }
      if (existing.memberId !== memberId) {
        return errorResponse(
          409,
          'SPACE_MISMATCH',
          'Cannot release global binding lock using a different memberId.',
        );
      }
      if (existing.activeSpaceId !== spaceId) {
        return errorResponse(
          409,
          'SPACE_MISMATCH',
          'Cannot release global binding lock using a different spaceId.',
        );
      }
      if (!verifiedByUnbindToken && existing.claimToken !== claimToken) {
        return errorResponse(
          409,
          'SPACE_MISMATCH',
          'Cannot release global binding lock with a mismatched claimToken.',
        );
      }

      await this.state.storage.delete('binding');
      return jsonResponse({ ok: true, released: true, releasedAtMs: now });
    }

    return errorResponse(404, 'NOT_FOUND', 'Unsupported MemberBindingRegistryDO route.');
  }

  async alarm(): Promise<void> {
    const existing = await this.state.storage.get<StoredMemberExclusiveBinding>('binding');
    if (this.isExpiredUnconfirmedLease(existing, Date.now())) {
      await this.state.storage.delete('binding');
    }
  }
}
