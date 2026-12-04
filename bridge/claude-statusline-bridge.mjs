#!/usr/bin/env node
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';

const args = new Set(process.argv.slice(2));
const refreshOnly = args.has('--refresh-only');
const printSummary = args.has('--print-summary');
const debugEnabled = process.env.USAGE_MONITOR_DEBUG === '1';
let rawInput = '';

const USAGE_URL = 'https://api.anthropic.com/api/oauth/usage';
const EXPIRY_SLACK_MS = 30_000;
const REQUEST_TIMEOUT_MS = 5000;
const POLL_INTERVAL_MS = 300_000;
const CAUTIOUS_INTERVAL_MS = 900_000;
const RATE_LIMIT_MEMORY_MS = 86_400_000;

export function retryAfterMilliseconds(value, now = Date.now()) {
  if (typeof value !== 'string' || !value.trim()) return 0;
  const seconds = Number(value);
  if (Number.isFinite(seconds)) return Math.max(0, seconds * 1000);
  const date = Date.parse(value);
  return Number.isFinite(date) ? Math.max(0, date - now) : 0;
}

function refreshFailureCode(error) {
  return error.status === 429 ? 3 : [400, 401, 403].includes(error.status) ? 2 : 5;
}

// Shared by manual launches and all widget instances. Never store credentials here.
export async function scheduledRefresh(fetchUsage, root = usageMonitorRoot(), now = Date.now, manual = false) {
  fs.mkdirSync(root, { recursive: true, mode: 0o700 });
  const lock = path.join(root, 'claude-refresh.lock');
  const owner = `${process.pid}-${crypto.randomUUID()}`;
  try {
    fs.mkdirSync(lock, { mode: 0o700 });
  } catch (error) {
    if (error.code !== 'EEXIST') throw error;
    // Reclaim only a dead owner's lock, never an active request. Removing the
    // unique owner file then an empty directory avoids deleting a replacement lock.
    try {
      const files = fs.readdirSync(lock);
      if (files.length === 1 && /^\d+-[a-f0-9-]+$/.test(files[0])) {
        const pid = Number(files[0].split('-')[0]);
        try { process.kill(pid, 0); } catch (failure) {
          if (failure.code === 'ESRCH') fs.unlinkSync(path.join(lock, files[0]));
        }
      } else if (files.length || Date.now() - fs.statSync(lock).mtimeMs < 60_000) {
        return { failureCode: manual ? 7 : 0, snapshot: null };
      }
      fs.rmdirSync(lock);
    } catch { /* Active owner or another process already recovered the lock. */ }
    return { failureCode: manual ? 7 : 0, snapshot: null };
  }
  fs.writeFileSync(path.join(lock, owner), '', { flag: 'wx', mode: 0o600 });
  const stateFile = path.join(root, 'claude-refresh-state.json');
  try {
    let previous = {};
    try { previous = JSON.parse(fs.readFileSync(stateFile, 'utf8')); } catch { /* First refresh. */ }
    if (!previous || typeof previous !== 'object') previous = {};
    // Upgrade an existing rate-limit cooldown without probing the endpoint again.
    if (previous.failureCode === 3 && !Number.isFinite(previous.rateLimitedAt)) {
      previous.rateLimitedAt = now();
      previous.nextAllowedAt = Math.max(previous.nextAllowedAt || 0, now() + CAUTIOUS_INTERVAL_MS);
      writeAtomicJSON(stateFile, previous);
    }
    const rateLimitedAt = Number.isFinite(previous.rateLimitedAt) ? previous.rateLimitedAt : null;
    const interval = rateLimitedAt !== null && now() - rateLimitedAt < RATE_LIMIT_MEMORY_MS
      ? CAUTIOUS_INTERVAL_MS : POLL_INTERVAL_MS;
    const lastAttemptAt = Number.isFinite(previous.lastAttemptAt) ? previous.lastAttemptAt : previous.nextAllowedAt - interval;
    if (Number.isFinite(previous.nextAllowedAt) && previous.nextAllowedAt > now() &&
        (!manual || !(previous.failureCode === 0 || previous.localAuthFailure === true) || now() - lastAttemptAt < 60_000)) {
      return { failureCode: [2, 3, 5, 6].includes(previous.failureCode) ? previous.failureCode : manual ? 7 : 0, snapshot: null };
    }
    const failures = Number.isInteger(previous.failures) ? Math.min(6, Math.max(0, previous.failures)) : 0;
    // Reserve the interval before starting, so a killed process cannot cause a burst.
    const attemptStartedAt = now();
    writeAtomicJSON(stateFile, { nextAllowedAt: now() + interval, failures, failureCode: 5, rateLimitedAt, lastAttemptAt: attemptStartedAt });
    try {
      const snapshot = snapshotFromOAuthUsage(await fetchUsage());
      if (!snapshotHasUsage(snapshot)) throw new Error('Claude usage response has no quotas');
      writeAtomicJSON(path.join(root, 'claude-status.json'), snapshot);
      writeAtomicJSON(stateFile, { nextAllowedAt: now() + interval, failures: 0, failureCode: 0, rateLimitedAt, lastAttemptAt: attemptStartedAt });
      return { failureCode: 0, snapshot };
    } catch (error) {
      const failureCode = ['EACCES', 'EPERM', 'ENOSPC', 'EROFS'].includes(error.code) ? 6 : refreshFailureCode(error);
      // An expired token is the normal state while Claude Code sits idle. No request was made, so keep the usual cadence.
      if (error.local) {
        writeAtomicJSON(stateFile, { nextAllowedAt: now() + interval, failures, failureCode, rateLimitedAt, lastAttemptAt: attemptStartedAt, localAuthFailure: true });
        return { failureCode, snapshot: null };
      }
      const base = failureCode === 3 ? CAUTIOUS_INTERVAL_MS : interval;
      const backoff = Math.min(3_600_000, base * 2 ** failures);
      writeAtomicJSON(stateFile, {
        nextAllowedAt: now() + Math.max(backoff, error.retryAfterMs || 0),
        failures: failures + 1, failureCode,
        rateLimitedAt: failureCode === 3 ? now() : rateLimitedAt,
        lastAttemptAt: attemptStartedAt
      });
      debugError('claude-refresh', error);
      return { failureCode, snapshot: null };
    }
  } finally {
    fs.unlinkSync(path.join(lock, owner));
    fs.rmdirSync(lock);
  }
}

