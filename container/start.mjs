// Starts the engine, LyEve Console and the proxy in one container, and stops
// all of them when one ends, so the host restarts the container as a whole.
import { spawn } from 'node:child_process';
import { createPrivateKey, createPublicKey, createHash, hkdfSync } from 'node:crypto';
import { chownSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';

const ENGINE_USER = 65532;
const CONSOLE_USER = 1000;
const STATE_DIR = '/var/lib/lyeve';

function stop(message) {
  console.error(`lyeve: ${message}`);
  process.exit(1);
}

const env = { ...process.env };
// Hosts pass a value left blank in a form as an empty string.
for (const [name, value] of Object.entries(env)) if (value === '') delete env[name];

env.LYEVE_RUN ??= 'console';
if (!['console', 'engine', 'content'].includes(env.LYEVE_RUN)) {
  stop(`LYEVE_RUN is "${env.LYEVE_RUN}". Set it to console, engine or content.`);
}
if (!env.DATABASE_URL) {
  stop('DATABASE_URL is not set. Point it at a PostgreSQL, MySQL or SQL Server database.');
}

// One secret from the host becomes each key LyEve needs. A key that is set by
// its own name is used as it is.
const derive = (secret, purpose, bytes = 32) =>
  Buffer.from(hkdfSync('sha256', secret, 'lyeve-template-deployment', purpose, bytes));

if (env.LYEVE_SECRET) {
  if (env.LYEVE_SECRET.length < 32) stop('LYEVE_SECRET must be at least 32 characters.');
  for (const name of ['JWT_SECRET', 'ENCRYPTION_KEY', 'LYEVE_AUDIT_HMAC_KEY', 'LYEVE_CONSOLE_KEY']) {
    env[name] ??= derive(env.LYEVE_SECRET, name).toString('hex');
  }
  delete env.LYEVE_SECRET;
}
for (const name of ['JWT_SECRET', 'ENCRYPTION_KEY', 'LYEVE_AUDIT_HMAC_KEY']) {
  if (!env[name]) stop(`${name} is not set. Set LYEVE_SECRET to 32 or more random characters.`);
}
env.LYEVE_CONSOLE_KEY ??= derive(env.JWT_SECRET, 'LYEVE_CONSOLE_KEY').toString('hex');

// The address people open. Some hosts name it in a variable of their own.
const publicURL =
  env.PUBLIC_URL ??
  env.RENDER_EXTERNAL_URL ??
  (env.RAILWAY_PUBLIC_DOMAIN && `https://${env.RAILWAY_PUBLIC_DOMAIN}`) ??
  (env.FLY_APP_NAME && `https://${env.FLY_APP_NAME}.fly.dev`);
if (publicURL) {
  const origin = publicURL.replace(/\/+$/, '');
  env.LYEVE_BASE_URL ??= origin;
  env.CORS_ORIGINS ??= origin;
  if (env.LYEVE_RUN === 'console') env.LYEVE_CONSOLE_URL ??= origin;
}

env.STORAGE_LOCAL_PATH = `${STATE_DIR}/uploads`;
const ownKeyFile = env.JWT_KEY_PATH !== undefined;
env.JWT_KEY_PATH ??= `${STATE_DIR}/jwt_key.json`;

const root = process.getuid() === 0;
const as = (user) => (root ? { uid: user, gid: user } : {});

// A disk arrives empty and owned by root. The engine runs as its own user.
for (const dir of [STATE_DIR, env.STORAGE_LOCAL_PATH, dirname(env.JWT_KEY_PATH)]) {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  if (root) chownSync(dir, ENGINE_USER, ENGINE_USER);
}

// The key that signs sign-in tokens. Deriving it from JWT_SECRET keeps it the
// same on a host with no disk, where a random one would change at every start.
// It is written each time, so a new secret retires the old key on a disk too.
if (!ownKeyFile) {
  const seed = derive(env.JWT_SECRET, 'token signing key');
  const pkcs8 = Buffer.concat([Buffer.from('302e020100300506032b657004220420', 'hex'), seed]);
  const key = createPrivateKey({ key: pkcs8, format: 'der', type: 'pkcs8' });
  const spki = createPublicKey(key).export({ format: 'der', type: 'spki' });
  const publicKey = spki.subarray(spki.length - 32);
  const file = {
    seed: seed.toString('base64'),
    public_key: publicKey.toString('base64'),
    kid: createHash('sha256').update(publicKey).digest().subarray(0, 8).toString('base64url'),
    created_at: new Date().toISOString().replace(/\.\d+Z$/, 'Z'),
  };
  rmSync(env.JWT_KEY_PATH, { force: true });
  writeFileSync(env.JWT_KEY_PATH, JSON.stringify(file, null, 2), { mode: 0o600 });
  if (root) chownSync(env.JWT_KEY_PATH, ENGINE_USER, ENGINE_USER);
}

const { PORT, ...engineEnv } = env;
const running = new Set();
let stopping = false;
let exitCode = 0;

function shutdown(code) {
  if (stopping) return;
  stopping = true;
  exitCode = code;
  for (const child of running) child.kill('SIGTERM');
}

function run(name, command, args, options) {
  const child = spawn(command, args, { stdio: 'inherit', ...options });
  running.add(child);
  const ended = (how) => {
    if (!running.delete(child)) return;
    if (!stopping) {
      console.error(`lyeve: ${name} ended (${how}), stopping the container`);
      shutdown(child.exitCode || 1);
    }
    if (running.size === 0) process.exit(exitCode);
  };
  child.on('error', (err) => ended(err.message));
  child.on('exit', (code, signal) => ended(signal ?? `code ${code}`));
}

for (const signal of ['SIGTERM', 'SIGINT']) process.on(signal, () => shutdown(0));

run('the engine', '/opt/lyeve/lyeve', [], {
  cwd: '/opt/lyeve',
  ...as(ENGINE_USER),
  env: {
    RATE_LIMIT_RPS: '100',
    ...engineEnv,
    MIGRATIONS_PATH: '/opt/lyeve/migrations',
    ADMIN_LISTEN_ADDR: '127.0.0.1:3001',
    API_LISTEN_ADDR: '127.0.0.1:3002',
    TRUSTED_PROXIES: '127.0.0.1/32',
    SECURE_COOKIE: 'true',
  },
});

if (env.LYEVE_RUN === 'console') {
  run('LyEve Console', 'node', ['build/index.js'], {
    cwd: '/app',
    ...as(CONSOLE_USER),
    env: {
      PATH: env.PATH,
      NODE_ENV: 'production',
      BODY_SIZE_LIMIT: env.BODY_SIZE_LIMIT ?? '10M',
      HOST: '127.0.0.1',
      PORT: '3000',
      CORE_INTERNAL_URL: 'http://127.0.0.1:3080',
      CORE_API_INTERNAL_URL: 'http://127.0.0.1:3080',
      LYEVE_CONSOLE_KEY: env.LYEVE_CONSOLE_KEY,
      PROTOCOL_HEADER: 'x-forwarded-proto',
      HOST_HEADER: 'x-forwarded-host',
      ADDRESS_HEADER: 'X-Forwarded-For',
      XFF_DEPTH: '1',
    },
  });
}

run('the proxy', 'caddy', ['run', '--config', '/opt/lyeve/Caddyfile', '--adapter', 'caddyfile'], {
  ...as(CONSOLE_USER),
  env: {
    PATH: env.PATH,
    HOME: '/tmp',
    PORT: PORT ?? '8080',
    LYEVE_RUN: env.LYEVE_RUN,
    CLIENT_IP_HEADERS: [...new Set([env.CLIENT_IP_HEADER, 'X-Forwarded-For'])].join(' ').trim(),
  },
});
