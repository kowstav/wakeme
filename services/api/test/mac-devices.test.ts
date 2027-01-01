import { after, before, describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { createHarness, idem, NUDGE_LIMITS, WAKE_LIMITS, type Harness, type TestUser } from './support/harness.ts';

let h: Harness;
before(async () => {
  h = await createHarness();
});
after(async () => h.close());

const primary = async (user: TestUser) => (await h.req('GET', '/v1/me', { user })).body.primaryDeviceId as string | null;
const devices = async (user: TestUser) => (await h.req('GET', '/v1/devices', { user })).body.devices as { id: string; platform: string; isPrimary: boolean; readinessIssues: string[] }[];

async function friends(target: 'macos' | 'ios'): Promise<{ maya: TestUser; alex: TestUser }> {
  const maya = await h.createUser('Maya');
  const alex = await h.createUser('Alex', { platform: target });
  await h.befriend(maya, alex);
  await h.grant(alex, maya, { capabilities: ['nudge.send', 'alarm.request'], limits: { ...NUDGE_LIMITS, alarm: WAKE_LIMITS.alarm } });
  return { maya, alex };
}
const quack = (to: TestUser) => ({ targetUserId: to.id, capability: 'nudge.send', idempotencyKey: idem(), soundId: 'bundled:quack.classic' });
const wake = (to: TestUser) => ({ targetUserId: to.id, capability: 'alarm.request', idempotencyKey: idem(), soundId: 'bundled:rise.gentle', ringSeconds: 60 });

describe('a Mac is a companion, not the phone that rings (ADR 0023)', () => {
  it('signing in on a Mac first leaves the account without a primary; the first phone takes it', async () => {
    const sam = await h.createUser('Sam', { platform: 'macos' });
    assert.equal(await primary(sam), null);
    const phone = await h.addDevice(sam);
    assert.equal(await primary(sam), phone.id);
    assert.deepEqual((await devices(sam)).map((d) => [d.platform, d.isPrimary]), [['macos', false], ['ios', true]]);
  });

  it('a Mac added later never takes over, and cannot be chosen', async () => {
    const sam = await h.createUser('Sam');
    const mac = await h.addDevice(sam, { platform: 'macos' });
    assert.equal(await primary(sam), sam.device!.id);
    const chosen = await h.req('POST', `/v1/devices/${mac.id}/primary`, { user: sam });
    assert.deepEqual([chosen.status, chosen.body.error.code], [422, 'primary_must_be_a_phone']);
    await assert.rejects(h.addDevice(sam, { platform: 'macos', makePrimary: true }), /primary_must_be_a_phone/);
    assert.equal(await primary(sam), sam.device!.id);
    assert.equal((await devices(sam)).length, 2, 'the refused registration left nothing behind');
  });

  it('signing out the primary phone promotes another phone, never the Mac', async () => {
    const sam = await h.createUser('Sam');
    const second = await h.addDevice(sam);
    h.setNow(new Date(h.clock.now.getTime() + 60_000).toISOString());
    await h.addDevice(sam, { platform: 'macos' }); // the most recently seen device
    await h.req('DELETE', `/v1/devices/${sam.device!.id}`, { user: sam });
    assert.equal(await primary(sam), second.id);
    await h.req('DELETE', `/v1/devices/${second.id}`, { user: sam });
    assert.equal(await primary(sam), null, 'only the Mac is left');
  });

  it('a phone installation cannot re-register itself as a Mac and keep the primary role', async () => {
    const sam = await h.createUser('Sam');
    const body = { installId: sam.device!.installId, platform: 'macos', osVersion: '27.0', appBuild: '1', publicKey: sam.device!.publicKeyB64 };
    const r = await h.req('POST', '/v1/devices', { user: sam, body });
    assert.deepEqual([r.status, r.body.error.code], [409, 'install_id_in_use']);
    assert.deepEqual((await devices(sam)).map((d) => [d.platform, d.isPrimary]), [['ios', true]]);
  });

  it('a signed-out device cannot come back with the session it kept; a new sign-in can', async () => {
    const sam = await h.createUser('Sam');
    const mac = await h.addDevice(sam, { platform: 'macos' });
    const again = (token: string) => h.req('POST', '/v1/devices', { token, body: { installId: mac.installId, platform: 'macos', osVersion: '27.0', appBuild: '1', publicKey: mac.publicKeyB64 } });
    assert.equal((await again(sam.token)).status, 200, 'refreshing a device that is still signed in works');
    await h.req('DELETE', `/v1/devices/${mac.id}`, { user: sam });
    const kept = await again(sam.token);
    assert.deepEqual([kept.status, kept.body.error.code], [403, 'device_signed_out']);
    assert.deepEqual((await devices(sam)).map((d) => d.platform), ['ios']);
    h.setNow(new Date(h.clock.now.getTime() + 120_000).toISOString());
    assert.equal((await again(await h.mintToken(sam.sub, { authAgeSeconds: 5 }))).status, 200);
    assert.equal((await devices(sam)).length, 2);
  });

  it('the database refuses a Mac as primary even if a query tries', async () => {
    const sam = await h.createUser('Sam', { platform: 'macos' });
    await assert.rejects(h.db.query('update users set primary_device_id = $2 where id = $1', [sam.id, sam.device!.id]), /cannot be the primary/);
  });

  it('uses APNs, and reports no alarm permission issue macOS could never clear', async () => {
    const sam = await h.createUser('Sam', { platform: 'macos' });
    assert.deepEqual((await devices(sam))[0]!.readinessIssues, []);
    const bad = await h.req('POST', '/v1/devices', { user: sam, body: { installId: 'mac_with_fcm_1', platform: 'macos', osVersion: '27.0', appBuild: '1', publicKey: sam.device!.publicKeyB64, push: { provider: 'fcm', token: 'x'.repeat(32) } } });
    assert.deepEqual([bad.status, bad.body.error.code], [422, 'push_provider_mismatch']);
  });
});

describe('requests to someone with a Mac', () => {
  it('Mac only: quacks arrive on the Mac; a wake request is refused because no phone would ring', async () => {
    h.setNow('2026-10-19T12:00:00Z'); // Monday 08:00 in New York, inside Alex's wake window
    const { maya, alex } = await friends('macos');
    h.push.clear();
    const sent = await h.signed('POST', '/v1/commands', maya, quack(alex));
    assert.equal(sent.status, 201, JSON.stringify(sent.body));
    await h.drain();
    assert.deepEqual(h.push.sent.filter((s) => s.message.data['id'] === sent.body.id).map((s) => [s.target.platform, s.target.provider]), [['macos', 'apns']]);
    const receipt = await h.signed('POST', `/v1/commands/${sent.body.id}/receipts`, alex, { kind: 'received' });
    assert.equal(receipt.status, 200, JSON.stringify(receipt.body));

    const alarm = await h.signed('POST', '/v1/commands', maya, wake(alex));
    assert.deepEqual([alarm.status, alarm.body.error.code], [409, 'recipient_not_ready']);
    const actions = (await h.req('GET', '/v1/friends', { user: maya })).body.friends[0].actions as { capability: string; availableNow: boolean }[];
    assert.deepEqual(actions.filter((a) => ['nudge.send', 'alarm.request'].includes(a.capability)).map((a) => [a.capability, a.availableNow]), [['nudge.send', true], ['alarm.request', false]]);
  });

  it('phone and Mac: the request rings the phone only', async () => {
    h.setNow('2026-10-19T12:00:00Z');
    const { maya, alex } = await friends('ios');
    await h.addDevice(alex, { platform: 'macos' });
    h.push.clear();
    for (const body of [quack(alex), wake(alex)]) {
      const sent = await h.signed('POST', '/v1/commands', maya, body);
      assert.equal(sent.status, 201, JSON.stringify(sent.body));
    }
    await h.drain();
    const commands = h.push.sent.filter((s) => s.message.data['t'] === 'command');
    assert.ok(commands.length >= 2);
    assert.deepEqual([...new Set(commands.map((s) => s.target.deviceId))], [alex.device!.id]);
  });

  it('a signed-out Mac gets nothing', async () => {
    h.setNow('2026-10-19T12:00:00Z');
    const { maya, alex } = await friends('macos');
    await h.req('DELETE', `/v1/devices/${alex.device!.id}`, { user: alex });
    const r = await h.signed('POST', '/v1/commands', maya, quack(alex));
    assert.deepEqual([r.status, r.body.error.code], [409, 'recipient_not_ready']);
  });
});
