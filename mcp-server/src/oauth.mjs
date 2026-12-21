import { hashSecret, randomToken, s256 } from './secrets.mjs';
import { serviceOf } from './hub.mjs';

// OAuth 2.1 authorization server for the Claude, ChatGPT and Gemini custom connectors.
// The user proves who they are by typing the 6-digit code that their signed-in TANOCI app shows.
// Each service has its own link generation, so the user can connect several and unlink one without the others.
// Clients, codes and tokens written before ChatGPT was added have no `service`: they are Claude's.

export const ACCESS_TTL_MS = 60 * 60 * 1000;
export const REFRESH_TTL_MS = 60 * 24 * 60 * 60 * 1000;
const CODE_TTL_MS = 5 * 60 * 1000;
const ATTEMPT_WINDOW_MS = 10 * 60 * 1000;
const MAX_ATTEMPTS = 10;

export const SERVICE_NAMES = { claude: 'Claude', chatgpt: 'ChatGPT', gemini: 'Gemini' };
const CHATGPT_HOSTS = ['chatgpt.com', 'openai.com'];
/**
 * Gemini's callbacks (#438): https://oauth-redirect.googleusercontent.com/r/user_bound_custom-mcp-<id>, one per user.
 * Gemini registers six at once: Google's three OAuth redirect hosts (production, -sandbox, -test), each with /r/ and
 * /a/ (seen 2026-12-21). Only these exact hosts and paths are Gemini's. Other googleusercontent.com hosts serve
 * content anyone can upload, so neither the parent domain nor a subdomain of these hosts is ever accepted.
 */
export const GEMINI_REDIRECT_HOSTS = ['oauth-redirect.googleusercontent.com', 'oauth-redirect-sandbox.googleusercontent.com',
  'oauth-redirect-test.googleusercontent.com'];
const nearGeminiHost = hostname => GEMINI_REDIRECT_HOSTS.some(h => hostname === h || hostname.endsWith('.' + h));
const isGeminiRedirect = u => GEMINI_REDIRECT_HOSTS.includes(u.hostname) && /^\/[ra]\//.test(u.pathname);
const hostIn = (hostname, hosts) => hosts.some(h => hostname === h || hostname.endsWith('.' + h));

/** The service a client's callback belongs to. Anything that is not ChatGPT or Gemini (Claude, a local test client) counts as Claude. */
export function serviceForRedirect(uri) {
  try {
    const u = new URL(uri);
    return isGeminiRedirect(u) ? 'gemini' : hostIn(u.hostname, CHATGPT_HOSTS) ? 'chatgpt' : 'claude';
  } catch { return 'claude'; }
}
/** The `links/{uid}` field that holds a service's generation. Claude keeps the original `gen`, so its links survive. */
const genField = service => service === 'claude' ? 'gen' : `${service}Gen`;
/**
 * The `links/{uid}` field that says the user connected that service at least once. The connector (a ChatGPT plugin, a
 * Claude or Gemini custom connector) stays in the user's AI app after an unlink, so the phone then asks to reconnect
 * it, not to add a new one.
 */
const everField = service => `${service}Ever`;

export function metadata(origin) {
  return {
    resource: { resource: origin + '/mcp', authorization_servers: [origin], bearer_methods_supported: ['header'],
      resource_name: 'TANOCI' },
    server: { issuer: origin, authorization_endpoint: origin + '/authorize', token_endpoint: origin + '/token',
      registration_endpoint: origin + '/register', revocation_endpoint: origin + '/revoke',
      response_types_supported: ['code'], grant_types_supported: ['authorization_code', 'refresh_token'],
      code_challenge_methods_supported: ['S256'], token_endpoint_auth_methods_supported: ['none'],
      scopes_supported: ['tanoci'] },
  };
}

/** A callback for the log: scheme, host and path, with long path parts masked. Never the query. */
function redirectShape(uri) {
  if (typeof uri !== 'string') return typeof uri;
  try {
    const u = new URL(uri);
    const path = u.pathname.split('/').map(p => p.length > 16 ? p.slice(0, 16) + '…' : p).join('/');
    return `${u.protocol}//${u.host}${path}${u.search ? '?…' : ''}${u.hash ? '#…' : ''}`;
  } catch { return 'invalid_url'; }
}

