// Sends the same requests to two servers and says where their answers differ. Over raw sockets, since `fetch` and `node:http` would tidy a path first, and hide
// what a server sends beside the answer.
import { connect } from 'node:net';

export interface Asked {
  method: string;
  target: string;
  headers?: [string, string][];
  body?: string;
}

export interface Answered {
  status: number;
  /** Sorted, with names in lower case, and without those of the connection and the clock. */
  headers: [string, string][];
  /** All that came after the head. Latin-1, so that each byte is one character. */
  body: string;
}

export interface Difference {
  asked: Asked;
  a: Answered;
  b: Answered;
}

/** Those say nothing of the page, and two servers may differ in them. */
const PASSED_OVER = new Set(['date', 'connection', 'keep-alive']);
const AT_ONCE = 16;
const LIMIT_MS = 20_000;

/** The bytes of a request that asks the server to close. */
export function written({ method, target, headers = [], body }: Asked, closes = true): Buffer {
  const lines = [`${method} ${target} HTTP/1.1`, 'Host: a.example', ...headers.map(([name, value]) => `${name}: ${value}`)];
  if (body !== undefined) lines.push(`Content-Length: ${Buffer.byteLength(body, 'latin1')}`);
  if (closes) lines.push('Connection: close');
  return Buffer.from(`${lines.join('\r\n')}\r\n\r\n${body ?? ''}`, 'latin1');
}

/** All that a server at `address`, `<host>:<port>`, sends for these bytes until it closes. */
export function sent(address: string, bytes: Uint8Array): Promise<Buffer> {
  const at = address.lastIndexOf(':');
  return new Promise((resolve, reject) => {
    const parts: Buffer[] = [];
    const socket = connect(Number(address.slice(at + 1)), address.slice(0, at), () => socket.write(bytes));
    socket.setTimeout(LIMIT_MS, () => socket.destroy(new Error(`${address} did not close within ${LIMIT_MS} ms`)));
    socket.on('data', (part: Buffer) => parts.push(part));
    socket.on('error', reject);
    socket.on('close', () => resolve(Buffer.concat(parts)));
  });
}

/** Reads one answer. */
export function read(bytes: Buffer): Answered {
  const text = bytes.toString('latin1');
  const end = text.indexOf('\r\n\r\n');
  if (end < 0) throw new Error(`no whole head came: ${JSON.stringify(text.slice(0, 200))}`);
  const [first, ...lines] = text.slice(0, end).split('\r\n');
  const headers = lines.map((line): [string, string] => [line.slice(0, line.indexOf(':')).toLowerCase(), line.slice(line.indexOf(':') + 1).trim()]);
  return {
    status: Number(first!.split(' ')[1]),
    headers: headers.filter(([name]) => !PASSED_OVER.has(name)).sort(([a, x], [b, y]) => (`${a} ${x}` < `${b} ${y}` ? -1 : 1)),
    body: text.slice(end + 4),
  };
}

export const ask = async (address: string, asked: Asked): Promise<Answered> => read(await sent(address, written(asked)));

/** Asks both servers each request, and gives those that they answer in different ways. `a` and `b` are `<host>:<port>`. */
export async function compare(a: string, b: string, requests: Asked[]): Promise<Difference[]> {
  const found: Difference[] = [];
  const waiting = requests.values();
  await Promise.all(Array.from({ length: AT_ONCE }, async () => {
    for (const asked of waiting) {
      const [one, other] = await Promise.all([ask(a, asked), ask(b, asked)]);
      if (JSON.stringify(one) !== JSON.stringify(other)) found.push({ asked, a: one, b: other });
    }
  }));
  return found;
}
