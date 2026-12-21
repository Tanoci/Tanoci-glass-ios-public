import test from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { createMcpServer } from '../src/server.mjs';
import { MemoryStore } from '../src/store.mjs';
import { DeviceHub } from '../src/hub.mjs';
import { s256 } from '../src/secrets.mjs';
import { ApnsPusher } from '../src/push.mjs';
import { generateKeyPairSync } from 'node:crypto';

const CALLBACK = 'https://claude.ai/api/mcp/auth_callback';
const JPEG = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0xff, 0xd9]).toString('base64');
const CATALOG = [
  { name: 'capture_glasses_photo', title: '안경 사진', description: 'Take one photo with the glasses.', timeoutSeconds: 10,
    inputSchema: { type: 'object', properties: { quality: { type: 'string', enum: ['high', 'fast'] } }, additionalProperties: false },
    annotations: { readOnlyHint: false } },
  { name: 'save_note', description: 'Save a note.', inputSchema: { type: 'object', properties: { text: { type: 'string' } }, required: ['text'] } },
];

const USERS = { 'firebase-id-token-a': 'user-a', 'firebase-id-token-b': 'user-b' };

/** One server instance. Instances that share a store behave like Cloud Run instances sharing Firestore. */
async function start(t, { store = new MemoryStore(), users = USERS, hubOptions = {}, pusher = null } = {}) {
  const server = createMcpServer({ store, origin: 'http://localhost', pusher, hubOptions: { longPollMs: 300, photoCooldownMs: 0, ...hubOptions },
    verifyIdToken: async token => users[token] ?? null });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => { server.close(); server.closeAllConnections(); });
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = (path, { method = 'POST', token, json, form, headers = {} } = {}) => fetch(base + path, {
    method, redirect: 'manual',
    headers: { Host: 'localhost', ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(json ? { 'Content-Type': 'application/json' } : {}), ...(form ? { 'Content-Type': 'application/x-www-form-urlencoded' } : {}),
      Accept: 'application/json, text/event-stream', ...headers },
    body: json ? JSON.stringify(json) : form ? new URLSearchParams(form).toString() : undefined,
  });
  return { call };
}

async function connectClaude(call, idToken, { callback = CALLBACK, clientName = 'Claude', reg } = {}) {
  const CALLBACK_URL = callback;
  reg ??= await (await call('/device/register', { token: idToken, json: {} })).json();
  const client = await (await call('/register', { json: { redirect_uris: [CALLBACK_URL], client_name: clientName } })).json();
  const verifier = 'v'.repeat(50);
  const params = { response_type: 'code', client_id: client.client_id, redirect_uri: CALLBACK_URL,
    code_challenge: s256(verifier), code_challenge_method: 'S256', state: 'xyz' };
  const page = await call('/authorize?' + new URLSearchParams(params), { method: 'GET' });
  assert.equal(page.status, 200);
  const approved = await call('/authorize', { form: { ...params, code: reg.pairingCode }, headers: { Origin: 'null' } });
  assert.equal(approved.status, 302);
  const location = new URL(approved.headers.get('location'));
  assert.equal(location.origin + location.pathname, CALLBACK_URL);
  assert.equal(location.searchParams.get('state'), 'xyz');
  const tokens = await (await call('/token', { form: { grant_type: 'authorization_code', code: location.searchParams.get('code'),
    redirect_uri: CALLBACK_URL, client_id: client.client_id, code_verifier: verifier } })).json();
  assert.ok(tokens.access_token && tokens.refresh_token);
  return { device: reg.deviceToken, access: tokens.access_token, refresh: tokens.refresh_token, clientId: client.client_id, reg };
}

const rpc = (call, access, method, params = {}) => call('/mcp', { token: access, json: { jsonrpc: '2.0', id: 1, method, params } }).then(r => r.json());

test('publishes OAuth metadata and challenges unauthenticated MCP calls', async t => {
  const { call } = await start(t);
  const meta = await (await call('/.well-known/oauth-authorization-server', { method: 'GET' })).json();
  assert.deepEqual(meta.code_challenge_methods_supported, ['S256']);
  const res = await call('/mcp', { json: { jsonrpc: '2.0', id: 1, method: 'tools/list' } });
  assert.equal(res.status, 401);
  assert.match(res.headers.get('www-authenticate'), /resource_metadata=/);
});

test('rejects redirect URIs outside Claude hosts and loopback', async t => {
  const { call } = await start(t);
  const bad = await call('/register', { json: { redirect_uris: ['https://evil.example/cb'] } });
  assert.equal(bad.status, 400);
  const local = await call('/register', { json: { redirect_uris: ['http://localhost:5555/callback'] } });
  assert.equal(local.status, 201);
});

test('pairing code works once and a wrong code is refused', async t => {
  const { call } = await start(t);
  const reg = await (await call('/device/register', { token: 'firebase-id-token-a', json: {} })).json();
  const client = await (await call('/register', { json: { redirect_uris: [CALLBACK] } })).json();
  const params = { response_type: 'code', client_id: client.client_id, redirect_uri: CALLBACK, code_challenge: s256('w'.repeat(50)), code_challenge_method: 'S256' };
  // The page keeps response_type in the form it posts.
  const page = await (await call('/authorize?' + new URLSearchParams(params), { method: 'GET' })).text();
  assert.match(page, /name="response_type" value="code"/);
  const wrong = String((Number(reg.pairingCode) + 1) % 1_000_000).padStart(6, '0');
  assert.equal((await call('/authorize', { form: { ...params, code: wrong } })).status, 400);
  assert.equal((await call('/authorize', { form: { ...params, code: reg.pairingCode } })).status, 302);
  assert.equal((await call('/authorize', { form: { ...params, code: reg.pairingCode } })).status, 400);
});

test('lists the phone catalog and relays a tool call to the phone and back', async t => {
  const { call } = await start(t);
  const s = await connectClaude(call, 'firebase-id-token-a');
  assert.equal((await call('/device/catalog', { token: s.device, json: { tools: CATALOG } })).status, 200);
  const list = await rpc(call, s.access, 'tools/list');
  const names = list.result.tools.map(x => x.name);
  assert.deepEqual(names, ['tanoci_status', 'tanoci_result', 'capture_glasses_photo', 'save_note']);
  assert.ok(list.result.tools[2].inputSchema.required.includes('user_request'));

  const sessionId = 'session-0000000000000000000a';
  const state = { sessionId, allowed: true, glassesConnected: true, appActive: true };
  const first = await (await call('/device/poll', { token: s.device, json: state })).json();
  assert.equal(first.command, null);
  assert.equal(first.claudeLinked, true);

  const pending = rpc(call, s.access, 'tools/call', { name: 'capture_glasses_photo', arguments: { quality: 'fast', user_request: '앞에 뭐 있어?' } });
  const polled = await (await call('/device/poll', { token: s.device, json: { ...state, waitForCommand: true } })).json();
  assert.equal(polled.command.tool, 'capture_glasses_photo');
  assert.deepEqual(polled.command.args, { quality: 'fast' });
  assert.equal(polled.command.request, '앞에 뭐 있어?');
  const accepted = await call('/device/result', { token: s.device, json: { sessionId, id: polled.command.id, ok: true, status: 'completed',
    message: '사진을 찍었어요.', image: { mimeType: 'image/jpeg', data: JPEG, width: 4, height: 3 } } });
  assert.equal(accepted.status, 200);
  const result = (await pending).result;
  assert.equal(result.isError, undefined);
  assert.equal(result.content.at(-1).type, 'image');
});

