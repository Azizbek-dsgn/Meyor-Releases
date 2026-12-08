// Pure MCP logic for the hustler-mcp Edge Function: no imports, no I/O. index.ts injects the relay RPCs
// (called with the caller's own token), a sleep and a clock, so the tests can run on a virtual clock.
// MCP over Streamable HTTP with plain JSON responses (no SSE, stateless: no session id).

export const PROTOCOL_VERSIONS = ['2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05'];
export const SERVER_INFO = { name: 'hustler', version: '1.0.0' };
export const POLL_MS = 300;
// A tool call may run long on the user's computer; the database expires a call after 150 s.
export const WAIT_MS = 125_000;
// tools/list must stay snappy: if Hustler looks online but does not answer quickly, use the cached catalog.
export const LIST_WAIT_MS = 20_000;
const MAX_RESULT_FAILURES = 5;
// Every batch element can cost several relay RPCs, so a batch is capped.
export const MAX_BATCH = 20;

export const STATUS_TOOL = 'hustler_status';

export const INSTRUCTIONS =
  "The tools on this server come from the apps installed through Hustler on the user's computer. " +
  'Hustler must be running on that computer with "Bulut orqali ulanish" (cloud connection) turned on. ' +
  `Call ${STATUS_TOOL} to check whether the computer is connected.`;

export const TEXT = {
  offline:
    'Kompyuteringizdagi Hustler o‘chiq yoki “Bulut orqali ulanish” yoqilmagan. Hustler’ni oching va AI yordamchi bo‘limida yoqing.',
  forbidden: 'Bu asbob internet orqali ishlamaydi.',
  rateLimited: 'Juda ko‘p so‘rov: bir daqiqadan keyin urinib ko‘ring.',
  // The call may still finish on the computer after this answer: the AI must not simply repeat it.
  timeout: 'Hustler 2 daqiqa ichida javob bermadi, lekin amal kompyuterda hali bajarilayotgan bo‘lishi mumkin. ' +
    `Uni shunchaki qayta yubormang: avval ${STATUS_TOOL} bilan tekshiring yoki foydalanuvchidan so‘rang.`,
  tooLarge: 'So‘rov juda katta: 1 MB dan oshmasligi kerak.',
};

const STATUS_TOOL_DEF = {
  name: STATUS_TOOL,
  title: 'Hustler status',
  description: "Shows whether Hustler on the user's computer is connected right now (online) and the computer name. " +
    'Use it when other tools are missing or report that Hustler is off.',
  inputSchema: { type: 'object', properties: {}, additionalProperties: false },
  annotations: { readOnlyHint: true, openWorldHint: false },
};

// ---------------------------------------------------------------- deps

/** Error code raised by a relay RPC (the Postgres exception message, e.g. OFFLINE). */
export class RelayError extends Error {
  constructor(public code: string) {
    super(code);
    this.name = 'RelayError';
  }
}

export interface RelayState {
  online: boolean;
  device_name: string | null;
  tools: unknown;
  denied: string[] | null;
}

export interface RelayResult {
  status: string;
  response: unknown;
}

export interface RelayDeps {
  state(): Promise<RelayState>;
  /** Queues a full JSON-RPC request for the user's Hustler; returns the call id. Throws RelayError. */
  submit(request: Record<string, unknown>): Promise<number>;
  result(id: number): Promise<RelayResult>;
  sleep(ms: number): Promise<void>;
  now(): number;
}

// ---------------------------------------------------------------- JSON-RPC

type Id = string | number | null;
type Json = Record<string, unknown>;
export interface HttpAnswer {
  status: number;
  body: unknown | null;
}

const isObj = (v: unknown): v is Json => typeof v === 'object' && v !== null && !Array.isArray(v);
const ok = (id: Id, result: unknown) => ({ jsonrpc: '2.0', id, result });
const fail = (id: Id, code: number, message: string, data?: unknown) => ({
  jsonrpc: '2.0',
  id,
  error: data === undefined ? { code, message } : { code, message, data },
});
const textResult = (text: string, isError = false) =>
  isError ? { content: [{ type: 'text', text }], isError: true } : { content: [{ type: 'text', text }] };

/** Handles one HTTP POST body (single message or batch). 202 + empty body when nothing needs an answer. */
export async function handleRequestText(text: string, deps: RelayDeps): Promise<HttpAnswer> {
  let msg: unknown;
  try {
    msg = JSON.parse(text);
  } catch {
    return { status: 400, body: fail(null, -32700, 'Parse error') };
  }
  if (Array.isArray(msg)) {
    if (msg.length === 0) return { status: 400, body: fail(null, -32600, 'Invalid Request') };
    if (msg.length > MAX_BATCH) return { status: 400, body: fail(null, -32600, 'Batch too large') };
    const shared = withSharedState(deps);
    const answers = (await Promise.all(msg.map((m) => handleMessage(m, shared)))).filter((a) => a !== null);
    return answers.length ? { status: 200, body: answers } : { status: 202, body: null };
  }
  const answer = await handleMessage(msg, withSharedState(deps));
  return answer === null ? { status: 202, body: null } : { status: 200, body: answer };
}

