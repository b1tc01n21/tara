# TARA Wallet for Umbrel Pro

TARA monitors Bitcoin mainnet wallets using public account keys. On first launch, choose the data sources for this Umbrel installation. The local mempool comes first by default, followed by mempool.space. TARA tries enabled sources in order. If a price is unavailable, TARA displays a dash and continues to show Bitcoin balances and transactions.

The terms of use allow free use on your own Umbrel and distribution through the official Umbrel App Store. TARA’s source code is available for inspection. The full terms and third-party licenses are available in **Settings → Licenses**.

## Install and update

Add `https://github.com/b1tc01n21/tara` under **Community App Stores**, then open TARA and select **Install**. Existing installations use **Update** in the store. Umbrel periodically refreshes its catalog. Reopen TARA after updating.

Earlier development installations copied a test package into the default catalog. When two catalogs list the same app ID, Umbrel can choose the older one for updates. To check and update an existing installation, run this command from the TARA source checkout on a computer with SSH access to the Umbrel:

```sh
bash scripts/update_umbrel.sh
```

The helper compares the installed manifest and the catalog Umbrel will use. If necessary, it registers the publisher’s store and waits for its release to appear. It moves only a matching untracked 0.1.x test listing to a recovery directory outside the catalog. Umbrel then updates the installed app in place. The helper prints the resulting version. An optional argument selects another SSH destination.

## Backup compatibility

The encrypted file format is versioned independently of the app. Existing wallets and their protection are validated before replacement. Missing optional preferences receive defaults. When available data providers change, TARA retains supported selections and leaves newly introduced external sources disabled. A backup without source settings keeps the installation’s source settings. If all backed-up blockchain providers have been retired, the replacement is the local node.

For later format changes, keep the old reader or provide a migration before increasing the format version. Test earlier encrypted files against the new release, including a failed restore that preserves the destination.

## Dashboard widgets

Open the widget picker on the Umbrel desktop and find **TARA**. Each widget can be selected independently.

- **Balance** shows the approximate value in the chosen currency and the combined confirmed BTC balance, with eight decimal places, of unlocked wallets.
- **Latest transaction** shows the first time TARA saw a pending transaction or the block time of a confirmed transaction. Each wallet’s chosen start date applies.

Both widgets have two buttons. One shows the number of unlocked wallets. The other shows counts of received (↙) and sent (↗) transactions since each wallet’s start date. Transfers between your own wallets are excluded from these counts. Either button opens the TARA home screen. Locking the app or hiding amounts also hides wallet and transaction counts.

For fiat values, TARA tries the enabled price sources in order. It refreshes the rate after five minutes. While fetching a rate or during a temporary outage, the last known rate can be used for up to one hour. If no rate is available, the BTC balance remains visible. Turning off all current price sources hides the fiat value.

Widgets normally poll every ten seconds. The balance widget retries after two seconds while waiting for its first rate and can show a recently cached rate immediately. While Umbrel is polling a widget, TARA starts at most one shared wallet sync per minute and lets any sync in progress finish. Sync time depends on the blockchain source. TARA reuses confirmed history and can show pending payments as soon as the source sees them. If a refresh fails, the widget keeps the last successful result.

Umbrel can keep checking wallets without a password after the TARA tab closes. Password-protected wallets contribute to widgets while unlocked in a visible TARA session. Closing or locking that session leaves only the wallets that are still available. If the connection drops, access expires after twelve seconds. Umbrel reflects the change on its next poll.

## Data sources

In **Settings → Blockchain data**, select the pencil beside the source group to edit. Changes apply across browsers on this Umbrel.

With the default **Local mempool on your Umbrel** setting, TARA first queries the electrs address index on the device in batches of up to 20. If that path is unavailable, it tries the local mempool HTTP API. A custom URL overrides the default path. To check the local interfaces with public test data, run:

```sh
ssh -t umbrel@umbrel.local 'sudo docker exec tara-wallet_web_1 node /app/backend/check-local.mjs'
```

The check queries the same public address through mempool and Electrs. A successful TCP connection means the TARA container reached Electrs. The next lines show the protocol handshake, block height and address history. On timeout, the final line names the pending request. Local Electrum port 50001 uses TCP. Browser HTTPS applies to the connection from your device to TARA.

