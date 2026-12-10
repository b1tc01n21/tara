import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {runInNewContext} from 'node:vm';

const launch = readFileSync(new URL('../../app/web/launch.js', import.meta.url), 'utf8');

function openApp(href, isSecureContext) {
  const actions = [];
  runInNewContext(launch, {
    URL,
    window: {navigator: {languages: ['de-DE']}, setTimeout() {}, addEventListener() {}, isSecureContext, location: {href, replace: url => actions.push(url)}},
    document: {
      documentElement: {},
      getElementById: () => ({}),
      createElement: () => ({}),
      head: {appendChild: script => actions.push(script.src)},
    },
  });
  return actions;
}

test('Flutter starts on the origin served by Umbrel, including plain LAN HTTP and Tor', () => {
  const onion = 'http://' + 'a'.repeat(56) + '.onion:18443/';
  for (const [url, secure] of [
    ['http://umbrel.local:18443/?view=wallet#settings', false],
    ['http://192.168.1.25:18443/', false],
    ['https://umbrel.local:18443/', true],
    ['https://wallet.example/', true],
    [onion, false], [onion, true],
  ]) assert.deepEqual(openApp(url, secure), ['flutter_bootstrap.js'], url);
});
