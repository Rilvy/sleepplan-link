// Unix seconds on the wire. Opaque FamilyActivitySelection tokens never cross it.
import { validPlanTiming } from './sleepplan-timing.mjs';
const uuid = value => typeof value === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value);
const time = value => Number.isFinite(value) && value >= 0 && value <= 4102444800;
const actions = new Set(['commit_sleep_plan', 'update_sleep_plan', 'cancel_sleep_plan', 'get_execution_status',
  'grant_temporary_access', 'revoke_temporary_access']);
const phases = new Set(['idle', 'confirming', 'scheduled', 'restricted', 'allowed', 'ended', 'cancelled']);
const grantStates = new Set(['pending_device', 'active', 'expired', 'revoked', 'invalidated', 'failed']);
const purposes = new Set(['music', 'video', 'other']);
export function cleanCommand(value) {
  if (!value || !uuid(value.command_id) || !actions.has(value.action)) return null;
  const clean = { command_id: value.command_id.toLowerCase(), action: value.action };
  if (['update_sleep_plan', 'cancel_sleep_plan', 'grant_temporary_access', 'revoke_temporary_access'].includes(value.action)) {
    if (!uuid(value.plan_id) || !uuid(value.revision)) return null;
    clean.plan_id = value.plan_id.toLowerCase(); clean.revision = value.revision.toLowerCase();
  }
  if (value.action === 'grant_temporary_access') {
    if (value.scope !== 'plan-selection' || !purposes.has(value.purpose) ||
      !Number.isInteger(value.duration_seconds) || value.duration_seconds < 1 || value.duration_seconds > 86340) return null;
    clean.scope = value.scope; clean.purpose = value.purpose; clean.duration_seconds = value.duration_seconds;
  }
  if (value.action === 'revoke_temporary_access') {
    if (!uuid(value.grant_id) || !uuid(value.grant_revision)) return null;
    clean.grant_id = value.grant_id.toLowerCase(); clean.grant_revision = value.grant_revision.toLowerCase();
  }
  if (value.action === 'commit_sleep_plan' || value.action === 'update_sleep_plan') {
    if (!validPlanTiming(value)) return null;
    clean.start = value.start; clean.end = value.end; clean.allowance_seconds = value.allowance_seconds;
  }
  // Reject rather than discard extra command data or selection tokens.
  return Object.keys(value).length === Object.keys(clean).length ? clean : null;
}
export function cleanGrant(value) {
  if (!value || !grantStates.has(value.status) || value.scope !== 'plan-selection' || !purposes.has(value.purpose) ||
    !Number.isFinite(value.duration_seconds) || value.duration_seconds < 1 || value.duration_seconds > 86340) return null;
  const clean = { status: value.status, scope: value.scope, purpose: value.purpose, duration_seconds: value.duration_seconds };
  for (const field of ['grant_id', 'grant_revision', 'plan_id', 'revision', 'last_command_id']) {
    if (!uuid(value[field])) return null;
    clean[field] = value[field].toLowerCase();
  }
  for (const field of ['created_at', 'approved_at', 'activate_before']) {
    if (!time(value[field])) return null;
    clean[field] = value[field];
  }
  if (clean.activate_before <= clean.approved_at || clean.activate_before - clean.approved_at > 120) return null;
  for (const field of ['activated_at', 'expires_at', 'ended_at']) {
    if (value[field] != null) { if (!time(value[field])) return null; clean[field] = value[field]; }
  }
  if (clean.status === 'active' && (clean.activated_at == null || clean.expires_at == null || clean.expires_at <= clean.activated_at)) return null;
  for (const field of ['end_reason', 'error']) {
    if (value[field] != null) {
      if (typeof value[field] !== 'string' || !/^[a-z_]{1,100}$/.test(value[field])) return null;
      clean[field] = value[field];
    }
  }
  return clean;
}
export function cleanStatus(value) {
  if (!value || !phases.has(value.phase) || !phases.has(value.applied_phase) || !time(value.observed_at) ||
    typeof value.selection_saved !== 'boolean') return null;
  const clean = { phase: value.phase, applied_phase: value.applied_phase,
    observed_at: value.observed_at, selection_saved: value.selection_saved };
  for (const field of ['plan_id', 'revision']) {
    if (value[field] != null) { if (!uuid(value[field])) return null; clean[field] = value[field].toLowerCase(); }
  }
  if (!!clean.plan_id !== !!clean.revision) return null;
  for (const field of ['start', 'end', 'confirmation_end', 'grant_until', 'allowance_seconds']) {
    if (value[field] != null) { if (!time(value[field])) return null; clean[field] = value[field]; }
  }
  if (value.grant_used != null) {
    if (typeof value.grant_used !== 'boolean') return null;
    clean.grant_used = value.grant_used;
  }
  if (value.grant != null) {
    const grant = cleanGrant(value.grant);
    if (!grant) return null;
    clean.grant = grant;
  }
  if (value.last_command != null) {
    const receipt = value.last_command;
    if (!uuid(receipt.command_id) || !['acknowledged', 'failed'].includes(receipt.state) || !time(receipt.at) ||
      receipt.error != null && (typeof receipt.error !== 'string' || !/^[a-z_]{1,100}$/.test(receipt.error))) return null;
    if (receipt.state === 'acknowledged' && receipt.error != null) return null;
    clean.last_command = { command_id: receipt.command_id.toLowerCase(), state: receipt.state, at: receipt.at,
      ...(receipt.error ? { error: receipt.error } : {}) };
  }
  return clean;
}
export function cleanAck(value) {
  if (!value || !uuid(value.command_id) || !Number.isSafeInteger(value.sequence) || value.sequence < 1 ||
    !['acknowledged', 'failed'].includes(value.state)) return null;
  const status = cleanStatus(value.status);
  if (value.state === 'acknowledged' && (!status || value.error != null)) return null;
  if (value.error != null && (typeof value.error !== 'string' || !/^[a-z_]{1,100}$/.test(value.error))) return null;
  if (value.state === 'failed' && !value.error) return null;
  return { command_id: value.command_id.toLowerCase(), sequence: value.sequence, state: value.state,
    ...(status ? { status } : {}), ...(value.error ? { error: value.error } : {}) };
}
