import http2 from 'node:http2';
import { createPrivateKey, sign } from 'node:crypto';
import { SERVICE_NAMES } from './oauth.mjs';

// Wakes the user's TANOCI phone app through Apple Push Notification service (#436), so a Claude or ChatGPT request
// made while the app is closed or paused is not lost. The phone sends its APNs device token to `/device/push-token`.
// - `background`: a silent push. iOS wakes (or relaunches) TANOCI in the background for about 30 s to take the request.
//   iOS does not deliver it to an app the user swiped away, and limits how often it is delivered.
// - `alert`: a visible notification. Tapping it opens TANOCI, which then takes and runs the request.

const HOSTS = { production: 'https://api.push.apple.com', sandbox: 'https://api.sandbox.push.apple.com' };
const TOKEN = /^[0-9a-f]{64,200}$/;
/** Apple accepts a provider token for one hour; it is renewed well before. */
const JWT_REUSE_MS = 40 * 60 * 1000;

export const isPushToken = value => typeof value === 'string' && TOKEN.test(value);
export const PUSH_ENVIRONMENTS = Object.keys(HOSTS);

export class ApnsPusher {
  /** `keyP8`: the APNs auth key file's text. `topic`: the app's bundle id. */
  constructor({ store, keyP8, keyId, teamId, topic, now = Date.now, request }) {
    if (!store || !keyP8 || !keyId || !teamId || !topic) throw new Error('ApnsPusher needs store, keyP8, keyId, teamId and topic');
    this.store = store; this.keyId = keyId; this.teamId = teamId; this.topic = topic; this.now = now;
    this.key = createPrivateKey(keyP8.replace(/\\n/g, '\n'));
    this.sessions = new Map();
    // Tests replace the HTTP/2 request.
    this.request = request ?? ((host, path, headers, body) => this.#send(host, path, headers, body));
  }

  #jwt() {
    if (this.cached && this.now() - this.cached.at < JWT_REUSE_MS) return this.cached.token;
    const part = value => Buffer.from(JSON.stringify(value)).toString('base64url');
    const unsigned = `${part({ alg: 'ES256', kid: this.keyId })}.${part({ iss: this.teamId, iat: Math.floor(this.now() / 1000) })}`;
    const signature = sign('sha256', Buffer.from(unsigned), { key: this.key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
    this.cached = { token: `${unsigned}.${signature}`, at: this.now() };
    return this.cached.token;
  }

  #session(host) {
    let session = this.sessions.get(host);
    if (!session || session.closed || session.destroyed) {
      session = http2.connect(host);
      session.on('error', () => this.sessions.delete(host));
      session.on('close', () => this.sessions.delete(host));
      // An idle connection must not keep the process alive on shutdown.
      session.unref();
      this.sessions.set(host, session);
    }
    return session;
  }

  #send(host, path, headers, body) {
    return new Promise((resolve, reject) => {
      const req = this.#session(host).request({ ':method': 'POST', ':path': path, ...headers });
      let status = 0; let text = '';
      req.setTimeout(10_000, () => req.close(http2.constants.NGHTTP2_CANCEL));
      req.on('response', h => { status = h[':status']; });
      req.on('data', chunk => { text += chunk; });
      req.on('end', () => resolve({ status, body: text }));
      req.on('error', reject);
      req.end(body);
    });
  }

  /**
   * Sends one push to the user's phone. Resolves true when Apple accepted it. Never throws: a failed push only means
   * the request waits for the phone the usual way.
   */
  async send(uid, kind, { service = 'claude' } = {}) {
    try {
      const record = await this.store.get('pushTokens', uid);
      if (!record || !isPushToken(record.token)) return false;
      const host = HOSTS[record.environment] ?? HOSTS.production;
      const alert = kind === 'alert';
      const name = SERVICE_NAMES[service] ?? 'Claude';
      const payload = alert
        ? { aps: { alert: { title: `${name} 요청이 도착했어요`, body: '눌러서 TANOCI를 열면 요청을 이어서 실행해요.' }, sound: 'default' }, tanoci: 'bridge' }
        : { aps: { 'content-available': 1 }, tanoci: 'bridge' };
      const headers = {
        authorization: `bearer ${this.#jwt()}`, 'apns-topic': this.topic,
        'apns-push-type': alert ? 'alert' : 'background', 'apns-priority': alert ? '10' : '5',
        'apns-expiration': String(Math.floor(this.now() / 1000) + 600),
        // A newer TANOCI request notification replaces an older one instead of piling up.
        ...(alert ? { 'apns-collapse-id': 'tanoci-bridge' } : {}),
      };
      const reply = await this.request(host, `/3/device/${record.token}`, headers, JSON.stringify(payload));
      if (reply.status === 200) return true;
      let reason = '';
      try { reason = JSON.parse(reply.body || '{}').reason ?? ''; } catch {}
      console.log(JSON.stringify({ event: 'push_failed', kind, status: reply.status, reason }));
      // The token no longer belongs to an installed app: forget it (only if the phone did not send a new one meanwhile).
      if (reply.status === 410 || reason === 'BadDeviceToken' || reason === 'Unregistered') {
        await this.store.transact(async tx => {
          const current = await tx.get('pushTokens', uid);
          if (current?.token === record.token) tx.delete('pushTokens', uid);
        });
      }
      return false;
    } catch (e) {
      console.log(JSON.stringify({ event: 'push_failed', kind, error: e.message }));
      return false;
    }
  }

  close() { for (const session of this.sessions.values()) session.close(); this.sessions.clear(); }
}
