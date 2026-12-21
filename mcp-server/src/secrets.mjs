import { createHash, randomBytes, randomInt, timingSafeEqual } from 'node:crypto';

export const randomToken = () => randomBytes(32).toString('base64url');
export const hashSecret = value => createHash('sha256').update(String(value)).digest('base64url');
export const pairingCode = () => String(randomInt(0, 1_000_000)).padStart(6, '0');
export const s256 = verifier => createHash('sha256').update(verifier).digest('base64url');

export function safeEqual(a, b) {
  const x = createHash('sha256').update(String(a)).digest();
  const y = createHash('sha256').update(String(b)).digest();
  return timingSafeEqual(x, y);
}

export function bearer(req) {
  const header = req.headers.authorization;
  // The scheme name is case-insensitive (RFC 9110); the token itself is kept as sent.
  const match = typeof header === 'string' ? /^bearer +(.+)$/i.exec(header) : null;
  if (!match) return null;
  const token = match[1].trim();
  return token.length >= 16 && token.length <= 4096 ? token : null;
}