If the check times out at `server.version`, TARA is waiting for the first Electrum protocol response. Even with an up-to-date block index, Electrs 0.11.1 can take several seconds while checking pending transactions against Bitcoin Core. TARA allows the local service up to 45 seconds for this step. [Umbrel users’ timing reports](https://github.com/getumbrel/umbrel-apps/issues/6369)

If Electrs reports **unavailable index**, open **Electrs** on Umbrel. During initial indexing it may display “Connecting to Electrs server…”. This command shows the most recently logged block heights:

```sh
ssh -t umbrel@umbrel.local 'sudo docker logs --tail 200 electrs_electrs_1 2>&1 | grep -Eo "height=[0-9]+" | tail -3'
```

If the heights are increasing, let indexing continue. Refresh the wallet when Electrs reaches the current block height and answers address queries.

- Select each source you want to use. Newly enabled sources appear after the ones already enabled. Drag a source by its handle to change its priority. On first launch, confirm with **Save and open wallet**. Later changes are saved automatically.
- **Blockchain data** determines which servers receive address or script-hash queries. To keep all wallet lookups on your device, enable only the local source using its default address. If an enabled source fails, the next one starts its own scan. TARA saves the result after a complete scan.
- **Bitcoin price** and **Price history** have separate lists. Either can be switched off by clearing all its sources. The optional Kraken backfill supplies missing historical prices. Price requests include currency and time information only.
- Use the pencil beside a source to edit its URL. Enable **Custom API** or a custom Electrum server for an additional service. The endpoint must match the selected format. TARA supports Esplora for blockchain data and the mempool format for custom spot and historical prices. Kraken backfill expects Kraken’s OHLC format. You can enter a v3 onion address without a scheme. TARA uses Umbrel’s SOCKS proxy for onion addresses. If a request fails, the configured source order applies. Use the default-address action to restore a built-in endpoint.
- Updating from version 0.1.4 preserves the previous selection. On the next save, the checked sources and their order take effect.
- After removing mempool, restart TARA so Umbrel refreshes the installation status.

## Storage and access

All devices signed in to TARA through the same Umbrel share the same wallet collection. The service encrypts its data file with AES-256-GCM and stores the storage key on the Umbrel. An additional app or wallet password applies across devices. Each session unlocks separately. Open sessions check for changes every three seconds while in the foreground. Concurrent edits are checked for conflicts.

The wallet collection includes public account keys and the last complete sync. The browser holds the open wallet in memory. Esplora services receive derived addresses. Electrum services receive their script hashes. Opening TARA over Tor protects the connection to your Umbrel. Your Umbrel contacts the configured data sources.

### Refreshing password-protected wallets

Unlock an existing protected wallet once after updating to enable background syncing on this Umbrel. During **Refresh all** and automatic startup refreshes, Umbrel can then check addresses and transactions for locked wallets. It encrypts the public account keys and last successful result separately with a device key. An administrator with access to both that key and the stored data can read those watch-only records. The wallet password protects its views, hidden names and separately encrypted wallet documents. After restoring to another Umbrel, unlock the wallet once on that device to enable background syncing there.

An unlocked protected wallet has a **Change password** action under wallet management. With trusted HTTPS, a compatible browser can set up a passkey for device-assisted app unlock. The encrypted unlock helper is tied to that browser origin. The app password field also supports the device’s password manager.

### Icons and images

The package includes the TARA icons, Bitcoin and Lightning artwork, and both donation QR codes. The splash screen and donation page load their images from your Umbrel.

The native Umbrel iPhone app uses the installed manifest’s `icon` URL for the tile, header and loading screen. TARA links directly to the packaged SVG at a pinned GitHub revision. The URL must return `image/svg+xml` over HTTPS without redirects to support older clients as well. When the icon changes, update the revision so the iPhone loads the new artwork. [Umbrel’s SVG-only loader](https://github.com/getumbrel/umbrel/blob/35152f5948cf/clients/apple/ios/Sources/Main/AppIcon.swift#L77-L99)

For platform-specific setup instructions, see [local app testing](https://github.com/getumbrel/umbrel-apps/blob/master/.agents/skills/umbrel-test-app/SKILL.md), [local HTTPS](https://umbrel.com/support/basics/accessing-your-umbrel-over-https) and [Tor access](https://umbrel.com/support/basics/remote-access).