/** The relay state is read at most once per HTTP request and shared by all its messages. */
function withSharedState(deps: RelayDeps): RelayDeps {
  let state: Promise<RelayState> | null = null;
  return { ...deps, state: () => (state ??= deps.state()) };
}

/** One JSON-RPC message → its response, or null for notifications and client responses. */
export async function handleMessage(msg: unknown, deps: RelayDeps): Promise<unknown | null> {
  if (!isObj(msg) || msg.jsonrpc !== '2.0') return fail(null, -32600, 'Invalid Request');
  const hasId = 'id' in msg;
  const id = msg.id;
  if (hasId && id !== null && typeof id !== 'string' && typeof id !== 'number') {
    return fail(null, -32600, 'Invalid Request');
  }
  if (typeof msg.method !== 'string') {
    // A response from the client (to a server request we never send): accept and ignore.
    if (hasId && ('result' in msg || 'error' in msg)) return null;
    return fail((id ?? null) as Id, -32600, 'Invalid Request');
  }
  if (!hasId) return null; // notification (notifications/initialized, notifications/cancelled, ...)
  const rid = id as Id;
  const params = isObj(msg.params) ? msg.params : {};
  try {
    switch (msg.method) {
      case 'initialize':
        return ok(rid, initialize(params));
      case 'ping':
        return ok(rid, {});
      case 'tools/list':
        return ok(rid, { tools: await listTools(rid, deps) });
      case 'tools/call':
        return await callTool(rid, params, deps);
      default:
        return fail(rid, -32601, 'Method not found');
    }
  } catch {
    // No details: errors may carry request fragments.
    return fail(rid, -32603, 'Internal error');
  }
}

function initialize(params: Json) {
  const asked = params.protocolVersion;
  const protocolVersion = typeof asked === 'string' && PROTOCOL_VERSIONS.includes(asked) ? asked : PROTOCOL_VERSIONS[0];
  return {
    protocolVersion,
    capabilities: { tools: { listChanged: false } },
    serverInfo: SERVER_INFO,
    instructions: INSTRUCTIONS,
  };
}

// ---------------------------------------------------------------- tools

/** Relayed or cached catalog minus denied names and `remote: false` tools; `remote` stripped. */
export function remoteTools(list: unknown, denied: string[] | null): Json[] {
  if (!Array.isArray(list)) return [];
  const deny = new Set(denied ?? []);
  deny.add(STATUS_TOOL);
  const seen = new Set<string>();
  const out: Json[] = [];
  for (const t of list) {
    if (!isObj(t) || typeof t.name !== 'string' || !t.name) continue;
    if (deny.has(t.name) || seen.has(t.name) || t.remote === false) continue;
    seen.add(t.name);
    const { remote: _remote, ...rest } = t;
    out.push(rest);
  }
  return out;
}

async function listTools(id: Id, deps: RelayDeps): Promise<Json[]> {
  const state = await deps.state();
  let tools: unknown = state.tools;
  if (state.online) {
    const reply = await relay({ jsonrpc: '2.0', id, method: 'tools/list', params: {} }, deps, LIST_WAIT_MS);
    if (
      reply.kind === 'done' && isObj(reply.response) && isObj(reply.response.result) &&
      Array.isArray(reply.response.result.tools)
    ) {
      tools = reply.response.result.tools;
    }
  }
  return [STATUS_TOOL_DEF, ...remoteTools(tools, state.denied)];
}

async function callTool(id: Id, params: Json, deps: RelayDeps): Promise<unknown> {
  const name = params.name;
  if (typeof name !== 'string' || !name) return fail(id, -32602, 'Invalid params: tool name is required');
  if (name === STATUS_TOOL) {
    const s = await deps.state();
    return ok(id, textResult(JSON.stringify({ online: !!s.online, device_name: s.device_name ?? null })));
  }
  const reply = await relay({ jsonrpc: '2.0', id, method: 'tools/call', params }, deps, WAIT_MS);
  switch (reply.kind) {
    case 'refused':
      return ok(id, textResult(reply.text, true));
    case 'timeout':
      return ok(id, textResult(TEXT.timeout, true));
  }
  const r = reply.response;
  if (isObj(r) && isObj(r.error) && typeof r.error.code === 'number') {
    const e = r.error;
    return fail(id, e.code as number, typeof e.message === 'string' ? e.message : 'Error', e.data);
  }
  if (isObj(r) && 'result' in r) return ok(id, r.result);
  return fail(id, -32603, 'Internal error');
}

// ---------------------------------------------------------------- relay

type Reply =
  | { kind: 'done'; response: unknown }
  | { kind: 'refused'; code: string; text: string }
  | { kind: 'timeout' };

