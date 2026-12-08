// Deno unit tests for the pure MCP logic (fake deps, virtual clock). Run:
//   deno test supabase/functions/hustler-mcp/logic.test.ts
import { assert, assertEquals } from 'jsr:@std/assert@1.0.13';
import {
  apiKey,
  bearerToken,
  handleRequestText,
  LIST_WAIT_MS,
  MAX_BATCH,
  POLL_MS,
  protectedResourceMetadata,
  PROTOCOL_VERSIONS,
  type RelayDeps,
  RelayError,
  relayErrorCode,
  type RelayState,
  resourceUrl,
  route,
  STATUS_TOOL,
  TEXT,
  WAIT_MS,
  wwwAuthenticate,
} from './logic.ts';

const SUPA = 'https://jqlqsejoblnzxbnwpvvr.supabase.co';
const FN = SUPA + '/functions/v1/hustler-mcp';

type Answer = { status: string; response: unknown };

// Fake relay: `reply(request)` decides what Hustler eventually writes back (null = never answers).
function fake(opts: {
  state?: Partial<RelayState>;
  submitError?: string;
  reply?: (req: Record<string, unknown>) => unknown | null;
  doneAfterPolls?: number;
  expireAfterPolls?: number;
}) {
  let clock = 0;
  const submitted: Record<string, unknown>[] = [];
  const polls: number[] = [];
  const sleeps: number[] = [];
  const deps: RelayDeps = {
    state: () =>
      Promise.resolve({ online: false, device_name: null, tools: null, denied: [], ...opts.state } as RelayState),
    submit: (req) => {
      if (opts.submitError) return Promise.reject(new RelayError(opts.submitError));
      submitted.push(req);
      return Promise.resolve(submitted.length);
    },
    result: (id): Promise<Answer> => {
      polls.push(id);
      const n = polls.filter((x) => x === id).length;
      if (opts.expireAfterPolls && n >= opts.expireAfterPolls) {
        return Promise.resolve({ status: 'expired', response: null });
      }
      const reply = opts.reply ? opts.reply(submitted[id - 1]) : null;
      if (reply != null && n >= (opts.doneAfterPolls ?? 1)) return Promise.resolve({ status: 'done', response: reply });
      return Promise.resolve({ status: 'pending', response: null });
    },
    sleep: (ms) => {
      sleeps.push(ms);
      clock += ms;
      return Promise.resolve();
    },
    now: () => clock,
  };
  return { deps, submitted, polls, sleeps, clock: () => clock };
}

const call = async (deps: RelayDeps, msg: unknown) => {
  const out = await handleRequestText(JSON.stringify(msg), deps);
  return out;
};
const rpc = (id: unknown, method: string, params?: unknown) => ({
  jsonrpc: '2.0',
  id,
  method,
  ...(params === undefined ? {} : { params }),
});
// deno-lint-ignore no-explicit-any
const body = (out: { body: unknown }) => out.body as any;

const toolA = { name: 'app_a', description: 'A', inputSchema: { type: 'object' } };
const toolB = { name: 'app_b', description: 'B', inputSchema: { type: 'object' }, remote: true };
const toolLocal = { name: 'app_local', description: 'L', inputSchema: { type: 'object' }, remote: false };
const toolDenied = { name: 'swible_run_extendscript', description: 'X', inputSchema: { type: 'object' } };

