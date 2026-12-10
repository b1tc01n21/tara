import {scan} from './watch.mjs';
import {widgetLabels} from './widget-strings.mjs';
import {readFileSync, renameSync, writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {setTimeout as delay} from 'node:timers/promises';

const refreshInterval = 60_000;
const sessionLifetime = 12_000;
const countKeys = ['wallets', 'received', 'sent'];
const integer = Number.isSafeInteger;
const timestamp = value => integer(value) && Math.abs(value) <= 8.64e15;
// Flutter sends a language with an optional script and region, e.g. zh-Hant-TW.
const localeTag = value => typeof value === 'string' &&
  /^[a-z]{2,3}(?:-[A-Z][a-z]{3})?(?:-(?:[A-Z]{2}|[0-9]{3}))?$/.test(value);

function validSummary(s) {
  return s && integer(s.balance) && countKeys.every(key => integer(s[key]) && s[key] >= 0) &&
    s.wallets <= 100 && typeof s.complete === 'boolean' &&
    (timestamp(s.at) || (!s.complete && s.at === null)) &&
    (s.latestConfirmations == null || (timestamp(s.latestAt) &&
      integer(s.latestConfirmations) && s.latestConfirmations >= 0)) &&
    (s.latestAt == null || timestamp(s.latestAt)) && (s.latest == null || timestamp(s.latest.time)) &&
    (s.recent == null || (Array.isArray(s.recent) && s.recent.length <= 3 &&
      s.recent.every(tx => tx && typeof tx.confirmed === 'boolean' &&
        (tx.time === null || timestamp(tx.time)))));
}

function latestTime(summary) {
  if ('latestAt' in summary) return summary.latestAt;
  if ('latest' in summary) return summary.latest?.time;
  // Older tabs send a pending-first list. Three pending rows can displace a newer confirmation.
  const recent = summary.recent ?? [];
  if (recent.length === 3 && recent.every(tx => !tx.confirmed)) return null;
  const times = recent.map(tx => tx.time).filter(timestamp);
  return times.length ? Math.max(...times) : null;
}

function latestConfirmations(summary) {
  if ('latestAt' in summary) return summary.latestConfirmations ?? null;
  // An older session can identify a pending payment but did not report block heights.
  return summary.latest?.confirmed === false ? 0 : null;
}

function timeLabel(time, now, language) {
  if (!timestamp(time)) return '—';
  const minutes = Math.max(0, Math.floor((now - time) / 60_000));
  if (minutes >= 1440) {
    return new Intl.DateTimeFormat(language, {year:'numeric', month:'2-digit', day:'2-digit',
      calendar:'gregory', timeZone:'UTC'}).format(time);
  }
  const format = new Intl.RelativeTimeFormat(language, {style:'short', numeric:'auto'});
  if (minutes >= 60) return format.format(-Math.floor(minutes / 60), 'hour');
  if (minutes > 0) return format.format(-minutes, 'minute');
  return format.format(0, 'second');
}

export function renderWidget(id, view, now = Date.now()) {
  const {summary, state} = view;
  const region = localeTag(view.locale) ? view.locale : null;
  const language = /^[a-z]{2,3}$/.test(view.language) ? view.language : region?.split('-')[0] ?? 'de';
  const labels = widgetLabels(language === 'fil' ? 'tl' : language);
  const locale = region?.split('-')[0] === language ? region : language;
  const formats = [locale, ...({arz:['ar-EG'], pnb:['pa-Arab-PK'], pcm:['en-NG'], yue:['zh-Hant-HK']}[language] ?? []), 'en'];
  const wallets = state === 'empty' ? 0 : state ? null : summary?.wallets;
  const available = wallets > 0;
  const ready = available && summary.complete;
  const number = new Intl.NumberFormat(formats);
  const languageInfo = new Intl.Locale(locale);
  const rtl = (languageInfo.getTextInfo?.() ?? languageInfo.textInfo).direction === 'rtl';
  // The host renders plain strings. Isolate RTL lines so neutral punctuation and
  // numbers keep the reading order of the wallet language on an LTR desktop.
  const line = text => rtl && text ? '\u2067' + text + '\u2069' : text;
  function counter(arrow, value) {
    const count = ready ? number.format(value) : wallets === 0 ? number.format(0) : '—';
    const pair = arrow + '\u00a0' + count;
    return rtl ? '\u2066' + pair + '\u2069' : pair;
  }
  const walletLabel = (wallets == null ? '—' : number.format(wallets)) + ' ' + (wallets === 1 ? labels.wallet : labels.wallets);
  const directions = counter('↙', summary?.received) + '\u2003' + counter('↗', summary?.sent);
  const base = {type:'text-with-buttons', refresh:'10s', link:'/', buttons:[
    {text:line(walletLabel), link:'/'}, {text:line(directions), link:'/'},
  ]};
  const activityTime = id === 'transactions';
  if (!activityTime && (state === 'empty' || (!state && view.empty === true && wallets === 0))) {
    return {...base, title:line(labels.empty), text:line(labels.add)};
  }
  if (!ready) {
    const message = (state === 'empty' ? labels.noWallet : labels[state]) ?? (available ? labels.incomplete : labels.noWallet);
    return {...base, title:line(activityTime ? labels.latest : labels.balance), text:line(message)};
  }
  if (activityTime) {
    return {...base, title:line(labels.latest), text:line(timeLabel(latestTime(summary), now, formats))};
  }
  const balance = summary.balance / 1e8;
  const btc = new Intl.NumberFormat(formats, {minimumFractionDigits:8, maximumFractionDigits:8}).format(balance);
  let title = labels.balance;
  if (view.fiat !== false && /^[A-Z]{3}$/.test(view.currency)) {
    title = Number.isFinite(view.rate) && view.rate > 0
      ? '≈ ' + new Intl.NumberFormat(formats, {style:'currency', currency:view.currency,
          currencyDisplay:'code'}).format(balance * view.rate)
      : view.currency + ' · ' + (view.rateFailed ? labels.error : labels.noRate);
  }
  // The desktop template has 226 px for the bold line. At four integer
  // digits use its smaller field for the full number and keep BTC prominent.
  if (Math.abs(balance) >= 1000) return {...base, title:line(title), text:'BTC', subtext:line(btc)};
  return {...base, title:line(title), text:line(btc + ' BTC')};
}

export function widgetService({port, settings, settingsDir, run = scan, now = Date.now}) {
  const tabs = new Map();
  let demand = -Infinity;
  let nextScan = 0;
  let job;
  let cached;
  let generation = 0;
  let priority = 0;
  const quotes = new Map();
  // Umbrel fetches widgets server to server, including when every TARA tab is closed.
  const localeFile = join(settingsDir, 'widget-locale');
  let lastLocale;
  try {
    const saved = readFileSync(localeFile, 'utf8');
    if (localeTag(saved)) lastLocale = saved;
  } catch (error) {
    if (error.code !== 'ENOENT') console.warn('Widget locale unavailable:', error.code);
  }

  const quoteFile = join(settingsDir, 'widget-quote');
  function saveFile(file, content) {
    const temp = file + '.' + process.pid + '.tmp';
    try {
      writeFileSync(temp, content, {mode:0o600});
      renameSync(temp, file);
    } catch (error) { console.warn('Widget display cache unavailable:', error.code); }
  }
  function allowedPrices(config) {
    return !config.needsSelection && (!config.priority || config.priority.price.some(row => row.enabled));
  }
  function recent(at) { return integer(at) && at <= now() && now() - at < 3_600_000; }
  function rememberRate(currency, rate, at, config, persist = true) {
    if (!/^[A-Z]{3}$/.test(currency) || !Number.isFinite(rate) || rate <= 0 ||
        !recent(at) || !allowedPrices(config)) return;
    const entry = quotes.get(currency) ?? {};
    if (entry.at >= at) return;
    Object.assign(entry, {rate, at, retryAt:at + 300_000, disabled:false, failed:false});
    quotes.set(currency, entry);
    if (persist) saveFile(quoteFile, JSON.stringify({currency, rate, at, revision:config.revision}));
  }
  try {
    const saved = JSON.parse(readFileSync(quoteFile, 'utf8'));
    const config = settings.read();
    if (saved.revision === config.revision) rememberRate(saved.currency, saved.rate, saved.at, config, false);
  } catch (error) {
    if (error.code !== 'ENOENT') console.warn('Widget rate unavailable:', error.code ?? 'invalid cache');
  }
  function rememberDisplay(view) {
    const locale = view.locale ?? view.language;
    if (localeTag(locale) && locale !== lastLocale) {
      saveFile(localeFile, locale);
      lastLocale = locale;
    }
    if (view.fiat !== false && view.rate != null) {
      rememberRate(view.currency, view.rate, view.rateAt, settings.read());
    }
  }

  async function render(id, view) {
    view = {...view, locale:view.locale ?? lastLocale};
    if (id !== 'activity' || view.state || !view.summary?.wallets || view.fiat === false ||
        !/^[A-Z]{3}$/.test(view.currency)) return renderWidget(id, view, now());
    const config = settings.read();
    if (!allowedPrices(config)) return renderWidget(id, {...view, fiat:false}, now());
    const currency = view.currency;
    const entry = quotes.get(currency) ?? {retryAt:0};
    quotes.set(currency, entry);
    if (!entry.loading && entry.retryAt <= now()) {
      // Allow the worker to try every configured provider, including Tor timeouts.
      entry.loading = run(port(), {quote:currency}, AbortSignal.timeout(240_000)).then(result => {
        if (quotes.get(currency) !== entry) return;
        entry.disabled = result.enabled === false;
        if (!entry.disabled) {
          if (!(Number.isFinite(result.rate) && result.rate > 0)) throw Error('invalid rate');
          rememberRate(currency, result.rate, now(), config);
        }
        entry.failed = false;
        entry.retryAt = now() + 300_000;
      }).catch(() => {
        entry.failed = true;
        entry.retryAt = now() + 30_000;
      }).finally(() => { entry.loading = null; });
    }
    if (view.summary.complete && !recent(entry.at) && entry.loading) {
      // A quick local response can populate the first widget frame. Slow
      // sources continue in the background without holding up the BTC value.
      await Promise.race([entry.loading, delay(850, undefined, {ref:false})]);
    }
    const hasRate = recent(entry.at);
    const widget = renderWidget(id, {...view, rate:hasRate ? entry.rate : null,
      rateFailed:entry.failed, fiat:!entry.disabled}, now());
    if (view.summary.complete && !hasRate && entry.loading) widget.refresh = '2s';
    return widget;
  }
  const wanted = () => now() - demand < 35_000;
  const due = summary => summary.wallets > 0 && (!summary.complete || now() - summary.at >= refreshInterval);
  const vault = (method, options = {}) => fetch('http://127.0.0.1:' + port() + '/api/vault', {
    redirect:'error', ...options, method, headers:{'X-Tara-Vault':'1', ...options.headers},
  });
  async function revision() {
    const res = await vault('HEAD');
    const tag = res.headers.get('etag');
    if (!res.ok || !tag) throw Error('vault unavailable');
    return tag;
  }
  function reset() {
    generation++;
    job?.abort();
    cached = null;
    quotes.clear();
    nextScan = 0;
    for (const tab of tabs.values()) clearTimeout(tab.timer);
    tabs.clear();
  }
  function remember(id, entry) {
    clearTimeout(tabs.get(id)?.timer);
    tabs.set(id, entry);
    // Keep only the sequence number briefly so a delayed POST cannot reopen a closed view.
    entry.timer = setTimeout(() => {
      delete entry.view;
      entry.timer = setTimeout(() => tabs.delete(id), 60_000).unref();
    }, sessionLifetime).unref();
  }
  function visible(tag) {
    let selected;
    for (const tab of tabs.values()) {
      if (tab.tag === tag && tab.view && now() - tab.updated < sessionLifetime &&
          (!selected || tab.priority > selected.priority)) selected = tab;
    }
    return selected;
  }

  async function session(req, res) {
    function reply(code, body = {}) {
      res.writeHead(code, {'Content-Type':'application/json'});
      res.end(JSON.stringify(body));
    }
    if (req.method !== 'POST' || req.headers['x-tara-widget'] !== '1' ||
        req.headers['sec-fetch-site'] === 'cross-site' || req.headers['content-type'] !== 'application/json') {
      return reply(403);
    }
    let bytes = 0;
    const chunks = [];
    for await (const chunk of req) {
      bytes += chunk.length;
      if (bytes > 4096) return reply(413);
      chunks.push(chunk);
    }
    let body;
    try { body = JSON.parse(Buffer.concat(chunks)); } catch { return reply(400); }
    if (body?.display) {
      const view = body.display;
      if (!localeTag(view.locale) || view.locale.split('-')[0] !== view.language) return reply(400);
      if (req.headers['if-match'] !== await revision()) return reply(409);
      rememberDisplay(view);
      return reply(204);
    }
    if (!body || !/^[0-9a-f]{32}$/.test(body.tab) || !integer(body.seq)) return reply(400);
    const tag = body.view === null ? null : await revision();
    const previous = tabs.get(body.tab);
    if (previous && previous.seq >= body.seq) return reply(204);
    if (!previous && tabs.size >= 64) return reply(429);
    if (body.view === null) {
      remember(body.tab, {seq:body.seq});
      return reply(200);
    }
    if (!wanted() || req.headers['if-match'] !== tag) return reply(409);
    const view = body.view;
    if (!view || !/^[a-z]{2,3}$/.test(view.language) || !['sats','BTC'].includes(view.unit) ||
        (view.locale != null && (!localeTag(view.locale) || view.locale.split('-')[0] !== view.language)) ||
        !validSummary(view.summary) || typeof body.busy !== 'boolean') return reply(400);
    // Discard transaction details sent by an older tab before retaining its view.
    const summary = view.summary;
    view.summary = {wallets:summary.wallets, complete:summary.complete, balance:summary.balance,
      at:summary.at,
      received:summary.received, sent:summary.sent,
      latestAt:latestTime(summary) ?? null, latestConfirmations:latestConfirmations(summary)};
    // A routine heartbeat in another window must not take over a newly unlocked view.
    const changed = !previous?.view || previous.tag !== tag ||
      JSON.stringify(previous.view) !== JSON.stringify(view);
    remember(body.tab, {seq:body.seq, updated:now(), tag, view, priority:changed ? ++priority : previous.priority});
    if (visible(tag)?.view === view) rememberDisplay(view);
    const refresh = visible(tag)?.view === view && due(view.summary) && !body.busy && !job && now() >= nextScan;
    if (refresh) nextScan = now() + refreshInterval;
    reply(200, {refresh});
  }

  async function baseline(tag) {
    const response = await vault('GET');
    if (response.headers.get('etag') !== tag || !response.ok) {
      await response.body?.cancel();
      throw Error('vault changed');
    }
    if (response.status === 204) return {state:'empty'};
    const wrapper = await response.json();
    if (wrapper.password) return {state:wrapper.amountsHidden ? 'hidden' : 'locked'};
    const {preferences, accounts} = wrapper.data;
    const language = preferences.language;
    if (wrapper.amountsHidden) return {state:'hidden', language};
    if (!accounts.length) return {state:'empty', language};
    const open = accounts.filter(row => row.privacy === 'open' && row.account);
    const summary = await run(port(), {accounts:open.map(row => row.account)}, AbortSignal.timeout(30_000));
    return {summary, unit:preferences.unit, language:preferences.language,
      currency:preferences.currency ?? 'EUR', fiat:preferences.fiat !== false};
  }

  async function refresh(tag, signal) {
    const response = await vault('GET', {signal});
    if (response.status !== 200 || response.headers.get('etag') !== tag) {
      await response.body?.cancel();
      return;
    }
    const wrapper = await response.json();
    if (wrapper.password || wrapper.amountsHidden) return;
    const {preferences, accounts} = wrapper.data;
    let changed = false;
    for (const row of accounts) {
      if (row.privacy !== 'open' || !row.account) continue;
      const {keys, snapshot} = row.account;
      if (snapshot && now() - Date.parse(snapshot.time) < refreshInterval) continue;
      if (signal.aborted || visible(tag) || await revision() !== tag) return;
      if (!wanted()) break;
      try {
        row.account.snapshot = await run(port(), {keys, snapshot, gap:preferences.gapLimit ?? 100}, signal);
        changed = true;
      } catch {
        if (signal.aborted) return;
        // A failed source leaves this wallet's last successful data and timestamp in place.
      }
    }
    if (!changed || signal.aborted || visible(tag)) return;
    // A concurrent edit, password change or manual sync always wins over this background result.
    const saved = await vault('PUT', {signal, headers:{'If-Match':tag, 'Content-Type':'application/octet-stream'},
      body:JSON.stringify(wrapper)});
    await saved.body?.cancel();
  }

  async function read(id) {
    demand = now();
    for (let attempt = 0; attempt < 2; attempt++) {
      const tag = await revision();
      const sessionView = visible(tag)?.view;

      const currentGeneration = generation;
      if (!sessionView && cached?.tag !== tag) {
        const entry = {tag, promise:baseline(tag)};
        cached = entry;
        entry.promise.catch(() => { if (cached === entry) cached = null; });
      }
      const view = sessionView ?? await cached.promise;
      if (currentGeneration !== generation || await revision() !== tag) continue;
      if (!view.state && due(view.summary) && !visible(tag) && !settings.read().needsSelection &&
          !job && now() >= nextScan) {
        const controller = new AbortController();
        job = controller;
        nextScan = now() + refreshInterval;
        refresh(tag, controller.signal).catch(() => {}).finally(() => { if (job === controller) job = null; });
      }
      const active = visible(tag)?.view;
      const rendered = await render(id, active ?? view);
      if (currentGeneration === generation && await revision() === tag &&
          active === visible(tag)?.view && (!sessionView || active)) return rendered;
    }
    return errorWidget(id);
  }
  function errorWidget(id) { return renderWidget(id, {state:'error', locale:lastLocale}, now()); }
  return {wanted, reset, session, read, errorWidget};
}