const REFUSAL_TEXT: Record<string, string> = {
  OFFLINE: TEXT.offline,
  FORBIDDEN_TOOL: TEXT.forbidden,
  RATE_LIMITED: TEXT.rateLimited,
  TOO_LARGE: TEXT.tooLarge,
};

/** Submits a request to the user's Hustler and polls for its answer until `limit` ms have passed. */
async function relay(request: Json, deps: RelayDeps, limit: number): Promise<Reply> {
  let callId: number;
  try {
    callId = await deps.submit(request);
  } catch (e) {
    if (e instanceof RelayError && REFUSAL_TEXT[e.code]) {
      return { kind: 'refused', code: e.code, text: REFUSAL_TEXT[e.code] };
    }
    throw e;
  }
  const start = deps.now();
  let failures = 0;
  for (;;) {
    await deps.sleep(POLL_MS);
    try {
      const r = await deps.result(callId);
      failures = 0;
      if (r?.status === 'done') return { kind: 'done', response: r.response };
      if (r?.status === 'expired') return { kind: 'timeout' };
    } catch (e) {
      // A transient network error is retried; a missing row or repeated failures end the wait.
      if (e instanceof RelayError && e.code === 'NOT_FOUND') return { kind: 'timeout' };
      if (++failures >= MAX_RESULT_FAILURES) return { kind: 'timeout' };
    }
    if (deps.now() - start >= limit) return { kind: 'timeout' };
  }
}

// ---------------------------------------------------------------- HTTP helpers (pure)

const trimSlash = (s: string) => s.replace(/\/+$/, '');

/** Public URL of this function, e.g. https://<ref>.supabase.co/functions/v1/hustler-mcp. */
export function resourceUrl(supabaseUrl: string): string {
  return trimSlash(supabaseUrl) + '/functions/v1/hustler-mcp';
}

export function protectedResourceMetadata(supabaseUrl: string) {
  return {
    resource: resourceUrl(supabaseUrl),
    authorization_servers: [trimSlash(supabaseUrl) + '/auth/v1'],
    bearer_methods_supported: ['header'],
  };
}

export function wwwAuthenticate(supabaseUrl: string): string {
  return `Bearer resource_metadata="${resourceUrl(supabaseUrl)}/.well-known/oauth-protected-resource"`;
}

const WELL_KNOWN = '/.well-known/oauth-protected-resource';

/**
 * Maps the request path to what it asks for. Supabase strips /functions/v1, so the path normally starts with
 * /hustler-mcp; the full form is accepted too.
 */
export function route(pathname: string): 'mcp' | 'metadata' | null {
  let p = pathname || '/';
  if (p.startsWith('/functions/v1/')) p = p.slice('/functions/v1'.length);
  if (p === '/hustler-mcp' || p.startsWith('/hustler-mcp/')) p = p.slice('/hustler-mcp'.length);
  p = trimSlash(p);
  if (p === '') return 'mcp';
  if (p === WELL_KNOWN || p === WELL_KNOWN + '/functions/v1/hustler-mcp') return 'metadata';
  return null;
}

/**
 * The `apikey` sent to Supabase Auth and PostgREST. A publishable key comes first (legacy JWT keys may be disabled on
 * the project, and then Auth rejects every caller): `SUPABASE_PUBLISHABLE_KEYS` from the Edge runtime (a JSON object
 * of name → key, a JSON array, or a plain key), else the shipped constant. The legacy anon key is the last resort.
 */
export function apiKey(env: { publishableKeys?: string; anonKey?: string }, fallbackPublishable: string): string {
  return publishableFromEnv(env.publishableKeys) || fallbackPublishable || env.anonKey || '';
}

function publishableFromEnv(raw: string | undefined): string | null {
  if (!raw || !raw.trim()) return null;
  const isKey = (v: unknown): v is string => typeof v === 'string' && v.startsWith('sb_publishable_');
  if (isKey(raw.trim())) return raw.trim();
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return null;
  }
  if (isKey(parsed)) return parsed;
  if (Array.isArray(parsed)) return parsed.find(isKey) ?? null;
  if (isObj(parsed)) return isKey(parsed.default) ? parsed.default : Object.values(parsed).find(isKey) ?? null;
  return null;
}

export function bearerToken(header: string | null | undefined): string | null {
  if (!header) return null;
  const m = /^Bearer\s+(\S+)\s*$/i.exec(header.trim());
  return m ? m[1] : null;
}

const RELAY_CODES = new Set([
  'AUTH_REQUIRED',
  'APP_ONLY',
  'OFFLINE',
  'FORBIDDEN_TOOL',
  'RATE_LIMITED',
  'TOO_LARGE',
  'INVALID',
  'NOT_FOUND',
]);

/** The relay error code in a PostgREST error body (`{ code, message, ... }`), or null. */
export function relayErrorCode(body: unknown): string | null {
  if (!isObj(body) || typeof body.message !== 'string') return null;
  return RELAY_CODES.has(body.message) ? body.message : null;
}