test('reports an offline phone instead of waiting', async t => {
  const { call } = await start(t);
  const s = await connectClaude(call, 'firebase-id-token-a');
  await call('/device/catalog', { token: s.device, json: { tools: CATALOG } });
  const r = await rpc(call, s.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모해 줘' } });
  assert.equal(r.result.isError, true);
  assert.match(r.result.content[0].text, /phone_offline/);
});

test('keeps users apart: one user\'s token never reaches another user\'s phone', async t => {
  const { call } = await start(t);
  const a = await connectClaude(call, 'firebase-id-token-a');
  const b = await connectClaude(call, 'firebase-id-token-b');
  await call('/device/catalog', { token: a.device, json: { tools: CATALOG } });
  await call('/device/catalog', { token: b.device, json: { tools: CATALOG } });
  const stateB = { sessionId: 'session-0000000000000000000b', allowed: true, glassesConnected: true };
  await call('/device/poll', { token: b.device, json: stateB });
  const r = await rpc(call, a.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모' } });
  assert.match(r.result.content[0].text, /phone_offline/);
  const polledB = await (await call('/device/poll', { token: b.device, json: { ...stateB } })).json();
  assert.equal(polledB.command, null);
});

test('refresh rotates tokens and unlinking from the phone revokes Claude access', async t => {
  const { call } = await start(t);
  const s = await connectClaude(call, 'firebase-id-token-a');
  const refreshed = await (await call('/token', { form: { grant_type: 'refresh_token', refresh_token: s.refresh, client_id: s.clientId } })).json();
  assert.ok(refreshed.access_token);
  assert.equal((await call('/token', { form: { grant_type: 'refresh_token', refresh_token: s.refresh } })).status, 400);
  await call('/device/unlink', { token: s.device, json: {} });
  assert.equal((await call('/mcp', { token: refreshed.access_token, json: { jsonrpc: '2.0', id: 1, method: 'tools/list' } })).status, 401);
});

test('rejects bad catalogs and unknown devices', async t => {
  const { call } = await start(t);
  assert.equal((await call('/device/register', { token: 'nobody-0000000000', json: {} })).status, 401);
  const reg = await (await call('/device/register', { token: 'firebase-id-token-a', json: {} })).json();
  const bad = await call('/device/catalog', { token: reg.deviceToken, json: { tools: [{ name: 'tanoci_status', description: 'x', inputSchema: { type: 'object', properties: {} } }] } });
  assert.equal(bad.status, 400);
  assert.equal((await call('/device/poll', { token: 'x'.repeat(40), json: {} })).status, 401);
});

test('JSON APIs still refuse other web origins', async t => {
  const { call } = await start(t);
  const r = await call('/mcp', { json: { jsonrpc: '2.0', id: 1, method: 'tools/list' }, headers: { Origin: 'https://evil.example' } });
  assert.equal(r.status, 403);
});

test('queues parallel tool calls and runs them one after another on the phone', async t => {
  const { call } = await start(t);
  const s = await connectClaude(call, 'firebase-id-token-a');
  await call('/device/catalog', { token: s.device, json: { tools: CATALOG } });
  const state = { sessionId: 'session-0000000000000000000q', allowed: true, glassesConnected: true };
  await call('/device/poll', { token: s.device, json: state });
  const poll = async () => (await (await call('/device/poll', { token: s.device, json: { ...state, waitForCommand: true } })).json()).command;
  const finish = (command, text) => call('/device/result', { token: s.device, json: { sessionId: state.sessionId, id: command.id, ok: true, message: 'saved ' + text } });
  // Start the second call only after the phone holds the first, so the order under test is fixed.
  const first = rpc(call, s.access, 'tools/call', { name: 'save_note', arguments: { text: 'a', user_request: '메모 a' } });
  const a = await poll();
  assert.equal(a.args.text, 'a');
  const second = rpc(call, s.access, 'tools/call', { name: 'save_note', arguments: { text: 'b', user_request: '메모 b' } });
  await new Promise(r => setTimeout(r, 50));
  // While A is unfinished, a poll gets A again (same id), never B.
  assert.equal((await poll()).id, a.id);
  await finish(a, 'a');
  const b = await poll();
  assert.equal(b.args.text, 'b');
  await finish(b, 'b');
  assert.match((await first).result.content[0].text, /saved a/);
  assert.match((await second).result.content[0].text, /saved b/);
});

test('refuses authorize requests that could never finish', async t => {
  const { call } = await start(t);
  const client = await (await call('/register', { json: { redirect_uris: [CALLBACK] } })).json();
  const base = { client_id: client.client_id, redirect_uri: CALLBACK, code_challenge_method: 'S256' };
  const noType = await call('/authorize?' + new URLSearchParams({ ...base, code_challenge: s256('w'.repeat(50)) }), { method: 'GET' });
  assert.equal(new URL(noType.headers.get('location')).searchParams.get('error'), 'invalid_request');
  const long = await call('/authorize?' + new URLSearchParams({ ...base, response_type: 'code', code_challenge: 'a'.repeat(44) }), { method: 'GET' });
  assert.equal(new URL(long.headers.get('location')).searchParams.get('error'), 'invalid_request');
});

test('unlink also voids an authorization code that was not exchanged yet', async t => {
  const { call } = await start(t);
  const reg = await (await call('/device/register', { token: 'firebase-id-token-a', json: {} })).json();
  const client = await (await call('/register', { json: { redirect_uris: [CALLBACK] } })).json();
  const verifier = 'u'.repeat(50);
  const params = { response_type: 'code', client_id: client.client_id, redirect_uri: CALLBACK, code_challenge: s256(verifier), code_challenge_method: 'S256' };
  const approved = await call('/authorize', { form: { ...params, code: reg.pairingCode } });
  const code = new URL(approved.headers.get('location')).searchParams.get('code');
  await call('/device/unlink', { token: reg.deviceToken, json: {} });
  const exchange = await call('/token', { form: { grant_type: 'authorization_code', code, redirect_uri: CALLBACK, client_id: client.client_id, code_verifier: verifier } });
  assert.equal(exchange.status, 400);
  // A new approval after the unlink works.
  const again = await connectClaude(call, 'firebase-id-token-a');
  assert.ok(again.access);
});

test('a replaced device token stops working and the scheme name is case-insensitive', async t => {
  const { call } = await start(t);
  const first = await (await call('/device/register', { token: 'firebase-id-token-a', json: {} })).json();
  const second = await (await call('/device/register', { token: 'firebase-id-token-a', json: {} })).json();
  const state = { sessionId: 'session-0000000000000000000r', allowed: true, glassesConnected: false };
  assert.equal((await call('/device/poll', { token: first.deviceToken, json: state })).status, 401);
  const lower = await call('/device/poll', { json: state, headers: { Authorization: `bearer ${second.deviceToken}` } });
  assert.equal(lower.status, 200);
});

test('stores catalogs without empty optional fields', async t => {
  const { call } = await start(t);
  const s = await connectClaude(call, 'firebase-id-token-a');
  assert.equal((await call('/device/catalog', { token: s.device, json: { tools: CATALOG } })).status, 200);
  const list = await rpc(call, s.access, 'tools/list');
  const note = list.result.tools.find(x => x.name === 'save_note');
  assert.equal('title' in note, false);
  const arrayProps = await call('/device/catalog', { token: s.device, json: { tools: [{ name: 'x_tool', description: 'x', inputSchema: { type: 'object', properties: [] } }] } });
  assert.equal(arrayProps.status, 400);
});

test('a connection approved right after an unlink survives that unlink', async t => {
  const store = new MemoryStore();
  const { OAuthService } = await import('../src/oauth.mjs');
  const oauth = new OAuthService({ store, origin: 'http://localhost', allowedRedirectHosts: ['claude.ai'] });
  await store.put('pairing', (await import('../src/secrets.mjs')).hashSecret('123456'), { uid: 'u', expiresAt: Date.now() + 60_000 });
  // The unlink bumps the generation, then a new approval lands before its cleanup runs.
  const realFind = store.findWhere.bind(store);
  let approved;
  store.findWhere = async (name, filters) => {
    if (!approved) approved = await oauth.approve({ client_id: 'c', redirect_uri: CALLBACK, code_challenge: s256('v'.repeat(50)) }, '123456');
    return realFind(name, filters);
  };
  await oauth.unlink('u');
  const code = new URL(approved.location).searchParams.get('code');
  const r = await oauth.token({ grant_type: 'authorization_code', code, client_id: 'c', redirect_uri: CALLBACK, code_verifier: 'v'.repeat(50) });
  assert.equal(r.status, 200);
});

// ---- Several server instances sharing one store (Cloud Run may briefly run more than one instance) ----

const STATE = { sessionId: 'session-0000000000000000000m', allowed: true, glassesConnected: true, appActive: false };
const settle = () => new Promise(r => setTimeout(r, 30));
/** A store where phone 'dev-1' is the active device of account 'u' (the server writes this on registration). */
async function sharedStore() {
  const store = new MemoryStore();
  await store.put('activeDevices', 'u', { tokenId: 'dev-1' });
  return store;
}

test('a Claude call on one instance reaches the phone polling another, and the result comes back', async t => {
  const store = new MemoryStore();
  const a = await start(t, { store, hubOptions: { longPollMs: 2_000 } });
  const b = await start(t, { store, hubOptions: { longPollMs: 2_000 } });
  const s = await connectClaude(a.call, 'firebase-id-token-a');
  await b.call('/device/catalog', { token: s.device, json: { tools: CATALOG } });
  await b.call('/device/poll', { token: s.device, json: STATE });

  // The phone waits on B; the Claude call lands on A and must wake B's poll.
  const waiting = b.call('/device/poll', { token: s.device, json: { ...STATE, waitForCommand: true } }).then(r => r.json());
  await settle();
  const pending = rpc(a.call, s.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모해 줘' } });
  const polled = await waiting;
  assert.equal(polled.command.tool, 'save_note');
  assert.deepEqual(polled.command.args, { text: 'x' });

  // The result goes to B; the Claude call waiting on A gets it.
  const accepted = await b.call('/device/result', { token: s.device, json: { sessionId: STATE.sessionId, id: polled.command.id, ok: true, message: '저장했어요.', result: { saved: [[1, 2]] } } });
  assert.equal(accepted.status, 200);
  const result = (await pending).result;
  assert.equal(result.isError, undefined);
  assert.match(result.content[0].text, /저장했어요/);
  assert.match(result.content[0].text, /\[\[1,2\]\]/);
  await settle();
  assert.equal((await store.findWhere('commands', {})).length, 0, 'finished commands are removed');
});

test('a full-size photo result is stored in parts and comes back whole across instances', async t => {
  const store = new MemoryStore();
  const a = await start(t, { store });
  const b = await start(t, { store });
  const s = await connectClaude(a.call, 'firebase-id-token-a');
  await a.call('/device/catalog', { token: s.device, json: { tools: CATALOG } });
  await b.call('/device/poll', { token: s.device, json: STATE });
  const pending = rpc(a.call, s.access, 'tools/call', { name: 'capture_glasses_photo', arguments: { user_request: '사진 찍어 줘' } });
  await settle();
  const polled = await (await b.call('/device/poll', { token: s.device, json: STATE })).json();
  const big = Buffer.alloc(1_190_000, 0x41);
  big[0] = 0xff; big[1] = 0xd8; big[big.length - 2] = 0xff; big[big.length - 1] = 0xd9;
  const data = big.toString('base64');
  const accepted = await b.call('/device/result', { token: s.device, json: { sessionId: STATE.sessionId, id: polled.command.id, ok: true,
    image: { mimeType: 'image/jpeg', data, width: 2048, height: 1536 } } });
  assert.equal(accepted.status, 200);
  const image = (await pending).result.content.at(-1);
  assert.equal(image.type, 'image');
  assert.equal(image.data, data);
  await settle();
  assert.equal((await store.findWhere('commandImages', {})).length, 0, 'photo parts are removed after delivery');
});

test('phone state, the queue limit and the photo cooldown are shared by all instances', async t => {
  const store = await sharedStore();
  const hubA = new DeviceHub({ store, photoCooldownMs: 5_000 });
  const hubB = new DeviceHub({ store, photoCooldownMs: 5_000 });
  t.after(() => { hubA.close(); hubB.close(); });
  await assert.rejects(hubA.run('u', 'save_note', {}, 'x', 5), /phone_offline/);
  await hubB.poll('u', 'dev-1', STATE);
  assert.equal((await hubA.status('u')).phoneOnline, true);

  const photo = hubA.run('u', 'capture_glasses_photo', {}, '사진', 5);
  await assert.rejects(hubB.run('u', 'capture_glasses_photo', {}, '사진', 5), /photo_cooldown/);
  const notes = [1, 2, 3, 4].map(n => hubB.run('u', 'save_note', { n }, '메모', 5));
  await settle();
  await assert.rejects(hubA.run('u', 'save_note', {}, '메모', 5), /busy/);
  assert.equal((await hubA.status('u')).busy, true);

  // A new phone session ends every waiting call, whichever instance holds it.
  await hubA.poll('u', 'dev-1', { ...STATE, sessionId: 'session-000000000000000000new' });
  for (const p of [photo, ...notes]) await assert.rejects(p, /device_session_ended/);
});

test('a command whose waiting instance is gone is not handed out again after its deadline', async t => {
  const store = await sharedStore();
  // No extra wait for a paused phone here: this checks the deadline itself.
  const hubA = new DeviceHub({ store, wakeWaitMs: 0 });
  const hubB = new DeviceHub({ store, wakeWaitMs: 0 });
  t.after(() => hubB.close());
  await hubB.poll('u', 'dev-1', STATE);
  const call = hubA.run('u', 'save_note', {}, '메모', 0.2);
  await settle();
  const first = await hubB.poll('u', 'dev-1', STATE);
  assert.equal(first.command.tool, 'save_note');
  hubA.close(); // the instance holding the Claude call stops
  await assert.rejects(call, /bridge_stopped/);
  assert.equal((await hubB.poll('u', 'dev-1', STATE)).command.id, first.command.id, 'redelivered before the deadline');
  await new Promise(r => setTimeout(r, 220));
  assert.equal((await hubB.poll('u', 'dev-1', STATE)).command, null, 'never again after the deadline');
});

test('a result for a command that timed out is refused on any instance', async t => {
  const store = await sharedStore();
  const hubA = new DeviceHub({ store });
  const hubB = new DeviceHub({ store });
  t.after(() => { hubA.close(); hubB.close(); });
  await hubB.poll('u', 'dev-1', STATE);
  const call = hubA.run('u', 'save_note', {}, '메모', 0.1);
  await settle();
  const { command } = await hubB.poll('u', 'dev-1', STATE);
  await assert.rejects(call, /timeout/);
  await assert.rejects(hubB.result('u', { sessionId: STATE.sessionId, id: command.id, ok: true }), /stale_result|expired_result/);
  await assert.rejects(hubB.result('other-user', { sessionId: STATE.sessionId, id: command.id, ok: true }), /stale_result/);
});

test('long polls and waiting calls release their store listeners', async t => {
  const store = new MemoryStore();
  const a = await start(t, { store });
  const b = await start(t, { store });
  const s = await connectClaude(a.call, 'firebase-id-token-a');
  await a.call('/device/catalog', { token: s.device, json: { tools: CATALOG } });
  await b.call('/device/poll', { token: s.device, json: STATE });
  // An idle long poll ends after longPollMs (300 ms in tests).
  assert.equal((await (await b.call('/device/poll', { token: s.device, json: { ...STATE, waitForCommand: true } })).json()).command, null);
  const pending = rpc(a.call, s.access, 'tools/call', { name: 'save_note', arguments: { text: 'y', user_request: '메모' } });
  const polled = await (await b.call('/device/poll', { token: s.device, json: { ...STATE, waitForCommand: true } })).json();
  await b.call('/device/result', { token: s.device, json: { sessionId: STATE.sessionId, id: polled.command.id, ok: true } });
  await pending;
  await settle();
  assert.equal(store.watcherCount, 0);
});

test('a replaced phone can neither record its state nor take a command, and re-registering marks the phone offline', async t => {
  const store = await sharedStore();
  const hub = new DeviceHub({ store });
  t.after(() => hub.close());
  await hub.poll('u', 'dev-1', STATE);
  assert.equal((await hub.status('u')).phoneOnline, true);
  await hub.stop('u', 'dev-1'); // the account registered again (same device record in this test)
  assert.equal((await hub.status('u')).phoneOnline, false, 'offline until the new phone polls');
  await assert.rejects(hub.run('u', 'save_note', {}, '메모', 5), /phone_offline/);
  await store.put('activeDevices', 'u', { tokenId: 'dev-2' });
  // The old phone's poll that was already on its way is refused and writes nothing.
  await assert.rejects(hub.poll('u', 'dev-1', STATE), /device_replaced/);
  assert.equal(await store.get('presence', 'u'), null);
  const fresh = { ...STATE, sessionId: 'session-00000000000000000new2' };
  await hub.poll('u', 'dev-2', fresh);
  const call = hub.run('u', 'save_note', {}, '메모', 5);
  await settle();
  await assert.rejects(hub.poll('u', 'dev-1', fresh), /device_replaced/);
  const { command } = await hub.poll('u', 'dev-2', fresh);
  await hub.result('u', { sessionId: fresh.sessionId, id: command.id, ok: true, message: 'ok' });
  assert.equal((await call).message, 'ok');
});

test('a refused duplicate photo result does not delete the parts of the accepted one', async t => {
  const store = await sharedStore();
  const hub = new DeviceHub({ store, photoCooldownMs: 0 });
  t.after(() => hub.close());
  await hub.poll('u', 'dev-1', STATE);
  const call = hub.run('u', 'capture_glasses_photo', {}, '사진', 5);
  await settle();
  const { command } = await hub.poll('u', 'dev-1', STATE);
  const image = { mimeType: 'image/jpeg', data: JPEG, width: 4, height: 3 };
  const submit = () => hub.result('u', { sessionId: STATE.sessionId, id: command.id, ok: true, image });
  // The phone resends while the first upload is still in flight: one is accepted, the other refused.
  const outcomes = await Promise.allSettled([submit(), submit()]);
  assert.deepEqual(outcomes.map(o => o.status).sort(), ['fulfilled', 'rejected']);
  assert.equal((await call).image.data, JPEG);
});

test('a store failure is answered with a retryable 503, not a 4xx the phone would drop', async t => {
  const store = new MemoryStore();
  const { call } = await start(t, { store });
  const s = await connectClaude(call, 'firebase-id-token-a');
  const realTransact = store.transact.bind(store);
  store.transact = async () => { throw new Error('UNAVAILABLE: store is down'); };
  t.after(() => { store.transact = realTransact; });
  const failing = await call('/device/result', { token: s.device, json: { sessionId: STATE.sessionId, id: '00000000-0000-0000-0000-000000000000', ok: true } });
  assert.equal(failing.status, 503);
  assert.equal((await call('/device/poll', { token: s.device, json: '{' })).status, 400, 'bad input is still a 400');
});

test('a slow cleanup of an older registration leaves the newer registration alone', async t => {
  const store = await sharedStore();
  const hub = new DeviceHub({ store });
  t.after(() => hub.close());
  await store.put('activeDevices', 'u', { tokenId: 'dev-2' }); // registration B replaced registration A (dev-1)
  await hub.poll('u', 'dev-2', STATE);
  const call = hub.run('u', 'save_note', {}, '메모', 5);
  await settle();
  await hub.stop('u', 'dev-1'); // A's cleanup arrives late
  assert.equal((await hub.status('u')).phoneOnline, true);
  const { command } = await hub.poll('u', 'dev-2', STATE);
  await hub.result('u', { sessionId: STATE.sessionId, id: command.id, ok: true, message: 'ok' });
  assert.equal((await call).message, 'ok');
});

test('an old session\'s long poll on another instance ends without failing the new session\'s command', async t => {
  const store = await sharedStore();
  const hubA = new DeviceHub({ store, longPollMs: 2_000 });
  const hubB = new DeviceHub({ store, longPollMs: 2_000 });
  t.after(() => { hubA.close(); hubB.close(); });
  const oldPoll = hubA.poll('u', 'dev-1', { ...STATE, waitForCommand: true });
  await settle();
  const fresh = { ...STATE, sessionId: 'session-00000000000000000new3' };
  await hubB.poll('u', 'dev-1', fresh); // the phone restarted its session on instance B
  const call = hubB.run('u', 'save_note', {}, '메모', 5);
  assert.equal((await oldPoll).command, null, 'the old poll ends empty');
  const { command } = await hubB.poll('u', 'dev-1', fresh);
  assert.ok(command, 'the new session still gets its command');
  await hubB.result('u', { sessionId: fresh.sessionId, id: command.id, ok: true, message: 'ok' });
  assert.equal((await call).message, 'ok');
});

// ---- ChatGPT next to Claude (#334) ----

const CHATGPT_CALLBACK = 'https://chatgpt.com/connector_platform_oauth_redirect';
const STATE_C = { sessionId: 'session-0000000000000000000c', allowed: true, glassesConnected: true, appActive: true };

test('ChatGPT callbacks register as ChatGPT, and one client cannot mix Claude and ChatGPT hosts', async t => {
  const { call } = await start(t);
  for (const uri of [CHATGPT_CALLBACK, 'https://chatgpt.com/connector/oauth/abc123']) {
    const r = await call('/register', { json: { redirect_uris: [uri] } });
    assert.equal(r.status, 201);
    assert.equal((await r.json()).client_name, 'ChatGPT');
  }
  assert.equal((await call('/register', { json: { redirect_uris: [CALLBACK, CHATGPT_CALLBACK] } })).status, 400);
  const reg = await (await call('/device/register', { token: 'firebase-id-token-a', json: {} })).json();
  assert.equal(reg.claudeLinked, false);
  assert.equal(reg.chatgptLinked, false);
  assert.equal(reg.chatgptLinkedBefore, false);
  assert.equal(reg.claudeLinkedBefore, false);
  const client = await (await call('/register', { json: { redirect_uris: [CHATGPT_CALLBACK] } })).json();
  const params = { response_type: 'code', client_id: client.client_id, redirect_uri: CHATGPT_CALLBACK, code_challenge: s256('w'.repeat(50)), code_challenge_method: 'S256' };
  const page = await (await call('/authorize?' + new URLSearchParams(params), { method: 'GET' })).text();
  assert.match(page, /ChatGPT 연결하기/);
});

test('Claude and ChatGPT stay linked side by side, and unlinking one keeps the other', async t => {
  const { call } = await start(t);
  const claude = await connectClaude(call, 'firebase-id-token-a');
  const reg = await (await call('/device/pairing-code', { token: claude.device, json: {} })).json();
  const chatgpt = await connectClaude(call, null, { callback: CHATGPT_CALLBACK, clientName: undefined,
    reg: { deviceToken: claude.device, pairingCode: reg.pairingCode } });
  const links = await (await call('/device/poll', { token: claude.device, json: STATE_C })).json();
  assert.equal(links.claudeLinked, true);
  assert.equal(links.chatgptLinked, true);

  const unlinked = await (await call('/device/unlink', { token: claude.device, json: { service: 'chatgpt' } })).json();
  assert.deepEqual(unlinked, { claudeLinked: true, chatgptLinked: false, geminiLinked: false,
    claudeLinkedBefore: true, chatgptLinkedBefore: true, geminiLinkedBefore: false });
  // After an unlink the phone still learns that ChatGPT was connected, so it asks to reconnect the existing plugin.
  const code = await (await call('/device/pairing-code', { token: claude.device, json: {} })).json();
  assert.equal(code.chatgptLinkedBefore, true);
  assert.equal((await call('/mcp', { token: chatgpt.access, json: { jsonrpc: '2.0', id: 1, method: 'tools/list' } })).status, 401);
  assert.equal((await call('/token', { form: { grant_type: 'refresh_token', refresh_token: chatgpt.refresh } })).status, 400);
  assert.equal((await call('/mcp', { token: claude.access, json: { jsonrpc: '2.0', id: 1, method: 'tools/list' } })).status, 200);
  const refreshed = await call('/token', { form: { grant_type: 'refresh_token', refresh_token: claude.refresh } });
  assert.equal(refreshed.status, 200);

  // An unlink without a service (older apps) ends Claude only.
  assert.equal((await call('/device/unlink', { token: claude.device, json: { service: 'copilot' } })).status, 400);
  const old = await (await call('/device/unlink', { token: claude.device, json: {} })).json();
  assert.equal(old.claudeLinked, false);
});

test('tokens stored before ChatGPT existed keep working as Claude', async t => {
  const store = new MemoryStore();
  const { call } = await start(t, { store });
  const s = await connectClaude(call, 'firebase-id-token-a');
  // Strip the service from everything, as records written by the previous server version look.
  const { hashSecret } = await import('../src/secrets.mjs');
  for (const token of [s.access, s.refresh]) {
    const record = await store.get('tokens', hashSecret(token));
    delete record.service;
    await store.put('tokens', hashSecret(token), record);
  }
  const reply = await (await call('/device/poll', { token: s.device, json: STATE_C })).json();
  assert.equal(reply.claudeLinked, true);
  assert.equal(reply.chatgptLinked, false);
  assert.equal((await call('/mcp', { token: s.access, json: { jsonrpc: '2.0', id: 1, method: 'tools/list' } })).status, 200);
  const refreshed = await (await call('/token', { form: { grant_type: 'refresh_token', refresh_token: s.refresh } })).json();
  assert.ok(refreshed.access_token);
  // Unlinking ChatGPT does not touch these Claude tokens; unlinking Claude does.
  await call('/device/unlink', { token: s.device, json: { service: 'chatgpt' } });
  assert.equal((await call('/mcp', { token: refreshed.access_token, json: { jsonrpc: '2.0', id: 1, method: 'tools/list' } })).status, 200);
  await call('/device/unlink', { token: s.device, json: { service: 'claude' } });
  assert.equal((await call('/mcp', { token: refreshed.access_token, json: { jsonrpc: '2.0', id: 1, method: 'tools/list' } })).status, 401);
  // The unlink removes the old records without a service as well as the new ones.
  assert.equal(await store.get('tokens', hashSecret(s.access)), null);
  assert.equal(await store.get('tokens', hashSecret(refreshed.access_token)), null);
});

test('commands carry their service, and each service has its own requests switch', async t => {
  const { call } = await start(t);
  const claude = await connectClaude(call, 'firebase-id-token-a');
  const reg = await (await call('/device/pairing-code', { token: claude.device, json: {} })).json();
  const chatgpt = await connectClaude(call, null, { callback: CHATGPT_CALLBACK, reg: { deviceToken: claude.device, pairingCode: reg.pairingCode } });
  await call('/device/catalog', { token: claude.device, json: { tools: CATALOG } });

  // ChatGPT off, Claude on.
  const onlyClaude = { ...STATE_C, services: ['claude'] };
  await call('/device/poll', { token: claude.device, json: onlyClaude });
  const refused = await rpc(call, chatgpt.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모' } });
  assert.equal(refused.result.isError, true);
  assert.match(refused.result.content[0].text, /requests_disabled/);
  assert.match(refused.result.content[0].text, /'ChatGPT 요청 받기'/);
  const status = await rpc(call, chatgpt.access, 'tools/call', { name: 'tanoci_status', arguments: {} });
  assert.match(status.result.content[0].text, /'ChatGPT 요청 받기'가 꺼져/);

  const pending = rpc(call, claude.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모해 줘' } });
  const polled = await (await call('/device/poll', { token: claude.device, json: { ...onlyClaude, waitForCommand: true } })).json();
  assert.equal(polled.command.service, 'claude');
  await call('/device/result', { token: claude.device, json: { sessionId: STATE_C.sessionId, id: polled.command.id, ok: true, status: 'completed', message: '저장했어요.' } });
  assert.equal((await pending).result.isError, undefined);

  // Both on: a ChatGPT command reaches the phone marked as ChatGPT.
  const both = { ...STATE_C, services: ['chatgpt', 'claude'] };
  await call('/device/poll', { token: claude.device, json: both });
  const fromChatGPT = rpc(call, chatgpt.access, 'tools/call', { name: 'save_note', arguments: { text: 'y', user_request: '메모' } });
  const next = await (await call('/device/poll', { token: claude.device, json: { ...both, waitForCommand: true } })).json();
  assert.equal(next.command.service, 'chatgpt');
  await call('/device/result', { token: claude.device, json: { sessionId: STATE_C.sessionId, id: next.command.id, ok: true, status: 'completed' } });
  assert.equal((await fromChatGPT).result.isError, undefined);

  // A bad services list is refused.
  assert.equal((await call('/device/poll', { token: claude.device, json: { ...STATE_C, services: ['copilot'] } })).status, 400);
});

test('older apps that send no services take requests from every service', async t => {
  const { call } = await start(t);
  const claude = await connectClaude(call, 'firebase-id-token-a');
  const reg = await (await call('/device/pairing-code', { token: claude.device, json: {} })).json();
  const chatgpt = await connectClaude(call, null, { callback: CHATGPT_CALLBACK, reg: { deviceToken: claude.device, pairingCode: reg.pairingCode } });
  await call('/device/catalog', { token: claude.device, json: { tools: CATALOG } });
  await call('/device/poll', { token: claude.device, json: STATE_C });
  const pending = rpc(call, chatgpt.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모' } });
  const polled = await (await call('/device/poll', { token: claude.device, json: { ...STATE_C, waitForCommand: true } })).json();
  assert.equal(polled.command.service, 'chatgpt');
  await call('/device/result', { token: claude.device, json: { sessionId: STATE_C.sessionId, id: polled.command.id, ok: true, status: 'completed' } });
  assert.equal((await pending).result.isError, undefined);
});

test('a waiting poll with an older service choice does not refuse a command the newer choice allows', async t => {
  const store = new MemoryStore();
  const a = await start(t, { store, hubOptions: { longPollMs: 1_500 } });
  const b = await start(t, { store, hubOptions: { longPollMs: 1_500 } });
  const claude = await connectClaude(a.call, 'firebase-id-token-a');
  await a.call('/device/catalog', { token: claude.device, json: { tools: CATALOG } });
  // Instance A holds a long poll from when only ChatGPT was on.
  const old = a.call('/device/poll', { token: claude.device, json: { ...STATE_C, services: ['chatgpt'], waitForCommand: true } });
  await new Promise(r => setTimeout(r, 100));
  // The phone turned Claude on; instance B records it.
  await b.call('/device/poll', { token: claude.device, json: { ...STATE_C, services: ['chatgpt', 'claude'] } });
  const pending = rpc(b.call, claude.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모' } });
  const stale = await (await old).json();
  assert.equal(stale.command, null);
  const polled = await (await b.call('/device/poll', { token: claude.device, json: { ...STATE_C, services: ['chatgpt', 'claude'], waitForCommand: true } })).json();
  assert.equal(polled.command.service, 'claude');
  await b.call('/device/result', { token: claude.device, json: { sessionId: STATE_C.sessionId, id: polled.command.id, ok: true, status: 'completed' } });
  assert.equal((await pending).result.isError, undefined);
});

test('a phone paused in the background for a moment still gets the command when it wakes', async t => {
  const store = await sharedStore();
  let clock = Date.now();
  const hub = new DeviceHub({ store, now: () => clock, staleMs: 15_000, asleepMs: 75_000, wakeWaitMs: 65_000 });
  t.after(() => hub.close());
  await hub.poll('u', 'dev-1', STATE);
  // 40 seconds without a poll: not offline yet, so the call waits for the phone.
  clock += 40_000;
  const call = hub.run('u', 'save_note', { text: 'x' }, '메모', 5);
  await settle();
  const polled = await hub.poll('u', 'dev-1', { ...STATE, waitForCommand: true });
  assert.equal(polled.command.tool, 'save_note');
  await hub.result('u', { sessionId: STATE.sessionId, id: polled.command.id, ok: true, status: 'completed', message: '저장했어요.' });
  assert.equal((await call).ok, true);
  // Silent for longer than that: offline right away, as before.
  clock += 90_000;
  await assert.rejects(hub.run('u', 'save_note', {}, '메모', 5), /phone_offline/);
});

test('a long poll that started before an unlink answers with the link state after it, on any instance', async t => {
  const store = new MemoryStore();
  const a = await start(t, { store, hubOptions: { longPollMs: 1_500 } });
  const b = await start(t, { store, hubOptions: { longPollMs: 1_500 } });
  const claude = await connectClaude(a.call, 'firebase-id-token-a');
  const reg = await (await a.call('/device/pairing-code', { token: claude.device, json: {} })).json();
  await connectClaude(a.call, null, { callback: CHATGPT_CALLBACK, reg: { deviceToken: claude.device, pairingCode: reg.pairingCode } });
  await a.call('/device/poll', { token: claude.device, json: STATE_C });
  // The long poll on instance A is waiting (its store listener is registered) before the unlink on instance B.
  const before = store.watcherCount;
  const waiting = a.call('/device/poll', { token: claude.device, json: { ...STATE_C, waitForCommand: true } });
  for (let i = 0; i < 100 && store.watcherCount <= before; i++) await new Promise(r => setTimeout(r, 10));
  assert.ok(store.watcherCount > before, 'the long poll is waiting');
  await b.call('/device/unlink', { token: claude.device, json: { service: 'chatgpt' } });
  const reply = await (await waiting).json();
  assert.equal(reply.chatgptLinked, false);
  assert.equal(reply.claudeLinked, true);
});

test('a command for a phone whose TANOCI is not on screen waits for its next wake, however recent its last poll', async t => {
  const store = await sharedStore();
  let clock = Date.now();
  const hub = new DeviceHub({ store, now: () => clock, staleMs: 15_000, asleepMs: 75_000, wakeWaitMs: 65_000 });
  t.after(() => hub.close());
  await hub.poll('u', 'dev-1', { ...STATE, appActive: false });
  clock += 2_000;
  const call = hub.run('u', 'save_note', { text: 'x' }, '메모', 5);
  await settle();
  // Past the tool's own 5 seconds, within the wait for the next wake: still handed out.
  clock += 40_000;
  const polled = await hub.poll('u', 'dev-1', { ...STATE, appActive: false, waitForCommand: true });
  assert.equal(polled.command?.tool, 'save_note');
  await hub.result('u', { sessionId: STATE.sessionId, id: polled.command.id, ok: true, status: 'completed' });
  assert.equal((await call).ok, true);
});

test('a command the AI app gave up on before the phone took it never runs', async t => {
  const store = await sharedStore();
  const hub = new DeviceHub({ store });
  t.after(() => hub.close());
  await hub.poll('u', 'dev-1', STATE);
  const gaveUp = new AbortController();
  const call = hub.run('u', 'save_note', { text: 'x' }, '메모', 5, 'chatgpt', gaveUp.signal);
  await settle();
  gaveUp.abort();
  await assert.rejects(call, /cancelled/);
  assert.equal((await hub.poll('u', 'dev-1', STATE)).command, null);

  // A command the phone already took still runs and reports.
  const leftLate = new AbortController();
  const taken = hub.run('u', 'save_note', { text: 'y' }, '메모', 5, 'chatgpt', leftLate.signal);
  await settle();
  const polled = await hub.poll('u', 'dev-1', STATE);
  assert.equal(polled.command.tool, 'save_note');
  leftLate.abort();
  await settle();
  await hub.result('u', { sessionId: STATE.sessionId, id: polled.command.id, ok: true, status: 'completed' });
  assert.equal((await taken).ok, true);
});

test('a call cancelled while its command is being checked or stored is never queued', async t => {
  const store = await sharedStore();
  const hub = new DeviceHub({ store });
  t.after(() => hub.close());
  await hub.poll('u', 'dev-1', STATE);
  const gaveUp = new AbortController();
  const call = hub.run('u', 'save_note', { text: 'x' }, '메모', 5, 'chatgpt', gaveUp.signal);
  gaveUp.abort(); // during the store reads, before any abort listener exists
  await assert.rejects(call, /cancelled/);
  await settle();
  assert.equal((await hub.poll('u', 'dev-1', STATE)).command, null);
});

test('a notifications/cancelled sent in a later POST ends the waiting tool call and drops its command', async t => {
  const { call } = await start(t);
  const s = await connectClaude(call, 'firebase-id-token-a');
  await call('/device/catalog', { token: s.device, json: { tools: CATALOG } });
  await call('/device/poll', { token: s.device, json: { ...STATE_C, appActive: false } });
  const pending = call('/mcp', { token: s.access, json: { jsonrpc: '2.0', id: 7, method: 'tools/call',
    params: { name: 'save_note', arguments: { text: 'x', user_request: '메모' } } } }).then(r => r.json());
  await settle(); await settle();
  const cancelled = await call('/mcp', { token: s.access, json: { jsonrpc: '2.0', method: 'notifications/cancelled', params: { requestId: 7 } } });
  assert.ok(cancelled.status < 300);
  const result = await pending;
  assert.match(JSON.stringify(result), /cancelled/);
  assert.equal((await (await call('/device/poll', { token: s.device, json: { ...STATE_C, appActive: false } })).json()).command, null);
});

test('a cancellation from one AI app connection never cancels another connection\'s call with the same id', async t => {
  const { call } = await start(t);
  const claude = await connectClaude(call, 'firebase-id-token-a');
  const reg = await (await call('/device/pairing-code', { token: claude.device, json: {} })).json();
  const chatgpt = await connectClaude(call, null, { callback: CHATGPT_CALLBACK, reg: { deviceToken: claude.device, pairingCode: reg.pairingCode } });
  await call('/device/catalog', { token: claude.device, json: { tools: CATALOG } });
  await call('/device/poll', { token: claude.device, json: { ...STATE_C, appActive: false } });
  const toolCall = text => ({ jsonrpc: '2.0', id: 7, method: 'tools/call', params: { name: 'save_note', arguments: { text, user_request: '메모' } } });
  const fromClaude = call('/mcp', { token: claude.access, json: toolCall('a') }).then(r => r.json());
  await settle(); await settle();
  const fromChatGPT = call('/mcp', { token: chatgpt.access, json: toolCall('b') }).then(r => r.json());
  await settle(); await settle();
  // ChatGPT cancels its id 7: only its call ends.
  await call('/mcp', { token: chatgpt.access, json: { jsonrpc: '2.0', method: 'notifications/cancelled', params: { requestId: 7 } } });
  assert.match(JSON.stringify(await fromChatGPT), /cancelled/);
  const polled = await (await call('/device/poll', { token: claude.device, json: { ...STATE_C, appActive: false, waitForCommand: true } })).json();
  assert.equal(polled.command?.service, 'claude');
  await call('/device/result', { token: claude.device, json: { sessionId: STATE_C.sessionId, id: polled.command.id, ok: true, status: 'completed' } });
  assert.equal((await fromClaude).result.isError, undefined);
});

// #436: a closed phone app is woken by push and the AI app's conversation goes on.

const PUSH_TOKEN = 'ab'.repeat(32);
const fakePusher = () => ({ sent: [], async send(uid, kind, { service } = {}) { this.sent.push({ uid, kind, service }); return true; } });
const WAKE = { wakeCallMs: 300, alertAfterMs: 50, followUpMs: 300 };

test('push tokens are validated and stored per account', async t => {
  const { call } = await start(t, { pusher: fakePusher() });
  const s = await connectClaude(call, 'firebase-id-token-a');
  assert.equal((await call('/device/push-token', { token: s.device, json: { token: 'xyz', environment: 'production' } })).status, 400);
  assert.equal((await call('/device/push-token', { token: s.device, json: { token: PUSH_TOKEN, environment: 'moon' } })).status, 400);
  const ok = await (await call('/device/push-token', { token: s.device, json: { token: PUSH_TOKEN, environment: 'sandbox' } })).json();
  assert.equal(ok.pushEnabled, true);
  assert.equal((await call('/device/push-token', { token: 'not-a-device-token-000', json: { token: PUSH_TOKEN, environment: 'sandbox' } })).status, 401);
});

test('a closed phone is woken: the call answers waiting_for_app and tanoci_result brings the result', async t => {
  const pusher = fakePusher();
  const { call } = await start(t, { pusher, hubOptions: WAKE });
  const s = await connectClaude(call, 'firebase-id-token-a');
  await call('/device/catalog', { token: s.device, json: { tools: CATALOG } });
  await call('/device/push-token', { token: s.device, json: { token: PUSH_TOKEN, environment: 'production' } });
  const list = await rpc(call, s.access, 'tools/list');
  assert.ok(list.result.tools.some(x => x.name === 'tanoci_result'));
  const status = await rpc(call, s.access, 'tools/call', { name: 'tanoci_status', arguments: {} });
  assert.match(status.result.content[0].text, /알림을 보내고/);

  const first = await rpc(call, s.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모해 줘' } });
  assert.equal(first.result.isError, undefined);
  const text = first.result.content[0].text;
  assert.match(text, /waiting_for_app/);
  assert.match(text, /알림을 눌러/);
  const requestId = /request_id "([0-9a-f-]{36})"/.exec(text)[1];
  assert.deepEqual(pusher.sent.map(x => x.kind), ['background', 'alert']);
  assert.equal(pusher.sent[1].service, 'claude');

  // The user taps the notification: the app starts with a new session and takes the request.
  const sessionId = 'session-0000000000000000new1';
  const state = { sessionId, allowed: true, glassesConnected: false, appActive: true };
  const polled = await (await call('/device/poll', { token: s.device, json: state })).json();
  assert.equal(polled.command.id, requestId);
  assert.equal(polled.command.tool, 'save_note');
  assert.equal((await call('/device/result', { token: s.device, json: { sessionId, id: requestId, ok: true, status: 'completed', message: '메모했어요.' } })).status, 200);

  const result = await rpc(call, s.access, 'tools/call', { name: 'tanoci_result', arguments: { request_id: requestId } });
  assert.equal(result.result.isError, undefined);
  assert.match(result.result.content[0].text, /메모했어요/);
  // Handed out once.
  const again = await rpc(call, s.access, 'tools/call', { name: 'tanoci_result', arguments: { request_id: requestId } });
  assert.match(again.result.content[0].text, /unknown_request/);
});

test('calling the same tool again while it waits for the notification reuses that request instead of running it twice (#442)', async t => {
  const pusher = fakePusher();
  const { call } = await start(t, { pusher, hubOptions: WAKE });
  const s = await connectClaude(call, 'firebase-id-token-a');
  await call('/device/catalog', { token: s.device, json: { tools: CATALOG } });
  await call('/device/push-token', { token: s.device, json: { token: PUSH_TOKEN, environment: 'production' } });
  const ask = (text, request) => rpc(call, s.access, 'tools/call', { name: 'save_note', arguments: { text, user_request: request } });
  const idOf = r => /request_id "([0-9a-f-]{36})"/.exec(r.result.content[0].text)[1];

  const first = idOf(await ask('x', '메모해 줘'));
  // Still waiting: the same call answers with the same request.
  assert.equal(idOf(await ask('x', '메모해 줘')), first);
  // Other words are another request.
  const other = idOf(await ask('x', '다른 메모해 줘'));
  assert.notEqual(other, first);

  const sessionId = 'session-0000000000000000new3';
  const state = { sessionId, allowed: true, glassesConnected: false, appActive: true };
  const polled = await (await call('/device/poll', { token: s.device, json: state })).json();
  assert.equal(polled.command.id, first);
  await call('/device/result', { token: s.device, json: { sessionId, id: first, ok: true, status: 'completed', message: '메모했어요.' } });
  // After the tap, calling the tool again (no tanoci_result) brings the result, and nothing new is queued.
  const again = await ask('x', '메모해 줘');
  assert.equal(again.result.isError, undefined);
  assert.match(again.result.content[0].text, /메모했어요/);
  const next = await (await call('/device/poll', { token: s.device, json: state })).json();
  assert.equal(next.command.id, other);
});

test('a woken phone that answers quickly returns the result in the same call, and other users cannot read it', async t => {
  const pusher = fakePusher();
  const { call } = await start(t, { pusher, hubOptions: { ...WAKE, wakeCallMs: 3_000 } });
  const a = await connectClaude(call, 'firebase-id-token-a');
  const b = await connectClaude(call, 'firebase-id-token-b');
  await call('/device/catalog', { token: a.device, json: { tools: CATALOG } });
  await call('/device/push-token', { token: a.device, json: { token: PUSH_TOKEN, environment: 'production' } });
  const pending = rpc(call, a.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모해 줘' } });
  const sessionId = 'session-0000000000000000new2';
  let polled;
  for (let i = 0; i < 20 && !polled?.command; i++) {
    polled = await (await call('/device/poll', { token: a.device, json: { sessionId, allowed: true, glassesConnected: false, appActive: false } })).json();
    if (!polled.command) await new Promise(r => setTimeout(r, 20));
  }
  const stranger = await rpc(call, b.access, 'tools/call', { name: 'tanoci_result', arguments: { request_id: polled.command.id } });
  assert.match(stranger.result.content[0].text, /unknown_request/);
  await call('/device/result', { token: a.device, json: { sessionId, id: polled.command.id, ok: true, status: 'completed', message: '바로 했어요.' } });
  const result = (await pending).result;
  assert.equal(result.isError, undefined);
  assert.match(result.content[0].text, /바로 했어요/);
  // Woken before the notification was due: only the silent push went out.
  assert.deepEqual(pusher.sent.map(x => x.kind), ['background']);
});

test('without a push token a closed phone still reports phone_offline', async t => {
  const { call } = await start(t, { pusher: fakePusher(), hubOptions: WAKE });
  const s = await connectClaude(call, 'firebase-id-token-a');
  await call('/device/catalog', { token: s.device, json: { tools: CATALOG } });
  const r = await rpc(call, s.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모해 줘' } });
  assert.equal(r.result.isError, true);
  assert.match(r.result.content[0].text, /phone_offline/);
});

test('APNs pushes are signed and a dead token is forgotten', async () => {
  const store = new MemoryStore();
  const { privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const requests = [];
  let status = 200;
  const pusher = new ApnsPusher({ store, keyP8: privateKey.export({ type: 'pkcs8', format: 'pem' }), keyId: 'KEY1234567', teamId: 'TEAM123456',
    topic: 'com.tanosi.glassapp', request: async (host, path, headers, body) => { requests.push({ host, path, headers, body: JSON.parse(body) }); return { status, body: status === 200 ? '' : '{"reason":"Unregistered"}' }; } });
  assert.equal(await pusher.send('u1', 'alert'), false); // no token yet
  await store.put('pushTokens', 'u1', { token: PUSH_TOKEN, environment: 'sandbox' });
  assert.equal(await pusher.send('u1', 'background'), true);
  assert.equal(await pusher.send('u1', 'alert', { service: 'chatgpt' }), true);
  assert.equal(requests[0].host, 'https://api.sandbox.push.apple.com');
  assert.equal(requests[0].path, `/3/device/${PUSH_TOKEN}`);
  assert.equal(requests[0].headers['apns-push-type'], 'background');
  assert.equal(requests[0].body.aps['content-available'], 1);
  assert.equal(requests[1].headers['apns-push-type'], 'alert');
  assert.match(requests[1].body.aps.alert.title, /ChatGPT/);
  assert.match(requests[1].headers.authorization, /^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
  status = 410;
  assert.equal(await pusher.send('u1', 'background'), false);
  assert.equal(await store.get('pushTokens', 'u1'), null);
});

// ---- Gemini next to Claude and ChatGPT (#438) ----

const GEMINI_CALLBACK = 'https://oauth-redirect.googleusercontent.com/r/user_bound_custom-mcp-e338ffebd48d1d4b128f6acb';
/** What Gemini registers: three Google redirect hosts, each with /r/ and /a/ (seen 2026-12-21). */
const GEMINI_CALLBACKS = ['oauth-redirect-sandbox', 'oauth-redirect-test', 'oauth-redirect'].flatMap(h =>
  ['r', 'a'].map(p => `https://${h}.googleusercontent.com/${p}/user_bound_custom-mcp-e338ffebd48d1d4b128f6acb`));

test('Gemini callbacks register as Gemini, and only its exact host and /r/ path are accepted', async t => {
  const { call } = await start(t);
  const r = await call('/register', { json: { redirect_uris: [GEMINI_CALLBACK] } });
  assert.equal(r.status, 201);
  assert.equal((await r.json()).client_name, 'Gemini');
  const all = await call('/register', { json: { redirect_uris: GEMINI_CALLBACKS, client_name: 'Gemini' } });
  assert.equal(all.status, 201);
  assert.deepEqual((await all.json()).redirect_uris, GEMINI_CALLBACKS);
  // Other googleusercontent.com hosts hold content anyone can upload: never a callback.
  for (const uri of ['https://googleusercontent.com/r/x', 'https://evil.googleusercontent.com/r/x',
    'https://x.oauth-redirect.googleusercontent.com/r/x', 'https://oauth-redirect.googleusercontent.com/other/x',
    'https://x.oauth-redirect-test.googleusercontent.com/a/x', 'https://oauth-redirect-sandbox.googleusercontent.com/b/x',
    'https://oauth-redirect-evil.googleusercontent.com/r/x',
    'http://oauth-redirect.googleusercontent.com/r/x']) {
    assert.equal((await call('/register', { json: { redirect_uris: [uri] } })).status, 400, uri);
  }
  assert.equal((await call('/register', { json: { redirect_uris: [GEMINI_CALLBACK, CALLBACK] } })).status, 400);
  assert.equal((await call('/register', { json: { redirect_uris: [GEMINI_CALLBACK, CHATGPT_CALLBACK] } })).status, 400);
  const reg = await (await call('/device/register', { token: 'firebase-id-token-a', json: {} })).json();
  assert.equal(reg.geminiLinked, false);
  assert.equal(reg.geminiLinkedBefore, false);
  const client = await (await call('/register', { json: { redirect_uris: [GEMINI_CALLBACK] } })).json();
  const params = { response_type: 'code', client_id: client.client_id, redirect_uri: GEMINI_CALLBACK, code_challenge: s256('w'.repeat(50)), code_challenge_method: 'S256' };
  const page = await (await call('/authorize?' + new URLSearchParams(params), { method: 'GET' })).text();
  assert.match(page, /Gemini 연결하기/);
});

test('Claude, ChatGPT and Gemini stay linked side by side; Gemini commands, switch and unlink are its own', async t => {
  const { call } = await start(t);
  const claude = await connectClaude(call, 'firebase-id-token-a');
  const code1 = await (await call('/device/pairing-code', { token: claude.device, json: {} })).json();
  const chatgpt = await connectClaude(call, null, { callback: CHATGPT_CALLBACK, reg: { deviceToken: claude.device, pairingCode: code1.pairingCode } });
  const code2 = await (await call('/device/pairing-code', { token: claude.device, json: {} })).json();
  const gemini = await connectClaude(call, null, { callback: GEMINI_CALLBACK, clientName: undefined,
    reg: { deviceToken: claude.device, pairingCode: code2.pairingCode } });
  await call('/device/catalog', { token: claude.device, json: { tools: CATALOG } });
  const links = await (await call('/device/poll', { token: claude.device, json: STATE_C })).json();
  assert.equal(links.claudeLinked, true);
  assert.equal(links.chatgptLinked, true);
  assert.equal(links.geminiLinked, true);

  // Gemini sees the same tools as Claude.
  const names = list => list.result.tools.map(x => x.name).sort();
  const geminiTools = await rpc(call, gemini.access, 'tools/list');
  const claudeTools = await rpc(call, claude.access, 'tools/list');
  assert.deepEqual(names(geminiTools), names(claudeTools));
  // Gemini's function schemas have no additionalProperties; Claude's keep it.
  assert.ok(!JSON.stringify(geminiTools.result.tools).includes('additionalProperties'));
  assert.ok(JSON.stringify(claudeTools.result.tools).includes('additionalProperties'));
  // Gemini refuses objects without properties, so even tanoci_status has one.
  assert.ok(geminiTools.result.tools.every(t => Object.keys(t.inputSchema.properties).length > 0));
  assert.ok(geminiTools.result.tools.every(t => t.description.startsWith('[타노시(TANOCI)')));
  assert.ok(geminiTools.result.tools.filter(t => !t.name.startsWith('tanoci_')).every(t => t.inputSchema.required.includes('user_request')));

  // An app that does not list Gemini (it has no Gemini switch yet) refuses its requests.
  const noGemini = { ...STATE_C, services: ['claude', 'chatgpt'] };
  await call('/device/poll', { token: claude.device, json: noGemini });
  const refused = await rpc(call, gemini.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모' } });
  assert.equal(refused.result.isError, true);
  assert.match(refused.result.content[0].text, /'Gemini 요청 받기'/);

  const all = { ...STATE_C, services: ['claude', 'chatgpt', 'gemini'] };
  await call('/device/poll', { token: claude.device, json: all });
  const pending = rpc(call, gemini.access, 'tools/call', { name: 'save_note', arguments: { text: 'y', user_request: '메모해 줘' } });
  const polled = await (await call('/device/poll', { token: claude.device, json: { ...all, waitForCommand: true } })).json();
  assert.equal(polled.command.service, 'gemini');
  await call('/device/result', { token: claude.device, json: { sessionId: STATE_C.sessionId, id: polled.command.id, ok: true, status: 'completed', message: '메모했어요.' } });
  assert.match((await pending).result.content[0].text, /메모했어요/);

  // Unlinking Gemini keeps Claude and ChatGPT.
  const unlinked = await (await call('/device/unlink', { token: claude.device, json: { service: 'gemini' } })).json();
  assert.deepEqual(unlinked, { claudeLinked: true, chatgptLinked: true, geminiLinked: false,
    claudeLinkedBefore: true, chatgptLinkedBefore: true, geminiLinkedBefore: true });
  assert.equal((await call('/mcp', { token: gemini.access, json: { jsonrpc: '2.0', id: 1, method: 'tools/list' } })).status, 401);
  assert.equal((await call('/token', { form: { grant_type: 'refresh_token', refresh_token: gemini.refresh } })).status, 400);
  assert.equal((await call('/mcp', { token: chatgpt.access, json: { jsonrpc: '2.0', id: 1, method: 'tools/list' } })).status, 200);
  assert.equal((await call('/mcp', { token: claude.access, json: { jsonrpc: '2.0', id: 1, method: 'tools/list' } })).status, 200);
});

test('a closed phone is woken for a Gemini request, and the notification names Gemini', async t => {
  const pusher = fakePusher();
  const { call } = await start(t, { pusher, hubOptions: WAKE });
  const reg = await (await call('/device/register', { token: 'firebase-id-token-a', json: {} })).json();
  const gemini = await connectClaude(call, null, { callback: GEMINI_CALLBACK, reg });
  await call('/device/catalog', { token: gemini.device, json: { tools: CATALOG } });
  await call('/device/push-token', { token: gemini.device, json: { token: PUSH_TOKEN, environment: 'production' } });
  const first = await rpc(call, gemini.access, 'tools/call', { name: 'save_note', arguments: { text: 'x', user_request: '메모해 줘' } });
  assert.match(first.result.content[0].text, /Gemini 요청을 이어서/);
  assert.deepEqual(pusher.sent.map(x => [x.kind, x.service]), [['background', 'gemini'], ['alert', 'gemini']]);
});

test('Gemini as it really connects: six callbacks, a 1,200-character state and the resource reach the callback', async t => {
  const { call } = await start(t);
  const reg = await (await call('/device/register', { token: 'firebase-id-token-a', json: {} })).json();
  const client = await (await call('/register', { json: { redirect_uris: GEMINI_CALLBACKS, client_name: 'Gemini' } })).json();
  const state = 'AMskz5' + 'x'.repeat(1182);
  const params = { response_type: 'code', client_id: client.client_id, redirect_uri: GEMINI_CALLBACK,
    resource: 'http://localhost/mcp', code_challenge: s256('w'.repeat(50)), code_challenge_method: 'S256', state };
  const page = await call('/authorize?' + new URLSearchParams(params), { method: 'GET' });
  assert.equal(page.status, 200);
  const approved = await call('/authorize', { form: { ...params, code: reg.pairingCode }, headers: { Origin: 'null' } });
  assert.equal(approved.status, 302);
  const back = new URL(approved.headers.get('location'));
  assert.equal(back.origin + back.pathname, GEMINI_CALLBACK);
  assert.equal(back.searchParams.get('state'), state);
  // The client id may come in a Basic header instead of the body.
  const tok = await call('/token', { form: { grant_type: 'authorization_code', code: back.searchParams.get('code'),
    redirect_uri: GEMINI_CALLBACK, code_verifier: 'w'.repeat(50) },
    headers: { Authorization: 'Basic ' + Buffer.from(encodeURIComponent(client.client_id) + ':').toString('base64') } });
  assert.equal(tok.status, 200);
  assert.ok((await tok.json()).access_token);
  assert.equal((await call('/authorize?' + new URLSearchParams({ ...params, state: 'x'.repeat(4097) }), { method: 'GET' })).status, 400);
});

test('ChatGPT sees the Korean name 타노시 first in every tool description, for voice (Live); Claude does not (#442)', async t => {
  const { call } = await start(t);
  const claude = await connectClaude(call, 'firebase-id-token-a');
  const reg = await (await call('/device/pairing-code', { token: claude.device, json: {} })).json();
  const chatgpt = await connectClaude(call, null, { callback: CHATGPT_CALLBACK, clientName: 'ChatGPT', reg: { ...claude.reg, pairingCode: reg.pairingCode } });
  await call('/device/catalog', { token: claude.device, json: { tools: CATALOG } });
  const forChatGPT = (await rpc(call, chatgpt.access, 'tools/list')).result.tools.filter(x => !x.name.startsWith('tanoci_'));
  assert.ok(forChatGPT.length > 0);
  for (const tool of forChatGPT) assert.match(tool.description, /^\[타노시\(TANOCI\)/);
  const forClaude = (await rpc(call, claude.access, 'tools/list')).result.tools;
  assert.ok(forClaude.every(x => !x.description.startsWith('[타노시')));
});
