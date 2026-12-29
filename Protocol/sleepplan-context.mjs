// Pure projection of the existing single-device cache. No clock reads, writes,
// timers, queue operations or conversation data; the caller supplies Unix seconds.
import { validPlanTiming } from './sleepplan-timing.mjs';
export const ATTENTIONS = ['unknown', 'verify', 'none', 'sleep_due', 'temporary_access'];
export const SUGGESTED_ACTIONS = ['verify_device', 'continue_reply', 'weave_sleep_reminder', 'mention_grant_deadline'];
export const CONTEXT_REASONS = [
  'session_unavailable', 'session_mismatch', 'no_device_status', 'device_offline', 'cache_stale',
  'clock_basis_unavailable', 'command_pending', 'command_failed', 'plan_state_incomplete',
  'no_active_plan', 'before_start', 'confirmation_in_progress', 'start_reached', 'device_reports_restricted',
  'execution_not_confirmed', 'plan_end_needs_verification', 'grant_state_inconsistent',
  'grant_pending_device', 'grant_failed', 'grant_active', 'grant_deadline_needs_verification',
];
const activePhases = new Set(['confirming', 'scheduled', 'restricted', 'allowed']);
const terminalPhases = new Set(['idle', 'ended', 'cancelled']);
const time = value => Number.isFinite(value) && value >= 0 && value <= 4102444800;

