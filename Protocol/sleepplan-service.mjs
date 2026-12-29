import { cleanCommand, cleanStatus, cleanAck } from './sleepplan-protocol.mjs';
import { randomUUID } from 'node:crypto';
import { validLinkTiming } from './sleepplan-timing.mjs';

// Offline queue model. A caller supplies the clock and a local send function.
// Authentication/pairing and the iOS executor remain outside this service.
export class SleepPlanService {
  constructor({ connected, send, now = Date.now }) {
    this.connected = connected; this.send = send; this.now = now;
    this.session = null; this.command = null; this.snapshot = null; this.sequence = 0;
    this.completedIDs = new Set(); this.lastSeen = null; this.statusReceivedAt = null;
  }
  active() { return !!this.session && !this.session.revoked && this.session.endsAt > this.now(); }
  bind(session) {
    this.session = session; this.command = null; this.snapshot = null; this.sequence = 0;
    this.completedIDs.clear(); this.lastSeen = null; this.statusReceivedAt = null;
  }
  status() {
    const online = this.active() && this.connected(this.session);
    const terminal = this.command && ['acknowledged', 'failed'].includes(this.command.state);
    const phoneGrant = this.snapshot?.grant;
    const queuedGrant = this.command?.grant;
    const confirmed = !!phoneGrant && (!queuedGrant || phoneGrant.grant_id === queuedGrant.grant_id);
    const grant = confirmed ? phoneGrant : queuedGrant ?? null;
    const stale = !online || !this.snapshot || this.statusReceivedAt == null || this.now() / 1000 - this.statusReceivedAt > 15;
    return { session_id: this.active() ? this.session.id : null, online,
      last_seen: this.lastSeen, status_received_at: this.statusReceivedAt,
      grant: grant ? { ...grant,
        ...(!confirmed && this.command.state === 'failed' ? { status: 'failed', error: 'execution_unconfirmed_query_phone' } : {}),
        remaining_seconds: confirmed && grant.status === 'active' ? Math.max(0, Math.ceil(grant.expires_at - this.snapshot.observed_at)) : 0,
        device_confirmed: confirmed, stale,
        sync: !confirmed ? this.command.state === 'failed' ? 'unconfirmed' : 'pending_device' : stale ? 'stale' : 'device_reported' } : null,
      selection_note: 'Simulation only. No device adapter or app selection.',
      command: this.command ? { ...this.command.value, sequence: this.command.sequence,
        state: terminal ? this.command.state : !this.active() ? 'failed' : online ? 'queued' : 'offline',
        ...(!this.active() && !terminal ? { error: 'session_expired_execution_unconfirmed_query_phone' } : {}),
        ...(this.command.error ? { error: this.command.error } : {}),
        ...(this.command.status ? { status: this.command.status } : {}) } : null,
      status: this.snapshot };
  }
  submit(sessionID, input) {
    const error = (code, message) => ({ code, body: { error: message } });
    if (!this.active() || sessionID !== this.session.id) return error(409, 'pair_phone_first');
    const value = cleanCommand(input);
    if (!value) return error(400, 'invalid_command');
    if (this.command?.value.command_id === value.command_id) {
      if (JSON.stringify(value) !== JSON.stringify(this.command.input)) return error(409, 'command_id_conflict');
      this.deliver(); return { code: 200, body: this.status() };
    }
    if (this.completedIDs.has(value.command_id)) return error(409, 'old_command_id_query_status');
    if (this.completedIDs.size >= 128) return error(409, 'session_command_limit_repair_phone');
    if (this.command && !['acknowledged', 'failed'].includes(this.command.state))
      return error(409, 'one_pending_command_only_retry_same_id');
    const plan = this.snapshot;
    const freshLink = plan?.applied_phase === 'idle' && plan.selection_saved === false &&
      this.connected(this.session) && this.statusReceivedAt != null &&
      this.now() / 1000 - this.statusReceivedAt <= 15;
    if (freshLink && (value.action === 'commit_sleep_plan' || (value.action === 'update_sleep_plan' &&
      plan.plan_id === value.plan_id && plan.revision === value.revision))) {
      const phoneNow = plan.observed_at + this.now() / 1000 - this.statusReceivedAt;
      const previous = value.action === 'update_sleep_plan' && plan.plan_id === value.plan_id &&
        plan.revision === value.revision ? plan : null;
      if (!validLinkTiming(value, phoneNow, previous)) return error(400, 'invalid_command');
    }
    let grant;
    if (['grant_temporary_access', 'revoke_temporary_access'].includes(value.action)) {
      const plan = this.snapshot;
      if (!plan || plan.plan_id !== value.plan_id || plan.revision !== value.revision || !(plan.end > this.now() / 1000))
        return error(409, 'stale_plan_query_phone');
      if (value.action === 'grant_temporary_access') {
        if (!Number.isFinite(plan.allowance_seconds)) return error(409, 'stale_plan_query_phone');
        if (value.duration_seconds > plan.allowance_seconds) return error(400, 'grant_duration_exceeds_allowance');
        if (plan.grant?.status === 'active') return error(409, 'active_grant_no_extension_query_phone');
        if (plan.phase !== 'restricted') return error(409, 'plan_not_restricted_query_phone');
        const approved = this.now() / 1000;
        grant = { grant_id: randomUUID(), grant_revision: randomUUID(), plan_id: value.plan_id, revision: value.revision,
          scope: value.scope, purpose: value.purpose, duration_seconds: value.duration_seconds,
          created_at: approved, approved_at: approved, activate_before: approved + 120,
          status: 'pending_device', last_command_id: value.command_id };
      } else if (!plan.grant || plan.grant.grant_id !== value.grant_id || plan.grant.grant_revision !== value.grant_revision ||
        plan.grant.plan_id !== value.plan_id || plan.grant.revision !== value.revision)
        return error(409, 'stale_grant_query_phone');
    }
    const wire = grant ? { ...value, grant_id: grant.grant_id, grant_revision: grant.grant_revision,
      approved_at: grant.approved_at, activate_before: grant.activate_before } : value;
    this.command = { input: value, value: wire, grant, sequence: ++this.sequence, state: 'queued', lastSent: -Infinity };
    this.deliver(); return { code: 202, body: this.status() };
  }
  deliver() {
    if (this.command?.grant && this.now() / 1000 >= this.command.grant.activate_before)
      this.failPending('grant_activation_deadline_execution_unconfirmed_query_phone');
    if (!this.active() || !this.connected(this.session) || !this.command ||
      ['acknowledged', 'failed'].includes(this.command.state) || this.now() - this.command.lastSent < 3000) return;
    this.command.lastSent = this.now();
    this.send(this.session, { type: 'sleepplan_command', session_id: this.session.id,
      sequence: this.command.sequence, command: this.command.value });
  }
  acceptStatus(input, sourceID) {
    if (!this.active() || sourceID !== this.session.id || !this.connected(this.session)) return false;
    const status = cleanStatus(input);
    if (!status) return false;
    this.lastSeen = this.now() / 1000;
    // An equal or older observation must never renew freshness.
    if (!this.snapshot || status.observed_at > this.snapshot.observed_at) {
      this.snapshot = status; this.statusReceivedAt = this.lastSeen;
    }
    return true;
  }
  acceptAck(input, sourceID) {
    if (!this.active() || sourceID !== this.session.id || !this.connected(this.session)) return false;
    const ack = cleanAck(input);
    if (!ack || !this.command) return false;
    if (ack.command_id === this.command.value.command_id && ack.sequence === this.command.sequence) {
      this.lastSeen = this.now() / 1000;
      if (['acknowledged', 'failed'].includes(this.command.state)) return true; // No cached receipt refreshes status age.
      this.command.state = ack.state; this.command.error = ack.error; this.command.status = ack.status;
      this.completedIDs.add(ack.command_id);
      // Multiple edits can share a clock tick. A matching, new terminal
      // receipt can advance the revision without extending snapshot freshness.
      if (ack.status) {
        if (this.snapshot && this.snapshot.observed_at === ack.status.observed_at &&
            ack.status.last_command?.command_id === ack.command_id) {
          this.snapshot = ack.status;
        } else this.acceptStatus(ack.status, sourceID);
      }
      return true;
    }
    return this.completedIDs.has(ack.command_id) && ack.sequence < this.sequence;
  }
  failPending(error) {
    if (this.command && !['acknowledged', 'failed'].includes(this.command.state)) {
      this.command.state = 'failed'; this.command.error = error;
      this.completedIDs.add(this.command.value.command_id);
    }
  }
  tick() {
    if (this.session && !this.active()) this.failPending('session_expired_execution_unconfirmed_query_phone');
    this.deliver();
  }
}