function parseInput(input) {
  try {
    return input.trim() ? JSON.parse(input) : {};
  } catch {
    return {};
  }
}

function debugError(label, error) {
  if (!debugEnabled) return;
  const body = error?.body && typeof error.body === 'object' ? error.body : null;
  const safe = {
    label,
    message: error instanceof Error ? error.message : String(error),
    status: error?.status ?? null,
    bodyKeys: body ? Object.keys(body).sort() : []
  };
  process.stderr.write(`${JSON.stringify(safe)}\n`);
}

function finiteNumber(value) {
  if (typeof value !== 'number' && typeof value !== 'string') return null;
  if (typeof value === 'string' && value.trim() === '') return null;
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

function clampPercent(value) {
  const number = finiteNumber(value);
  if (number === null) return null;
  return Math.max(0, Math.min(100, number));
}

function resetSeconds(value) {
  const number = finiteNumber(value);
  if (number !== null) return number > 0 ? number : null;
  if (typeof value !== 'string' || value.trim() === '') return null;
  const millis = Date.parse(value);
  if (!Number.isFinite(millis) || millis <= 0) return null;
  return millis / 1000;
}

function normalizeStatusLineWindow(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const used = clampPercent(raw.used_percentage);
  const reset = resetSeconds(raw.resets_at);
  if (used === null && reset === null) return null;
  return {
    usedPercent: used,
    remainingPercent: used === null ? null : clampPercent(100 - used),
    resetsAt: reset
  };
}

function normalizeOAuthWindow(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const used = clampPercent(raw.utilization ?? raw.used_percentage ?? raw.used_percent);
  const reset = resetSeconds(raw.resets_at);
  if (used === null && reset === null) return null;
  return {
    usedPercent: used,
    remainingPercent: used === null ? null : clampPercent(100 - used),
    resetsAt: reset
  };
}

function normalizeContext(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const used = clampPercent(raw.used_percentage);
  const remaining = clampPercent(raw.remaining_percentage);
  const totalInput = finiteNumber(raw.total_input_tokens) ?? 0;
  const totalOutput = finiteNumber(raw.total_output_tokens) ?? 0;
  const tokens = totalInput + totalOutput;
  if (used === null && remaining === null && tokens <= 0) return null;
  return {
    usedPercent: used,
    remainingPercent: remaining,
    tokens: tokens > 0 ? Math.round(tokens) : null
  };
}

function normalizeFableWindow(usage) {
  const raw = Array.isArray(usage?.limits) ? usage.limits.find(limit =>
    limit?.kind === 'weekly_scoped' &&
    typeof limit.scope?.model?.display_name === 'string' &&
    limit.scope.model.display_name.toLowerCase() === 'fable'
  ) : null;
  if (!raw) return null;
  const window = normalizeOAuthWindow({ utilization: raw.percent, resets_at: raw.resets_at });
  return window?.usedPercent == null ? null : window;
}

function snapshotHasUsage(snapshot) {
  return Boolean(
    snapshot?.fiveHour?.remainingPercent !== null && snapshot?.fiveHour?.remainingPercent !== undefined ||
    snapshot?.sevenDay?.remainingPercent !== null && snapshot?.sevenDay?.remainingPercent !== undefined ||
    snapshot?.fableWeekly?.remainingPercent !== null && snapshot?.fableWeekly?.remainingPercent !== undefined
  );
}

function usageMonitorRoot() {
  return process.env.USAGE_MONITOR_HOME || path.join(os.homedir(), '.usage-monitor');
}

function writeAtomicJSON(destination, value, mode = 0o600) {
  const temporary = path.join(path.dirname(destination), `.${path.basename(destination)}.tmp-${process.pid}-${Date.now()}`);
  fs.mkdirSync(path.dirname(destination), { recursive: true, mode: 0o700 });
  fs.writeFileSync(temporary, `${JSON.stringify(value, null, 2)}\n`, { mode });
  fs.renameSync(temporary, destination);
  try {
    fs.chmodSync(destination, mode);
  } catch {
    // Best effort only.
  }
}

function writeSnapshot(snapshot) {
  writeAtomicJSON(path.join(usageMonitorRoot(), 'claude-status.json'), snapshot);
}

function credentialsPath() {
  return process.env.CLAUDE_CREDENTIALS_PATH || path.join(os.homedir(), '.claude', '.credentials.json');
}

function claudeConfigDir() {
  return process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude');
}

function oauthFileSuffix() {
  return process.env.CLAUDE_CODE_CUSTOM_OAUTH_URL ? '-custom-oauth' : '';
}

function keychainServiceName() {
  const configSuffix = process.env.CLAUDE_CONFIG_DIR
    ? `-${crypto.createHash('sha256').update(claudeConfigDir()).digest('hex').slice(0, 8)}`
    : '';
  return `Claude Code${oauthFileSuffix()}-credentials${configSuffix}`;
}

function keychainAccountName() {
  try {
    return process.env.USER || os.userInfo().username;
  } catch {
    return process.env.USER || 'claude-code-user';
  }
}

function readKeychainCredentials() {
  if (process.platform !== 'darwin' || process.env.CLAUDE_CREDENTIALS_PATH) return null;
  const account = keychainAccountName();
  const service = keychainServiceName();
  const result = spawnSync(
    'security',
    ['find-generic-password', '-a', account, '-w', '-s', service],
    { encoding: 'utf8', timeout: 10000, maxBuffer: 1024 * 1024 }
  );
  if (result.status !== 0 || !result.stdout.trim()) return null;
  return JSON.parse(result.stdout.trim());
}

function readCredentials() {
  const keychain = readKeychainCredentials();
  if (keychain) return keychain;

  return JSON.parse(fs.readFileSync(credentialsPath(), 'utf8'));
}

function tokenExpiresSoon(expiresAt) {
  const expiry = finiteNumber(expiresAt);
  return expiry === null || Date.now() + EXPIRY_SLACK_MS >= expiry;
}

async function requestJSON(url, options) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
  try {
    const response = await fetch(url, { ...options, signal: controller.signal });
    let body = null;
    try {
      body = await response.json();
    } catch {
      body = null;
    }
    if (!response.ok) {
      const error = new Error(`HTTP ${response.status}`);
      error.status = response.status;
      error.body = body;
      error.retryAfterMs = retryAfterMilliseconds(response.headers?.get('retry-after'));
      throw error;
    }
    return body;
  } finally {
    clearTimeout(timeout);
  }
}

