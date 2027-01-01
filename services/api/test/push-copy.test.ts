// The apps render notifications from their own strings, looked up by the keys the server sends.
// A key an app doesn't have, or words that drifted, would show up only on a real phone.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { renderAlert, TEMPLATES } from '../src/worker/notifications.ts';

const read = (path: string) => readFileSync(new URL(`../../../apps/${path}`, import.meta.url), 'utf8');
const straight = (s: string) => s.replace(/[\u2018\u2019]/g, "'");

function apple(): Map<string, string> {
  const found = new Map<string, string>();
  for (const m of read('ios/WakeMe/en.lproj/Localizable.strings').matchAll(/^"([^"]+)" = "((?:[^"\\]|\\.)*)";$/gm)) {
    assert.ok(!found.has(m[1]!), `${m[1]} is there twice`);
    found.set(m[1]!, m[2]!.replace(/\\(.)/g, '$1'));
  }
  return found;
}

function android(): Map<string, string> {
  const xml = read('android/app/src/main/res/values/strings.xml');
  return new Map([...xml.matchAll(/<string name="(push_[a-z_]+)">([^<]*)<\/string>/g)].map((m) => [m[1]!, m[2]!.replace(/\\'/g, "'").replace(/&amp;/g, '&')]));
}

const fill = (format: string, args: string[]) => format.replace(/%(\d)\$[@s]/g, (_, i) => args[Number(i) - 1]!);

describe('notification words', () => {
  const strings = apple();
  const xml = android();

  it('has the same words on iPhone and Mac for everything the server sends', () => {
    for (const t of TEMPLATES) {
      const a = renderAlert(t, 'Maya', { minutes: 25, circle: 'Thursday dinner' });
      for (const [key, sent] of [[a.titleLocKey!, a.title], [a.locKey!, a.body]] as const) {
        const format = strings.get(key);
        assert.ok(format, `${key} is missing in Localizable.strings`);
        assert.equal(fill(format, a.locArgs!), sent, key);
      }
    }
    assert.equal(strings.size, TEMPLATES.length * 2, 'no leftovers');
  });

  it('has the same words on Android where it has its own (otherwise it shows the text sent)', () => {
    let checked = 0;
    for (const t of TEMPLATES) {
      const a = renderAlert(t, 'Maya', { minutes: 25, circle: 'Thursday dinner' });
      for (const [key, sent] of [[a.titleLocKey!, a.title], [a.locKey!, a.body]] as const) {
        const format = xml.get(key.replaceAll('.', '_'));
        if (!format) continue;
        checked++;
        assert.equal(straight(fill(format, a.locArgs!)), sent, key);
      }
    }
    assert.ok(checked >= 20, `only ${checked} strings were compared`);
  });
});
