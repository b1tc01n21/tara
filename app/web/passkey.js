// Device unlock is optional. Only the credential handle and an authenticated
// ciphertext are retained on this origin. Face ID / Touch ID stays with the OS.
(() => {
  const name = 'tara.app.passkey.v1';
  const encode = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes)));
  const decode = text => Uint8Array.from(atob(text), c => c.charCodeAt(0));
  const associated = new TextEncoder().encode('TARA app unlock v1|' + location.origin);
  const marker = () => JSON.parse(localStorage.getItem(name) || 'null');
  async function available() {
    try {
      localStorage.getItem(name);
      if (!isSecureContext || !crypto.subtle || !globalThis.PublicKeyCredential ||
          !navigator.credentials || !await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable()) return false;
      const caps = await PublicKeyCredential.getClientCapabilities?.();
      return caps?.['extension:prf'] !== false;
    } catch {return false;}
  }
  async function material(id, salt) {
    const credential = await navigator.credentials.get({publicKey:{
      challenge:crypto.getRandomValues(new Uint8Array(32)), timeout:60000,
      allowCredentials:[{type:'public-key',id}], userVerification:'required',
      extensions:{prf:{eval:{first:salt}}}
    }});
    return credential?.getClientExtensionResults().prf?.results?.first;
  }
  async function wrapKey(bytes) {
    if (!bytes || bytes.byteLength !== 32) throw Error('PRF unavailable');
    try {return await crypto.subtle.importKey('raw',bytes,'AES-GCM',false,['encrypt','decrypt']);}
    finally { new Uint8Array(bytes).fill(0); }
  }
  async function save(key) {
    if (key.length !== 64) throw Error('Invalid app key');
    const salt=crypto.getRandomValues(new Uint8Array(32));
    const created=await navigator.credentials.create({publicKey:{
      challenge:crypto.getRandomValues(new Uint8Array(32)),rp:{name:'TARA Wallet'},
      user:{id:crypto.getRandomValues(new Uint8Array(32)),name:'TARA Wallet',displayName:'TARA Wallet'},
      pubKeyCredParams:[{type:'public-key',alg:-7},{type:'public-key',alg:-257}],
      authenticatorSelection:{authenticatorAttachment:'platform',userVerification:'required'},
      timeout:60000,attestation:'none',extensions:{prf:{eval:{first:salt}}}
    }});
    const result = created?.getClientExtensionResults().prf;
    if (!result?.enabled && !result?.results?.first) throw Error('PRF unavailable');
    const wrap = await wrapKey(result.results?.first ?? await material(created.rawId,salt));
    const iv=crypto.getRandomValues(new Uint8Array(12));
    const encrypted=await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:associated},wrap,key);
    localStorage.setItem(name,JSON.stringify({id:encode(created.rawId),salt:encode(salt),iv:encode(iv),box:encode(encrypted),vaultSalt:encode(key.slice(32))}));
  }
  async function load() {
    const m=marker();
    if (!m) throw Error('Missing credential');
    const wrap=await wrapKey(await material(decode(m.id),decode(m.salt)));
    return new Uint8Array(await crypto.subtle.decrypt({name:'AES-GCM',iv:decode(m.iv),additionalData:associated},wrap,decode(m.box)));
  }
  globalThis.taraPasskey=Object.freeze({
    available,save,load,has:() => !!marker(),
    remove() {
      try { localStorage.removeItem(name); } catch { /* Storage may be disabled on this origin. */ }
    },
    check(bytes) {
      try {
        const m=marker();
        if (!m) return;
        const vault = bytes && JSON.parse(new TextDecoder().decode(bytes));
        if (!vault?.password || vault.data.salt !== m.vaultSalt) localStorage.removeItem(name);
      } catch { /* Password unlock also works with blocked browser storage. */ }
    }
  });
})();
