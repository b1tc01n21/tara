import assert from 'node:assert/strict';
import {randomBytes, webcrypto} from 'node:crypto';
import {readFile} from 'node:fs/promises';
import {runInNewContext} from 'node:vm';
import test from 'node:test';

test('device unlock requires the authenticator PRF and rejects a different credential or vault salt', async () => {
  const values = new Map();
  const localStorage = {getItem:k=>values.get(k),setItem:(k,v)=>values.set(k,v),removeItem:k=>values.delete(k)};
  let prf = randomBytes(32);
  const credentials = {
    create: async ({publicKey}) => {
      assert.equal(publicKey.authenticatorSelection.userVerification,'required');
      return {rawId:randomBytes(32),getClientExtensionResults:()=>({prf:{enabled:true}})};
    },
    get: async ({publicKey}) => {
      assert.equal(publicKey.userVerification,'required');
      assert.equal(publicKey.allowCredentials.length,1);
      return {getClientExtensionResults:()=>({prf:{results:{first:Uint8Array.from(prf).buffer}}})};
    }
  };
  const ctx={isSecureContext:true,crypto:webcrypto,navigator:{credentials}, localStorage,
    PublicKeyCredential:{isUserVerifyingPlatformAuthenticatorAvailable:async()=>true},
    location:{origin:'https://test.local'},TextEncoder,TextDecoder,Uint8Array,atob,btoa};
  runInNewContext(await readFile(new URL('../../app/web/passkey.js',import.meta.url),'utf8'),ctx);
  const api=ctx.taraPasskey;
  assert.equal(await api.available(),true);
  const secret=randomBytes(64);
  await api.save(secret); assert.equal(api.has(),true);
  assert.ok(![...values.values()][0].includes(secret.subarray(0,32).toString('base64')));
  assert.deepEqual(Buffer.from(await api.load()),secret);
  prf=randomBytes(32);await assert.rejects(api.load());
  api.check(new TextEncoder().encode(JSON.stringify({password:true,data:{salt:'another salt'}})));
  assert.equal(api.has(),false);
  ctx.isSecureContext=false;assert.equal(await api.available(),false);
});
