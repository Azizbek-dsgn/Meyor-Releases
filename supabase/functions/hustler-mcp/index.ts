// Hustler remote MCP: one public URL through which an AI client reaches the apps installed via Hustler on the
// user's computer. Deployed with verify_jwt = false: the function checks the caller's Supabase OAuth token itself
// (GET /auth/v1/user) and calls the hustler_relay_* RPCs with that same token (never the service-role key).
//   GET  /hustler-mcp/.well-known/oauth-protected-resource   OAuth protected resource metadata
//   POST /hustler-mcp                                        MCP JSON-RPC (single or batch), JSON responses
// No dependencies. Tokens, emails and request/response bodies are never logged.
import {
  apiKey,
  bearerToken,
  handleRequestText,
  protectedResourceMetadata,
  type RelayDeps,
  RelayError,
  relayErrorCode,
  type RelayResult,
  type RelayState,
  route,
  wwwAuthenticate,
} from './logic.ts';

const PROJECT_URL = 'https://jqlqsejoblnzxbnwpvvr.supabase.co';
// Same publishable key Hustler ships (src/supabase-auth.cjs).
const HUSTLER_PUBLISHABLE_KEY = 'sb_publishable_pq37FeIF6hrDR4RYizeTtw_luRhsmPI';
const SUPABASE_URL = (Deno.env.get('SUPABASE_URL') || PROJECT_URL).replace(/\/+$/, '');
const API_KEY = apiKey({
  publishableKeys: Deno.env.get('SUPABASE_PUBLISHABLE_KEYS'),
  anonKey: Deno.env.get('SUPABASE_ANON_KEY'),
}, HUSTLER_PUBLISHABLE_KEY);
const MAX_BODY = 2 * 1024 * 1024; // the relay itself caps requests at 1 MB

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, DELETE, OPTIONS',
  'Access-Control-Allow-Headers':
    'authorization, content-type, accept, apikey, x-client-info, mcp-protocol-version, mcp-session-id, last-event-id',
  'Access-Control-Expose-Headers': 'WWW-Authenticate, Mcp-Session-Id, Mcp-Protocol-Version',
  'Access-Control-Max-Age': '86400',
};

const json = (status: number, body: unknown, extra: Record<string, string> = {}) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json; charset=utf-8', ...CORS, ...extra },
  });

const unauthorized = () =>
  json(401, { error: 'invalid_token', error_description: 'Sign in to Hustler to use this server.' }, {
    'WWW-Authenticate': wwwAuthenticate(SUPABASE_URL),
  });

/** 'ok' | 'invalid' (Supabase rejected the token) | 'unavailable' (could not ask). */
async function checkToken(token: string): Promise<'ok' | 'invalid' | 'unavailable'> {
  try {
    const res = await fetch(SUPABASE_URL + '/auth/v1/user', {
      headers: { apikey: API_KEY, Authorization: 'Bearer ' + token },
    });
    await res.body?.cancel();
    if (res.ok) return 'ok';
    if (res.status === 401 || res.status === 403) return 'invalid';
    return 'unavailable';
  } catch {
    return 'unavailable';
  }
}

async function rpc(token: string, fn: string, args: Record<string, unknown>): Promise<unknown> {
  const res = await fetch(SUPABASE_URL + '/rest/v1/rpc/' + fn, {
    method: 'POST',
    headers: {
      apikey: API_KEY,
      Authorization: 'Bearer ' + token,
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
    body: JSON.stringify(args),
  });
  const text = await res.text();
  let data: unknown = null;
  try {
    data = text ? JSON.parse(text) : null;
  } catch { /* non-JSON error page */ }
  if (!res.ok) throw new RelayError(relayErrorCode(data) ?? 'HTTP_' + res.status);
  return data;
}

const firstRow = <T>(data: unknown): T | null => (Array.isArray(data) ? (data[0] ?? null) : (data ?? null)) as T | null;

function relayDeps(token: string): RelayDeps {
  return {
    state: async () => {
      const row = firstRow<RelayState>(await rpc(token, 'hustler_relay_state', {}));
      return row ?? { online: false, device_name: null, tools: null, denied: [] };
    },
    submit: async (request) => Number(await rpc(token, 'hustler_relay_submit', { p_request: request })),
    result: async (id) => {
      const row = firstRow<RelayResult>(await rpc(token, 'hustler_relay_result', { p_id: id }));
      if (!row) throw new RelayError('NOT_FOUND');
      return row;
    },
    sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
    now: () => Date.now(),
  };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  const where = route(new URL(req.url).pathname);

  if (where === 'metadata') {
    if (req.method !== 'GET') return json(405, { error: 'method' }, { Allow: 'GET, OPTIONS' });
    return json(200, protectedResourceMetadata(SUPABASE_URL), { 'Cache-Control': 'public, max-age=3600' });
  }
  if (where !== 'mcp') return json(404, { error: 'not found' });

  const token = bearerToken(req.headers.get('Authorization'));
  if (!token) return unauthorized();
  const auth = await checkToken(token);
  if (auth === 'invalid') return unauthorized();
  if (auth === 'unavailable') return json(503, { error: 'auth unavailable' }, { 'Retry-After': '5' });

  // Stateless JSON-only server: no SSE stream to open (GET) and no session to end (DELETE).
  if (req.method !== 'POST') return json(405, { error: 'method' }, { Allow: 'POST, OPTIONS' });

  const length = Number(req.headers.get('Content-Length') || '0');
  if (length > MAX_BODY) return json(413, { error: 'too large' });
  const text = await req.text();
  if (text.length > MAX_BODY) return json(413, { error: 'too large' });

  const out = await handleRequestText(text, relayDeps(token));
  if (out.body === null) return new Response(null, { status: out.status, headers: CORS });
  return json(out.status, out.body);
});