function freshAccessToken() {
  let oauth;
  try {
    oauth = readCredentials()?.claudeAiOauth;
  } catch {
    throw Object.assign(authenticationError(), { local: true });
  }
  if (!oauth?.accessToken || tokenExpiresSoon(oauth.expiresAt)) {
    throw Object.assign(authenticationError(), { local: true });
  }
  return oauth.accessToken;
}

function authenticationError() {
  const error = new Error('Claude authentication is unavailable; sign in to Claude Code');
  error.status = 401;
  return error;
}

async function fetchClaudeUsage() {
  const accessToken = freshAccessToken();
  return await requestJSON(USAGE_URL, {
    method: 'GET',
    headers: {
      Authorization: `Bearer ${accessToken}`,
      'Content-Type': 'application/json',
      'User-Agent': 'usage-monitor/1.0',
      'anthropic-beta': 'oauth-2025-04-20'
    }
  });
}

export function snapshotFromOAuthUsage(usage) {
  const now = new Date().toISOString();
  const fable = normalizeFableWindow(usage);
  return {
    provider: 'claude',
    fiveHour: normalizeOAuthWindow(usage?.five_hour),
    sevenDay: normalizeOAuthWindow(usage?.seven_day),
    fableWeekly: fable,
    fableWeeklyUpdatedAt: fable ? now : null,
    context: null,
    updatedAt: now,
    source: 'claude-statusline'
  };
}