export function redirectAllowed(uri, allowedHosts) {
  let u;
  try { u = new URL(uri); } catch { return false; }
  if (u.hash || u.username || u.password) return false;
  if (u.protocol === 'http:') return u.hostname === 'localhost' || u.hostname === '127.0.0.1';
  if (u.protocol !== 'https:') return false;
  // Gemini's hosts are matched exactly, never by suffix (see GEMINI_REDIRECT_HOSTS).
  if (nearGeminiHost(u.hostname)) return isGeminiRedirect(u) && allowedHosts.includes(u.hostname);
  return hostIn(u.hostname, allowedHosts.filter(h => !GEMINI_REDIRECT_HOSTS.includes(h)));
}

const escape = s => String(s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);

export function authorizePage(params, { error, clientName, service = 'claude' } = {}) {
  const name = SERVICE_NAMES[service];
  const hidden = ['response_type', 'client_id', 'redirect_uri', 'code_challenge', 'code_challenge_method', 'state', 'scope', 'resource']
    .filter(k => params[k] !== undefined)
    .map(k => `<input type="hidden" name="${k}" value="${escape(params[k])}">`).join('');
  const host = (() => { try { return new URL(params.redirect_uri).host; } catch { return ''; } })();
  return `<!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>TANOCI 연결</title><style>
body{margin:0;font-family:-apple-system,system-ui,sans-serif;background:#f5f5f5;color:#111;display:flex;min-height:100vh;align-items:center;justify-content:center}
main{width:100%;max-width:400px;padding:24px;box-sizing:border-box}h1{font-size:28px;letter-spacing:-.5px;margin:0 0 8px}
p{color:#555;line-height:1.5;margin:0 0 20px}input[name=code]{width:100%;box-sizing:border-box;font-size:32px;letter-spacing:12px;text-align:center;padding:14px;border:1.5px solid #ccc;border-radius:16px;background:#fff}
button{margin-top:16px;width:100%;height:60px;border:0;border-radius:16px;background:#000;color:#fff;font-size:18px;font-weight:700}
.err{color:#d33;margin:12px 0 0}.small{font-size:13px;color:#888;margin-top:20px}</style></head><body><main>
<h1>TANOCI</h1><p>TANOCI 앱의 <b>AI 대화 → ${name} 연결하기</b>에 보이는 6자리 코드를 입력하세요.</p>
<form method="post" action="/authorize">${hidden}
<input name="code" inputmode="numeric" pattern="[0-9]{6}" maxlength="6" autocomplete="one-time-code" required autofocus aria-label="연결 코드">
${error ? `<p class="err">${escape(error)}</p>` : ''}
<button type="submit">연결하기</button></form>
<p class="small">${escape(clientName || name)}(${escape(host)})이 TANOCI 앱 기능을 사용하도록 허용합니다. TANOCI 앱에서 언제든 연결을 해제할 수 있어요.</p>
</main></body></html>`;
}

export class OAuthService {
  constructor({ store, origin, allowedRedirectHosts, now = Date.now }) {
    Object.assign(this, { store, origin, allowedRedirectHosts, now });
    this.attempts = new Map();
  }

  async register(body) {
    const uris = body?.redirect_uris;
    if (!Array.isArray(uris) || uris.length === 0 || uris.length > 10
      || !uris.every(u => typeof u === 'string' && u.length <= 500 && redirectAllowed(u, this.allowedRedirectHosts))) {
      // One line for operations: the shape of the callbacks an AI app asked for, so a new app's callback can be allowed.
      // Long path parts (per-user ids) are masked.
      console.log(JSON.stringify({ event: 'register_refused', count: Array.isArray(uris) ? uris.length : typeof uris,
        uris: Array.isArray(uris) ? uris.slice(0, 10).map(redirectShape) : undefined }));
      return { status: 400, body: { error: 'invalid_redirect_uri' } };
    }
    const service = serviceForRedirect(uris[0]);
    // One client belongs to one service, so its callbacks may not mix the hosts of different AI apps.
    if (!uris.every(u => serviceForRedirect(u) === service)) return { status: 400, body: { error: 'invalid_redirect_uri' } };
    const clientId = randomToken();
    const client = { redirectUris: uris, service, clientName: String(body.client_name ?? SERVICE_NAMES[service]).slice(0, 80), createdAt: this.now() };
    await this.store.put('clients', clientId, client);
    return { status: 201, body: { client_id: clientId, client_id_issued_at: Math.floor(this.now() / 1000), redirect_uris: uris,
      client_name: client.clientName, token_endpoint_auth_method: 'none', grant_types: ['authorization_code', 'refresh_token'],
      response_types: ['code'] } };
  }

