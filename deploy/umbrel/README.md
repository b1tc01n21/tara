# TARA Wallet for Umbrel Pro

TARA monitors Bitcoin mainnet wallets using public account keys. On first launch, choose the data sources for this Umbrel installation. The local mempool comes first by default, followed by mempool.space. TARA tries enabled sources in order. If a price is unavailable, TARA displays a dash and continues to show Bitcoin balances and transactions.

The terms of use allow free use on your own Umbrel and distribution through the official Umbrel App Store. TARA’s source code is available for inspection. The full terms and third-party licenses are available in **Settings → Licenses**.

## Test a local package

1. Install TARA on your Umbrel. To use local blockchain data, install **mempool** from the Umbrel App Store and wait for Bitcoin and electrs to finish syncing.
2. If the earlier Docker Compose preview is running, export an encrypted `.tara` backup from the preview first. Then run `docker compose stop` in the preview directory on your Umbrel to free port 18443.
3. **Copy the package to your Umbrel.** Connect your computer to the same network. Replace `umbrel.local` in the commands below if you use a different local hostname or IP address.

   On a Mac, find `tara-wallet-umbrel.tar.gz` in Finder and double-click to extract it. Open Terminal with **⌘ + Space**, type `Terminal` and press **Return**. Type `cd` followed by a space, drag the extracted **tara-wallet** folder into Terminal and press **Return**. Paste the following line and press **Return**.

   ```sh
   test -f ./umbrel-app.yml && rsync -av ./ umbrel@umbrel.local:/home/umbrel/umbrel/app-stores/getumbrel-umbrel-apps-github-53f74447/tara-wallet/ && echo "TARA was copied to your Umbrel."
   ```

   On the first connection, confirm the host key belongs to your Umbrel before accepting it. At the password prompt, enter your Umbrel login password and press **Return**. The terminal hides the characters as you type. When the copy completes, continue with step 4. [Umbrel SSH access](https://umbrel.com/support/advanced/ssh-access)

4. **Install the copied app.** In your Umbrel browser session, open **Settings → Advanced settings → Terminal**, choose **umbrelOS** and run the following command. Enter your Umbrel login password if prompted.

   ```sh
   sudo umbreld client apps.install.mutate --appId tara-wallet
   ```

5. Open **TARA** from the Umbrel home screen. The tile uses the connection selected by Umbrel. Local HTTP works without setting up a certificate and sends data unencrypted over the local network. Use HTTPS or the app’s onion address in Tor Browser for an encrypted connection.
6. Choose your data sources and fallbacks, then select **Save and open wallet**. Add the public account key (xpub) from a wallet you know and compare its balance. The switch beside the amount cycles between BTC, sats and fiat when available. Select the wallet row or the amount to view its history.

The local catalog entry is for device testing. A catalog update may replace it. The archive contains the files needed to copy it again. During installation, Umbrel downloads the Node.js image pinned in the package. TARA users do not need a container registry account.

## Update an existing local installation

Run this command from the project root to copy the build and update TARA.

```sh
rsync -av dist/tara-wallet/ umbrel@umbrel.local:/home/umbrel/umbrel/app-stores/getumbrel-umbrel-apps-github-53f74447/tara-wallet/ && ssh -t umbrel@umbrel.local 'sudo umbreld client apps.update.mutate --appId tara-wallet'
```

If you extracted the archive elsewhere, copy it as in step 3. Then open **Settings → Advanced settings → Terminal → umbrelOS** and run:

```sh
sudo umbreld client apps.update.mutate --appId tara-wallet
```

Wait for the update to finish and close older TARA tabs. If you used the browser-storage preview, open TARA once at the original address in the original browser profile. TARA transfers those wallets to your Umbrel and removes the browser copy after confirming the transfer. The same wallets then appear on other devices and over Tor. Opening an empty profile on a phone first still allows the original profile to migrate.

If two older browser profiles contain different wallets, TARA preserves both sets. The second profile can export its wallets as an encrypted backup before switching to the shared wallet collection.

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

For the home-screen tile, the community store manifest points to the PNG in the public TARA repository. The native Umbrel app fetches this file over HTTPS and expects an image response. [Umbrel’s iOS icon loader](https://github.com/getumbrel/umbrel/blob/49652079d1312afec587e706bbaff319e9635851/clients/apple/ios/Sources/Main/AppIcon.swift#L80-L118)

For platform-specific setup instructions, see [local app testing](https://github.com/getumbrel/umbrel-apps/blob/master/.agents/skills/umbrel-test-app/SKILL.md), [local HTTPS](https://umbrel.com/support/basics/accessing-your-umbrel-over-https) and [Tor access](https://umbrel.com/support/basics/remote-access).