export function snapshotFromStatusLine(input) {
  const now = new Date().toISOString();
  const fable = normalizeFableWindow(input.rate_limits);
  return {
    provider: 'claude',
    fiveHour: normalizeStatusLineWindow(input.rate_limits?.five_hour),
    sevenDay: normalizeStatusLineWindow(input.rate_limits?.seven_day),
    fableWeekly: fable,
    fableWeeklyUpdatedAt: fable ? now : null,
    context: normalizeContext(input.context_window),
    updatedAt: now,
    source: 'claude-statusline'
  };
}

function preserveCachedFable(snapshot) {
  if (snapshot.fableWeekly) return snapshot;
  try {
    const cached = JSON.parse(fs.readFileSync(path.join(usageMonitorRoot(), 'claude-status.json'), 'utf8'));
    const raw = cached.provider === 'claude' ? cached.fableWeekly : null;
    const window = normalizeOAuthWindow({ utilization: raw?.usedPercent, resets_at: raw?.resetsAt });
    const timestamp = Date.parse(cached.fableWeeklyUpdatedAt);
    // Status-line input may omit model quotas. Keep the sample, not a new timestamp.
    if (window?.usedPercent != null && Number.isFinite(timestamp) && timestamp <= Date.now()) {
      snapshot.fableWeekly = window;
      snapshot.fableWeeklyUpdatedAt = new Date(timestamp).toISOString();
    }
  } catch {
    // No usable cached model quota yet.
  }
  return snapshot;
}

function existingCommand() {
  const index = process.argv.indexOf('--existing-base64');
  if (index === -1 || !process.argv[index + 1]) return null;
  try {
    return Buffer.from(process.argv[index + 1], 'base64').toString('utf8');
  } catch {
    return null;
  }
}

function runExisting(command) {
  if (!command) return null;
  const result = spawnSync('/bin/sh', ['-c', command], {
    input: rawInput,
    encoding: 'utf8',
    timeout: 5000,
    maxBuffer: 1024 * 1024
  });
  // Claude Code shows a status line command's output only when it exits 0.
  return result.status === 0 ? (result.stdout?.trimEnd() ?? '') : '';
}

function fallbackLine(snapshot) {
  const five = snapshot.fiveHour?.remainingPercent;
  const seven = snapshot.sevenDay?.remainingPercent;
  const parts = [];
  if (typeof five === 'number') parts.push(`5h ${Math.round(five)}% left`);
  if (typeof seven === 'number') parts.push(`7d ${Math.round(seven)}% left`);
  return parts.length ? `Claude ${parts.join(' | ')}` : '';
}

function summary(snapshot) {
  return JSON.stringify({
    fiveHourRemainingPercent: snapshot.fiveHour?.remainingPercent ?? null,
    sevenDayRemainingPercent: snapshot.sevenDay?.remainingPercent ?? null,
    fableWeeklyUsedPercent: snapshot.fableWeekly?.usedPercent ?? null,
    fableWeeklyResetsAt: snapshot.fableWeekly?.resetsAt ?? null,
    fiveHourResetsAt: snapshot.fiveHour?.resetsAt ?? null,
    sevenDayResetsAt: snapshot.sevenDay?.resetsAt ?? null,
    updatedAt: snapshot.updatedAt
  });
}

async function main() {
  rawInput = refreshOnly ? '' : fs.readFileSync(0, 'utf8');
  const input = parseInput(rawInput);
  let snapshot = refreshOnly ? null : snapshotFromStatusLine(input);
  const usesStatusLine = snapshotHasUsage(snapshot);
  let failureCode = 0;

  if (refreshOnly) {
    const result = await scheduledRefresh(fetchClaudeUsage, usageMonitorRoot(), Date.now, args.has('--manual'));
    snapshot = result.snapshot;
    failureCode = result.failureCode;
  }

  // Status-line callbacks are passive: no API requests on every terminal update.
  if (usesStatusLine) {
    try {
      if (usesStatusLine) snapshot = preserveCachedFable(snapshot);
      writeSnapshot(snapshot);
    } catch (error) {
      debugError('snapshot-write', error);
      failureCode = 6;
      // Status-line commands must stay quiet on write failures.
    }
  }

  if (refreshOnly) {
    process.exitCode = failureCode;
    if (printSummary && snapshotHasUsage(snapshot)) {
      process.stdout.write(`${summary(snapshot)}\n`);
    }
    return;
  }

  const preserved = runExisting(existingCommand());
  process.stdout.write(preserved ?? fallbackLine(snapshot ?? snapshotFromStatusLine(input)));
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  main().catch((error) => {
    debugError('bridge-main', error);
    if (refreshOnly) process.exitCode = 5;
    if (!refreshOnly) process.stdout.write('');
  });
}
