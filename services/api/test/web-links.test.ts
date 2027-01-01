import { after, before, describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createHarness, type Harness } from './support/harness.ts';

let h: Harness;
let withApple: Harness;
before(async () => {
  h = await createHarness();
  withApple = await createHarness({ config: { apns: { keyId: 'K', teamId: 'TEAM123456', privateKey: 'unused', topic: 'app.wakeme.ios' } } });
});
after(async () => {
  await h.close();
  await withApple.close();
});

const get = (from: Harness, url: string) => from.app.inject({ method: 'GET', url });

describe('invite links', () => {
  it('names the app to Apple only once the team is configured', async () => {
    assert.equal((await get(h, '/.well-known/apple-app-site-association')).statusCode, 404);
    const r = await get(withApple, '/.well-known/apple-app-site-association');
    assert.equal(r.statusCode, 200);
    assert.match(String(r.headers['content-type']), /^application\/json/);
    const details = r.json().applinks.details;
    assert.deepEqual(details[0].appIDs, ['TEAM123456.app.wakeme.ios']);
    assert.deepEqual(details[0].components.map((c: Record<string, string>) => c['/']), ['/i/*'], 'only invites open the app');
  });

  it('a real invite link opens a page that hands the same token to the app', async () => {
    const maya = await h.createUser('Maya');
    const invite = await h.req('POST', '/v1/invites', { user: maya, body: { kind: 'friend' } });
    const r = await get(h, new URL(invite.body.url).pathname);
    assert.equal(r.statusCode, 200);
    assert.ok(r.body.includes(`href="wakeme://i/${invite.body.token}"`));
    assert.ok(!r.body.includes('Maya'), 'the page does not say who invited you');
  });

  it('says the same about an unknown token, so invites cannot be probed', async () => {
    const maya = await h.createUser('Maya');
    const { token } = (await h.req('POST', '/v1/invites', { user: maya, body: { kind: 'friend' } })).body;
    const unknown = 'A'.repeat(token.length);
    const [real, fake] = [await get(h, `/i/${token}`), await get(h, `/i/${unknown}`)];
    assert.equal(fake.statusCode, real.statusCode);
    assert.equal(fake.body.replaceAll(unknown, ''), real.body.replaceAll(token, ''));
  });

  it('never echoes a malformed token, and allows no scripts', async () => {
    for (const bad of ['short', encodeURIComponent('"><script>alert(1)</script>aaaaaaaa'), 'a'.repeat(65), encodeURIComponent('../../v1/me/aaaaaaaaaaaaaaa')]) {
      const r = await get(h, `/i/${bad}`);
      assert.equal(r.statusCode, 404, bad);
      assert.ok(!r.body.includes('<script') && !r.body.includes('wakeme://'), bad);
    }
    const ok = await get(h, `/i/${'a'.repeat(32)}`);
    const csp = String(ok.headers['content-security-policy']);
    assert.ok(csp.startsWith("default-src 'none'") && !csp.includes('unsafe'));
    const style = /<style>([\s\S]*?)<\/style>/.exec(ok.body)![1]!;
    assert.ok(csp.includes(`'sha256-${createHash('sha256').update(style).digest('base64')}'`), 'the page style is allowed by its own policy');
    assert.equal(ok.headers['cache-control'], 'no-store');
    assert.equal(ok.headers['referrer-policy'], 'no-referrer');
  });
});
