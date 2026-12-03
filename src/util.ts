import http from 'node:http';
import crypto from 'node:crypto';
import { CORS_ORIGIN } from './config';

export type Req = http.IncomingMessage;
export type Res = http.ServerResponse;

export const cors: Record<string, string> = {
  'Access-Control-Allow-Origin': CORS_ORIGIN,
  'Access-Control-Allow-Headers': 'Content-Type, Authorization',
  'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS',
  'Access-Control-Allow-Private-Network': 'true',
  'Access-Control-Max-Age': '86400',
  'Access-Control-Expose-Headers': 'Content-Disposition, Content-Length, X-Nus-Model'
};

export function send(res: Res, code: number, obj: unknown, extra: Record<string, string> = {}): void {
  if (res.headersSent) return;
  res.writeHead(code, { ...cors, 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', ...extra });
  res.end(JSON.stringify(obj));
}

export function readBody(req: Req, limit = 30e6): Promise<any> {
  return new Promise(ok => {
    let b = '';
    req.on('data', c => { b += c; if (b.length > limit) req.destroy(); });
    req.on('end', () => { try { ok(JSON.parse(b || '{}')); } catch { ok({}); } });
    req.on('error', () => ok({}));
  });
}

export const safeEq = (a: string, b: string): boolean => {
  const x = crypto.createHash('sha256').update(String(a)).digest();
  const y = crypto.createHash('sha256').update(String(b)).digest();
  return crypto.timingSafeEqual(x, y);
};

export const bearer = (req: Req): string => String(req.headers.authorization || '').replace(/^Bearer\s+/i, '');
export const stripAnsi = (s: string): string =>
  String(s).replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '').replace(/\x1b\][^\x07]*\x07/g, '');
export const mask = (k: string): string => (k.length <= 8 ? '••••' : k.slice(0, 3) + '…' + k.slice(-4));
export const today = (): string => new Date().toISOString().slice(0, 10);
export const errMsg = (e: unknown): string => (e instanceof Error ? e.message : String(e));
export const isLoopback = (a?: string): boolean => !!a && /^(::1|127\.\d+\.\d+\.\d+|::ffff:127\.\d+\.\d+\.\d+)$/.test(a);