  /** Checks the authorize request. Returns the client or an error description. */
  async checkAuthorize(p) {
    if (typeof p.client_id !== 'string' || p.client_id.length > 100) return { error: 'invalid_client' };
    const client = await this.store.get('clients', p.client_id);
    if (!client) return { error: 'invalid_client' };
    if (typeof p.redirect_uri !== 'string' || !client.redirectUris.includes(p.redirect_uri)) return { error: 'invalid_redirect_uri' };
    if (p.response_type === undefined) return { error: 'invalid_request', redirect: true };
    if (p.response_type !== 'code') return { error: 'unsupported_response_type', redirect: true };
    // An S256 challenge is a base64url SHA-256: always 43 characters. Anything else could never be exchanged.
    if (p.code_challenge_method !== 'S256' || typeof p.code_challenge !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(p.code_challenge)) {
      return { error: 'invalid_request', redirect: true };
    }
    if (p.resource !== undefined && p.resource !== this.origin + '/mcp' && p.resource !== this.origin) return { error: 'invalid_target', redirect: true };
    // Gemini's state is about 1,200 characters (seen 2026-12-21), so the cap only stops abuse.
    if (p.state !== undefined && String(p.state).length > 4096) return { error: 'invalid_request' };
    return { client };
  }

  limited(ip) {
    const now = this.now();
    const entry = this.attempts.get(ip);
    if (!entry || entry.resetAt <= now) { this.attempts.set(ip, { count: 1, resetAt: now + ATTEMPT_WINDOW_MS }); return false; }
    entry.count += 1;
    if (this.attempts.size > 10_000) for (const [k, v] of this.attempts) if (v.resetAt <= now) this.attempts.delete(k);
    return entry.count > MAX_ATTEMPTS;
  }

  /** Exchanges a pairing code for an authorization code bound to that user, in one step: if storing the code fails, the pairing code survives. */
  async approve(p, code, service = 'claude') {
    if (typeof code !== 'string' || !/^[0-9]{6}$/.test(code)) return { error: '6자리 숫자를 입력해 주세요.' };
    const pairingId = hashSecret(code);
    const authCode = randomToken();
    const uid = await this.store.transact(async tx => {
      const pairing = await tx.get('pairing', pairingId);
      if (!pairing || pairing.expiresAt <= this.now()) return null;
      const link = (await tx.get('links', pairing.uid)) ?? {};
      const gen = link[genField(service)] ?? 0;
      tx.delete('pairing', pairingId);
      if (!link[everField(service)]) tx.put('links', pairing.uid, { ...link, [everField(service)]: true });
      tx.put('codes', hashSecret(authCode), { uid: pairing.uid, service, gen, clientId: p.client_id, redirectUri: p.redirect_uri,
        codeChallenge: p.code_challenge, expiresAt: this.now() + CODE_TTL_MS });
      return pairing.uid;
    });
    if (!uid) return { error: '코드가 맞지 않거나 만료됐어요. 앱에서 새 코드를 받아 주세요.' };
    const url = new URL(p.redirect_uri);
    url.searchParams.set('code', authCode);
    if (p.state !== undefined) url.searchParams.set('state', p.state);
    return { location: url.toString(), uid };
  }