export function getSleepContext(snapshot, sessionID, nowSeconds) {
  const reasons = [];
  const sessionMatches = !!snapshot.session_id && snapshot.session_id === sessionID;
  if (!snapshot.session_id) reasons.push('session_unavailable');
  else if (!sessionMatches) reasons.push('session_mismatch');
  // Never return another/revoked pairing's cached plan even with owner auth.
  const status = sessionMatches ? snapshot.status : null;
  const command = sessionMatches ? snapshot.command : null;
  const grant = sessionMatches ? snapshot.grant : null;
  const received = sessionMatches ? snapshot.status_received_at : null;
  const connection = !sessionMatches ? 'unpaired' : snapshot.online ? 'online' : 'offline';
  const observed = time(status?.observed_at) ? status.observed_at : null;
  const clockAvailable = time(received) && received <= nowSeconds;
  const stale = connection !== 'online' || !status || observed == null || !clockAvailable || nowSeconds - received > 15;
  if (sessionMatches && !status) reasons.push('no_device_status');
  if (connection === 'offline') reasons.push('device_offline');
  if (status && stale) reasons.push('cache_stale');
  if (status && !clockAvailable) reasons.push('clock_basis_unavailable');

  // A fresh projection advances only elapsed time since server receipt, on the
  // device's reported Unix clock. It never advances phase or invents execution.
  const asOf = observed == null ? nowSeconds : stale ? observed : observed + nowSeconds - received;
  const clockBasis = observed == null ? 'server_unix_seconds' : stale ?
    'device_observed_at' : 'device_observed_at_plus_server_elapsed';
  const hasIDs = !!status?.plan_id && !!status?.revision;
  const completePlan = hasIDs && activePhases.has(status.phase) && time(status.start) && time(status.end) &&
    validPlanTiming(status);
  const knownNoPlan = !!status && !status.plan_id && !status.revision && terminalPhases.has(status.phase);
  const pending = !!command && ['queued', 'offline'].includes(command.state);
  const failed = command?.state === 'failed';
  if (pending) reasons.push('command_pending');
  if (failed) reasons.push('command_failed');
  const plan = {
    exists: completePlan ? true : knownNoPlan ? false : null,
    plan_id: status?.plan_id ?? null, revision: status?.revision ?? null,
    start: status?.start ?? null, end: status?.end ?? null, phase: status?.phase ?? 'unknown',
    seconds_to_start: completePlan && asOf < status.start ? Math.ceil(status.start - asOf) : null,
    seconds_since_start: completePlan && asOf >= status.start ? Math.floor(asOf - status.start) : null,
    allowance_seconds: status?.allowance_seconds ?? null,
  };
  const execution = {
    device_confirmed: !stale && !pending && !failed && (completePlan || knownNoPlan),
    connection, observed_at: observed,
    last_seen: sessionMatches ? snapshot.last_seen : null, status_received_at: received, stale,
    applied_phase: status?.applied_phase ?? 'unknown',
    command: command ? { command_id: command.command_id, action: command.action, state: command.state,
      pending, acknowledged: command.state === 'acknowledged',
      error: failed ? 'command_failed_check_device' : null } : null,
  };
  const grantMatches = completePlan && grant?.plan_id === status.plan_id && grant?.revision === status.revision;
  const phoneGrantMatches = !!grant && status?.grant?.grant_id === grant.grant_id &&
    status?.grant?.grant_revision === grant.grant_revision && status?.grant?.status === grant.status;
  const grantConfirmed = !stale && !pending && !failed && grantMatches && phoneGrantMatches &&
    asOf >= status.start && asOf < status.end && grant.device_confirmed === true &&
    (grant.status !== 'active' || status.phase === 'allowed' && status.applied_phase === 'allowed');
  const grantContext = grant ? {
    grant_id: grant.grant_id, grant_revision: grant.grant_revision,
    plan_id: grant.plan_id, revision: grant.revision, status: grant.status, purpose: grant.purpose,
    expires_at: grant.expires_at ?? null,
    remaining_seconds: !grantConfirmed ? null : grant.status === 'active' && time(grant.expires_at) ?
      Math.max(0, Math.ceil(grant.expires_at - asOf)) : 0,
    device_confirmed: grantConfirmed, stale: !grantConfirmed || grant.stale === true,
  } : null;
  let attention = 'unknown', suggestedAction = 'verify_device';
  const decide = (value, action, reason) => { attention = value; suggestedAction = action; reasons.push(reason); };

  if (!sessionMatches || !status) { /* Unknown: never infer a plan from pending input. */ }
  else if (stale || pending || failed) attention = 'verify';
  else if (!completePlan && !knownNoPlan) decide('verify', 'verify_device', 'plan_state_incomplete');
  else if (knownNoPlan) {
    if (status.applied_phase === 'restricted' || status.applied_phase === 'allowed' || grant?.status === 'active')
      decide('verify', 'verify_device', 'execution_not_confirmed');
    else decide('unknown', 'continue_reply', 'no_active_plan');
  } else if (asOf >= status.end) decide('verify', 'verify_device', 'plan_end_needs_verification');
  else if (grant?.status === 'pending_device') decide('verify', 'verify_device', 'grant_pending_device');
  else if (grant?.status === 'failed' && grantMatches) decide('verify', 'verify_device', 'grant_failed');
  else if (grant?.status === 'active') {
    if (!grantConfirmed || status.phase !== 'allowed' || status.applied_phase !== 'allowed')
      decide('verify', 'verify_device', 'grant_state_inconsistent');
    else if (!time(grant.expires_at) || asOf >= grant.expires_at)
      decide('verify', 'verify_device', 'grant_deadline_needs_verification');
    else decide('temporary_access', 'mention_grant_deadline', 'grant_active');
  } else if (status.phase === 'allowed' || status.applied_phase === 'allowed')
    decide('verify', 'verify_device', 'grant_state_inconsistent');
  else if (status.phase === 'restricted' && asOf < status.start)
    decide('verify', 'verify_device', 'execution_not_confirmed');
  else if (status.phase === 'restricted' && status.applied_phase === 'restricted')
    decide('sleep_due', 'weave_sleep_reminder', 'device_reports_restricted');
  else if (asOf < status.start)
    decide('none', 'continue_reply', status.phase === 'confirming' ? 'confirmation_in_progress' : 'before_start');
  else {
    // The agreed time is reached, but a cached scheduled/confirming phase is
    // insufficient to say the shield took effect. A conversational reminder is
    // still appropriate, explicitly distinguished from device enforcement.
    execution.device_confirmed = false;
    decide('sleep_due', 'weave_sleep_reminder', 'start_reached');
    reasons.push('execution_not_confirmed');
  }
  if (attention === 'verify' || attention === 'unknown' && !knownNoPlan) execution.device_confirmed = false;
  if (attention === 'verify' && grantContext) {
    grantContext.device_confirmed = false; grantContext.stale = true; grantContext.remaining_seconds = null;
  }
  return { ok: sessionMatches, error: sessionMatches ? null : snapshot.session_id ? 'session_mismatch' : 'session_unavailable',
    as_of: asOf, queried_at: nowSeconds, clock_basis: clockBasis,
    plan, execution, grant: grantContext, attention, reason_codes: reasons, suggested_action: suggestedAction };
}