Deno.test('initialize: echoes a known protocol version, server info, tools capability, instructions', async () => {
  const { deps } = fake({});
  const out = await call(
    deps,
    rpc(1, 'initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'c', version: '1' } }),
  );
  assertEquals(out.status, 200);
  const b = body(out);
  assertEquals(b.jsonrpc, '2.0');
  assertEquals(b.id, 1);
  assertEquals(b.result.protocolVersion, '2025-06-18');
  assertEquals(b.result.serverInfo, { name: 'hustler', version: '1.0.0' });
  assertEquals(b.result.capabilities, { tools: { listChanged: false } });
  assert(typeof b.result.instructions === 'string');
  assert(b.result.instructions.includes('Bulut orqali ulanish'));
  assert(b.result.instructions.includes('hustler_status'));
});

Deno.test('initialize: unknown protocol version falls back to the first supported one', async () => {
  const { deps } = fake({});
  const b = body(await call(deps, rpc('x', 'initialize', { protocolVersion: '1999-01-01' })));
  assertEquals(b.id, 'x');
  assertEquals(b.result.protocolVersion, PROTOCOL_VERSIONS[0]);
  assertEquals(PROTOCOL_VERSIONS, ['2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05']);
});

Deno.test('ping answers an empty result', async () => {
  const { deps } = fake({});
  assertEquals(body(await call(deps, rpc(3, 'ping'))), { jsonrpc: '2.0', id: 3, result: {} });
});

Deno.test('tools/list online: relayed catalog, hustler_status first, denied and remote:false removed, remote stripped', async () => {
  const f = fake({
    state: {
      online: true,
      device_name: 'PC',
      tools: [{ name: 'stale', inputSchema: { type: 'object' } }],
      denied: ['swible_run_extendscript'],
    },
    reply: (req) => ({ jsonrpc: '2.0', id: req.id, result: { tools: [toolA, toolB, toolLocal, toolDenied] } }),
    doneAfterPolls: 2,
  });
  const out = await call(f.deps, rpc(7, 'tools/list'));
  const b = body(out);
  assertEquals(b.id, 7);
  const names = b.result.tools.map((t: { name: string }) => t.name);
  assertEquals(names, ['hustler_status', 'app_a', 'app_b']);
  assertEquals(b.result.tools[2], { name: 'app_b', description: 'B', inputSchema: { type: 'object' } });
  assertEquals(f.submitted.length, 1);
  assertEquals(f.submitted[0].method, 'tools/list');
  assertEquals(f.submitted[0].jsonrpc, '2.0');
  assert('id' in f.submitted[0]);
  assert(f.sleeps.every((ms) => ms === POLL_MS));
});

Deno.test('tools/list offline: cached catalog, filtered, nothing submitted', async () => {
  const f = fake({
    state: { online: false, tools: [toolA, toolLocal, toolDenied, toolB], denied: ['swible_run_extendscript'] },
  });
  const b = body(await call(f.deps, rpc(8, 'tools/list')));
  assertEquals(b.result.tools.map((t: { name: string }) => t.name), ['hustler_status', 'app_a', 'app_b']);
  assert(!('remote' in b.result.tools[2]));
  assertEquals(f.submitted.length, 0);
});

Deno.test('tools/list offline with no cache: only hustler_status', async () => {
  const f = fake({ state: { online: false, tools: null, denied: [] } });
  const b = body(await call(f.deps, rpc(9, 'tools/list')));
  assertEquals(b.result.tools.length, 1);
  assertEquals(b.result.tools[0].name, 'hustler_status');
  assertEquals(b.result.tools[0].inputSchema.type, 'object');
});

Deno.test('tools/list online but Hustler silent: falls back to the cache after the list wait', async () => {
  const f = fake({ state: { online: true, tools: [toolA], denied: [] }, reply: () => null });
  const b = body(await call(f.deps, rpc(10, 'tools/list')));
  assertEquals(b.result.tools.map((t: { name: string }) => t.name), ['hustler_status', 'app_a']);
  assert(f.clock() >= LIST_WAIT_MS && f.clock() < LIST_WAIT_MS + 2 * POLL_MS);
});

Deno.test('tools/list online but submit races to OFFLINE: falls back to the cache', async () => {
  const f = fake({ state: { online: true, tools: [toolA], denied: [] }, submitError: 'OFFLINE' });
  const b = body(await call(f.deps, rpc(11, 'tools/list')));
  assertEquals(b.result.tools.map((t: { name: string }) => t.name), ['hustler_status', 'app_a']);
});

Deno.test('tools/list: a relayed hustler_status duplicate and malformed entries are dropped', async () => {
  const f = fake({
    state: { online: true, denied: [] },
    reply: (req) => ({
      jsonrpc: '2.0',
      id: req.id,
      result: { tools: [{ name: 'hustler_status' }, 'junk', { noname: 1 }, toolA] },
    }),
  });
  const b = body(await call(f.deps, rpc(12, 'tools/list')));
  assertEquals(b.result.tools.map((t: { name: string }) => t.name), ['hustler_status', 'app_a']);
});

Deno.test('tools/call hustler_status: answered locally from state', async () => {
  const f = fake({ state: { online: true, device_name: 'Ofis PC', tools: [toolA], denied: [] } });
  const b = body(await call(f.deps, rpc(20, 'tools/call', { name: 'hustler_status', arguments: {} })));
  assertEquals(b.id, 20);
  assertEquals(b.result.content[0].type, 'text');
  assertEquals(JSON.parse(b.result.content[0].text), { online: true, device_name: 'Ofis PC' });
  assert(!b.result.isError);
  assertEquals(f.submitted.length, 0);
});

Deno.test('tools/call ok: relayed request, result returned under the caller id', async () => {
  const f = fake({
    state: { online: true },
    reply: (req) => ({ jsonrpc: '2.0', id: req.id, result: { content: [{ type: 'text', text: 'done!' }] } }),
    doneAfterPolls: 3,
  });
  const params = { name: 'app_a', arguments: { q: 1 } };
  const b = body(await call(f.deps, rpc('abc', 'tools/call', params)));
  assertEquals(b, { jsonrpc: '2.0', id: 'abc', result: { content: [{ type: 'text', text: 'done!' }] } });
  assertEquals(f.submitted[0].method, 'tools/call');
  assertEquals(f.submitted[0].params, params);
  assertEquals(f.submitted[0].jsonrpc, '2.0');
});

Deno.test('tools/call: a relayed JSON-RPC error is passed through under the caller id', async () => {
  const f = fake({
    state: { online: true },
    reply: (req) => ({ jsonrpc: '2.0', id: 'other', error: { code: -32602, message: 'Unknown tool' }, _req: req.id }),
  });
  const b = body(await call(f.deps, rpc(21, 'tools/call', { name: 'nope' })));
  assertEquals(b, { jsonrpc: '2.0', id: 21, error: { code: -32602, message: 'Unknown tool' } });
});

for (
  const [code, text] of [
    ['OFFLINE', TEXT.offline],
    ['FORBIDDEN_TOOL', TEXT.forbidden],
    ['RATE_LIMITED', TEXT.rateLimited],
  ] as const
) {
  Deno.test(`tools/call ${code}: isError tool result with the Uzbek text`, async () => {
    const f = fake({ state: { online: true }, submitError: code });
    const out = await call(f.deps, rpc(30, 'tools/call', { name: 'app_a', arguments: {} }));
    assertEquals(out.status, 200);
    assertEquals(body(out), { jsonrpc: '2.0', id: 30, result: { content: [{ type: 'text', text }], isError: true } });
    assertEquals(f.polls.length, 0);
  });
}

Deno.test('Uzbek texts are exact', () => {
  assertEquals(
    TEXT.offline,
    'Kompyuteringizdagi Hustler o‘chiq yoki “Bulut orqali ulanish” yoqilmagan. Hustler’ni oching va AI yordamchi bo‘limida yoqing.',
  );
  assertEquals(TEXT.forbidden, 'Bu asbob internet orqali ishlamaydi.');
  assertEquals(TEXT.rateLimited, 'Juda ko‘p so‘rov: bir daqiqadan keyin urinib ko‘ring.');
  assertEquals(
    TEXT.timeout,
    'Hustler 2 daqiqa ichida javob bermadi, lekin amal kompyuterda hali bajarilayotgan bo‘lishi mumkin. ' +
      'Uni shunchaki qayta yubormang: avval hustler_status bilan tekshiring yoki foydalanuvchidan so‘rang.',
  );
  // A call can still finish after the AI hears "no answer": the text must stop a blind retry.
  assert(TEXT.timeout.includes(STATUS_TOOL));
});

Deno.test('tools/call timeout: gives up at 125 s with the timeout text', async () => {
  const f = fake({ state: { online: true }, reply: () => null });
  const b = body(await call(f.deps, rpc(40, 'tools/call', { name: 'app_a' })));
  assertEquals(b.result, { content: [{ type: 'text', text: TEXT.timeout }], isError: true });
  assertEquals(WAIT_MS, 125_000);
  assertEquals(POLL_MS, 300);
  assert(f.clock() >= WAIT_MS && f.clock() < WAIT_MS + 2 * POLL_MS, 'clock ' + f.clock());
});

Deno.test('tools/call expired row: timeout text without waiting the full 125 s', async () => {
  const f = fake({ state: { online: true }, reply: () => null, expireAfterPolls: 4 });
  const b = body(await call(f.deps, rpc(41, 'tools/call', { name: 'app_a' })));
  assertEquals(b.result, { content: [{ type: 'text', text: TEXT.timeout }], isError: true });
  assertEquals(f.polls.length, 4);
});

Deno.test('tools/call without a string name: invalid params', async () => {
  const f = fake({ state: { online: true } });
  const b = body(await call(f.deps, rpc(42, 'tools/call', { arguments: {} })));
  assertEquals(b.error.code, -32602);
  assertEquals(f.submitted.length, 0);
});

Deno.test('notification: 202 with an empty body', async () => {
  const f = fake({});
  const out = await call(f.deps, { jsonrpc: '2.0', method: 'notifications/initialized' });
  assertEquals(out, { status: 202, body: null });
});

Deno.test('batch: answers each request in order, skips notifications', async () => {
  const f = fake({ state: { online: false } });
  const out = await call(f.deps, [
    rpc(1, 'ping'),
    { jsonrpc: '2.0', method: 'notifications/initialized' },
    rpc(2, 'tools/call', { name: 'hustler_status' }),
    rpc(3, 'nope/what'),
  ]);
  assertEquals(out.status, 200);
  const b = body(out);
  assertEquals(b.length, 3);
  assertEquals(b[0], { jsonrpc: '2.0', id: 1, result: {} });
  assertEquals(JSON.parse(b[1].result.content[0].text), { online: false, device_name: null });
  assertEquals(b[2].error.code, -32601);
});

Deno.test('batch of only notifications: 202', async () => {
  const f = fake({});
  const out = await call(f.deps, [{ jsonrpc: '2.0', method: 'notifications/initialized' }]);
  assertEquals(out, { status: 202, body: null });
});

// Counts every relay RPC the logic makes.
function counted(deps: RelayDeps) {
  const n = { state: 0, submit: 0, result: 0 };
  const d: RelayDeps = {
    ...deps,
    state: () => (n.state++, deps.state()),
    submit: (r) => (n.submit++, deps.submit(r)),
    result: (id) => (n.result++, deps.result(id)),
  };
  return { deps: d, n };
}

Deno.test('batch of exactly 20 elements is accepted', async () => {
  assertEquals(MAX_BATCH, 20);
  const f = fake({ state: { online: false } });
  const c = counted(f.deps);
  const batch = Array.from({ length: 20 }, (_, i) => rpc(i, 'tools/call', { name: 'hustler_status' }));
  const out = await call(c.deps, batch);
  assertEquals(out.status, 200);
  assertEquals(body(out).length, 20);
  assertEquals(body(out)[19].id, 19);
  assertEquals(c.n.state, 1, 'state is read once per HTTP request');
});

Deno.test('batch of 21 elements is rejected with one -32600 and no relay calls', async () => {
  const f = fake({ state: { online: true }, reply: (req) => ({ jsonrpc: '2.0', id: req.id, result: {} }) });
  const c = counted(f.deps);
  const batch = Array.from({ length: 21 }, (_, i) => rpc(i, 'tools/call', { name: 'app_a' }));
  const out = await call(c.deps, batch);
  assertEquals(out.status, 400);
  assertEquals(out.body, { jsonrpc: '2.0', id: null, error: { code: -32600, message: 'Batch too large' } });
  assertEquals(c.n, { state: 0, submit: 0, result: 0 });
});

Deno.test('state is shared across a batch (tools/list + hustler_status)', async () => {
  const f = fake({ state: { online: false, tools: [toolA] } });
  const c = counted(f.deps);
  const out = await call(c.deps, [rpc(1, 'tools/list'), rpc(2, 'tools/call', { name: 'hustler_status' })]);
  assertEquals(body(out).length, 2);
  assertEquals(c.n.state, 1);
});

Deno.test('unknown method: -32601', async () => {
  const f = fake({});
  const b = body(await call(f.deps, rpc(50, 'resources/list')));
  assertEquals(b.id, 50);
  assertEquals(b.error.code, -32601);
});

Deno.test('parse error: -32700 with id null, HTTP 400', async () => {
  const f = fake({});
  const out = await handleRequestText('{not json', f.deps);
  assertEquals(out.status, 400);
  assertEquals(body(out).error.code, -32700);
  assertEquals(body(out).id, null);
});

Deno.test('invalid request: -32600 (single and empty batch)', async () => {
  const f = fake({});
  assertEquals(body(await call(f.deps, { jsonrpc: '2.0', id: 1 })).error.code, -32600);
  assertEquals(body(await call(f.deps, 42)).error.code, -32600);
  const empty = await call(f.deps, []);
  assertEquals(empty.status, 400);
  assertEquals(body(empty).error.code, -32600);
});

Deno.test('a client JSON-RPC response (no method) is accepted with 202', async () => {
  const f = fake({});
  assertEquals(await call(f.deps, { jsonrpc: '2.0', id: 5, result: {} }), { status: 202, body: null });
});

Deno.test('unexpected relay failure: internal error -32603 without leaking details', async () => {
  const f = fake({});
  f.deps.state = () => Promise.reject(new Error('secret token abc'));
  const b = body(await call(f.deps, rpc(60, 'tools/list')));
  assertEquals(b.error.code, -32603);
  assert(!JSON.stringify(b).includes('secret'));
});

// ---------------------------------------------------------------- HTTP helpers

Deno.test('resource URL and protected resource metadata', () => {
  assertEquals(resourceUrl(SUPA), FN);
  assertEquals(resourceUrl(SUPA + '/'), FN);
  assertEquals(protectedResourceMetadata(SUPA), {
    resource: FN,
    authorization_servers: ['https://jqlqsejoblnzxbnwpvvr.supabase.co/auth/v1'],
    bearer_methods_supported: ['header'],
  });
  assertEquals(wwwAuthenticate(SUPA), `Bearer resource_metadata="${FN}/.well-known/oauth-protected-resource"`);
});

Deno.test('route: both path forms', () => {
  for (
    const p of ['/hustler-mcp', '/hustler-mcp/', '/functions/v1/hustler-mcp', '/functions/v1/hustler-mcp/', '/', '']
  ) {
    assertEquals(route(p), 'mcp', p);
  }
  for (
    const p of [
      '/hustler-mcp/.well-known/oauth-protected-resource',
      '/functions/v1/hustler-mcp/.well-known/oauth-protected-resource',
      '/hustler-mcp/.well-known/oauth-protected-resource/functions/v1/hustler-mcp',
      '/functions/v1/hustler-mcp/.well-known/oauth-protected-resource/functions/v1/hustler-mcp',
    ]
  ) {
    assertEquals(route(p), 'metadata', p);
  }
  assertEquals(route('/hustler-mcp/other'), null);
  assertEquals(route('/hustler-mcp/.well-known/openid-configuration'), null);
});

Deno.test('bearerToken', () => {
  assertEquals(bearerToken('Bearer abc.def'), 'abc.def');
  assertEquals(bearerToken('bearer   abc'), 'abc');
  assertEquals(bearerToken('Basic abc'), null);
  assertEquals(bearerToken('Bearer '), null);
  assertEquals(bearerToken(null), null);
});

Deno.test('relayErrorCode: PostgREST exception message', () => {
  assertEquals(relayErrorCode({ code: 'P0001', details: null, hint: null, message: 'OFFLINE' }), 'OFFLINE');
  assertEquals(relayErrorCode({ message: 'RATE_LIMITED' }), 'RATE_LIMITED');
  assertEquals(relayErrorCode({ message: 'permission denied for function x' }), null);
  assertEquals(relayErrorCode(null), null);
  assertEquals(relayErrorCode('OFFLINE'), null);
});

Deno.test('apiKey: publishable key from env first, then the constant, anon key only as last resort', () => {
  const PUB = 'sb_publishable_env';
  const CONST = 'sb_publishable_const';
  const ANON = 'eyJ.legacy.anon';
  // SUPABASE_PUBLISHABLE_KEYS as a JSON object (default preferred), array or plain string
  assertEquals(
    apiKey({ publishableKeys: JSON.stringify({ other: 'sb_publishable_o', default: PUB }), anonKey: ANON }, CONST),
    PUB,
  );
  assertEquals(apiKey({ publishableKeys: JSON.stringify({ k: PUB }), anonKey: ANON }, CONST), PUB);
  assertEquals(apiKey({ publishableKeys: JSON.stringify([PUB]), anonKey: ANON }, CONST), PUB);
  assertEquals(apiKey({ publishableKeys: PUB, anonKey: ANON }, CONST), PUB);
  // absent or unusable env → constant, even when the legacy anon key is set
  assertEquals(apiKey({ anonKey: ANON }, CONST), CONST);
  assertEquals(apiKey({ publishableKeys: '{bad json', anonKey: ANON }, CONST), CONST);
  assertEquals(apiKey({ publishableKeys: JSON.stringify({ default: '' }), anonKey: ANON }, CONST), CONST);
  // no publishable key anywhere → legacy anon key
  assertEquals(apiKey({ anonKey: ANON }, ''), ANON);
  assertEquals(apiKey({}, ''), '');
});