  /** Writes a new token pair inside a transaction. `gen` ties them to the current link, so an unlink invalidates them. */
  #issue(tx, uid, clientId, gen, service) {
    const access = randomToken(), refresh = randomToken();
    const now = this.now();
    tx.put('tokens', hashSecret(access), { kind: 'access', uid, service, clientId, gen, expiresAt: now + ACCESS_TTL_MS });
    tx.put('tokens', hashSecret(refresh), { kind: 'refresh', uid, service, clientId, gen, expiresAt: now + REFRESH_TTL_MS });
    return { access_token: access, token_type: 'Bearer', expires_in: ACCESS_TTL_MS / 1000, refresh_token: refresh, scope: 'tanoci' };
  }

  async token(p) {
    const bad = (error, status = 400) => ({ status, body: { error } });
    if (p.grant_type === 'authorization_code') {
      if (typeof p.code !== 'string' || typeof p.code_verifier !== 'string' || !/^[A-Za-z0-9._~-]{43,128}$/.test(p.code_verifier)) return bad('invalid_request');
      const id = hashSecret(p.code);
      const issued = await this.store.transact(async tx => {
        const record = await tx.get('codes', id);
        if (!record) return null;
        const gen = await generation(tx, record.uid, serviceOf(record));
        tx.delete('codes', id); // one-time, even when the exchange is refused
        if (record.expiresAt <= this.now() || (record.gen ?? 0) !== gen) return null;
        if (record.clientId !== p.client_id || record.redirectUri !== p.redirect_uri || s256(p.code_verifier) !== record.codeChallenge) return null;
        return this.#issue(tx, record.uid, record.clientId, gen, serviceOf(record));
      });
      return issued ? { status: 200, body: issued } : bad('invalid_grant');
    }
    if (p.grant_type === 'refresh_token') {
      if (typeof p.refresh_token !== 'string') return bad('invalid_request');
      const id = hashSecret(p.refresh_token);
      // Reading the link generation in the same transaction as the rotation means an unlink either happens
      // before (the refresh is refused) or after (its token sweep deletes the new tokens).
      const issued = await this.store.transact(async tx => {
        const record = await tx.get('tokens', id);
        if (!record || record.kind !== 'refresh') return null;
        const gen = await generation(tx, record.uid, serviceOf(record));
        if (record.expiresAt <= this.now() || (record.gen ?? 0) !== gen) return null;
        if (p.client_id !== undefined && p.client_id !== record.clientId) return null;
        tx.delete('tokens', id);
        return this.#issue(tx, record.uid, record.clientId, gen, serviceOf(record));
      });
      return issued ? { status: 200, body: issued } : bad('invalid_grant');
    }
    return bad('unsupported_grant_type');
  }

  async revoke(p) {
    if (typeof p.token === 'string') await this.store.delete('tokens', hashSecret(p.token));
    return { status: 200, body: {} };
  }

  /** Returns the user and service for a valid access token from that service's current link. */
  async userFor(accessToken) {
    const record = await this.store.get('tokens', hashSecret(accessToken));
    if (!record || record.kind !== 'access' || record.expiresAt <= this.now()) return null;
    const service = serviceOf(record);
    return (record.gen ?? 0) === (await this.#gen(record.uid, service)) ? { uid: record.uid, service } : null;
  }

  /** True while the user has a live refresh token for the service. Only refresh tokens are read, so old access tokens never crowd them out. */
  async linked(uid, service = 'claude') {
    const gen = await this.#gen(uid, service);
    const tokens = await this.store.findWhere('tokens', { uid, kind: 'refresh' });
    return tokens.some(t => serviceOf(t) === service && (t.gen ?? 0) === gen && t.expiresAt > this.now());
  }

  /**
   * Ends the link: a new generation first (its tokens and codes are refused from then on), then removes that ended
   * generation's records only, so a connection approved right after the unlink is kept.
   */
  async unlink(uid, service = 'claude') {
    const ended = await this.store.transact(async tx => {
      const link = (await tx.get('links', uid)) ?? {};
      const gen = link[genField(service)] ?? 0;
      // The other service's generation is kept as it is.
      // An unlinked service was connected before, also for links made before this field existed.
      tx.put('links', uid, { ...link, [genField(service)]: gen + 1, [everField(service)]: true });
      return gen;
    });
    // Both services count generations from 0, so the same number can belong to the other service: delete only this one's.
    // Records with a service go in batches until none are left. Claude records written before ChatGPT was added have no
    // service and cannot be queried by it: they are found by generation and removed together (one pass; a record left
    // over is already refused, because its generation has ended).
    for (const name of ['tokens', 'codes']) {
      await this.store.deleteWhere(name, { uid, gen: ended, service });
      if (service !== 'claude') continue;
      const legacy = (await this.store.findWhere(name, { uid, gen: ended })).filter(r => r.service === undefined);
      await Promise.all(legacy.map(r => this.store.delete(name, r.id)));
    }
  }

  /** True once the user connected the service, even if it is unlinked now. */
  async linkedBefore(uid, service = 'claude') {
    return (await this.store.get('links', uid))?.[everField(service)] === true || this.linked(uid, service);
  }

  async #gen(uid, service) { return (await this.store.get('links', uid))?.[genField(service)] ?? 0; }
}

async function generation(tx, uid, service) { return (await tx.get('links', uid))?.[genField(service)] ?? 0; }
