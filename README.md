# TARA Wallet for Umbrel

Track multiple Bitcoin wallets on your own Umbrel. See their balances, transactions and performance over time.

TARA is a free, watch-only app for Bitcoin mainnet. Add the public account key from each wallet you want to monitor. Your private keys stay in the original wallet, where you sign payments. TARA uses no tracking.

## Installation

Open the App Store on your Umbrel. From the Community App Stores menu, add this repository URL, then open the TARA store and install **TARA**.

```text
https://github.com/b1tc01n21/tara
```

On first launch, choose your data sources. TARA can use a mempool instance on your Umbrel, public providers or a server you specify. Enable only local blockchain sources to keep address lookups on your Umbrel. External blockchain providers can see the addresses or script hashes they receive. You can change the sources and their priority in **Settings**.

For an existing installation, open TARA in the Umbrel App Store and choose **Update**. The store package and GitHub release use the same version. If Umbrel still lists a 0.1.x test version, use the [catalog update helper](deploy/umbrel/README.md#install-and-update). [Release history](CHANGELOG.md)

## Wallet overview

- View balances in BTC or sats. Enable a price source to see their approximate value in your preferred currency.
- See confirmed and pending transactions. Choose a start date for the performance chart.
- Add either dashboard widget to your Umbrel home screen for the combined balance of unlocked wallets or the time of the latest transaction.

Devices signed in to the same Umbrel share the same wallets and settings. Local HTTP traffic is unencrypted. Use HTTPS or the app’s onion address in Tor Browser for an encrypted connection. You can export your wallets and settings in a password-protected backup. To restore it, you need the file and its backup password.

## Screenshots

All balances, transactions and prices below are sample data.

**Two wallets, one balance.** Everyday holds 0.021 BTC and Reserve holds 0.189 BTC. The total at the top shows 0.21 BTC across the two unlocked wallets.

![Two unlocked wallets in TARA with a combined balance of 0.21 BTC](deploy/umbrel/gallery/overview.png)

**Value history.** Follow the BTC balance, wallet value in fiat and Bitcoin price over the same period. In this example, the remaining 0.021 BTC is worth approximately USD 2,100 at the sample exchange rate.

![TARA value history chart with the wallet value, BTC balance and exchange rate](deploy/umbrel/gallery/history.png)

<details>
<summary>Choose and prioritize data sources</summary>

TARA tries the enabled providers from top to bottom. In this example, mempool on Umbrel comes first and mempool.space is the fallback. Turn off external providers to keep blockchain lookups on your own node.

![Local mempool selected first and mempool.space selected second in the blockchain source list](deploy/umbrel/gallery/sources.png)

</details>

<details>
<summary>Privacy and encrypted backups</summary>

Set an app password, choose which wallets contribute to the total by unlocking them, and export your wallets and settings together in a password-protected backup.

![TARA’s encrypted backup dialog with password and confirmation fields](deploy/umbrel/gallery/settings.png)

</details>

## Website and support

Open the official TARA website in Tor Browser. Contact b1tc01n21 on Nostr for support, or report a reproducible problem on GitHub. Use sample data in public screenshots. [TARA website in English](http://gxlnrd3syk7b6pohku6zvq4ipsr44law2xgjqn6cxcou5movtom52bid.onion/en/tara/) · [Nostr profile](https://primal.net/p/npub1zv4nrgvha2cycmtrw4kavs3adu8lkjtuc8qy5hcjugj503ec6qfsylxjx3) · [GitHub issues](https://github.com/b1tc01n21/tara/issues)

## Build

The web build uses Flutter 3.47.8 with Dart 3.13.7, Bash, Python 3, gzip and tar. Put Flutter on your PATH or set `TARA_FLUTTER_DIR` to its SDK directory. Run this command from the repository root.

```sh
bash scripts/build_web.sh
```

The build produces `dist/tara-wallet/` and `dist/tara-wallet-umbrel-<version>.tar.gz` using the version in the Umbrel manifest. The same archive is available as `dist/tara-wallet-umbrel.tar.gz` for tools that use a fixed filename. The top-level `tara-wallet/` directory is the installable Umbrel community store package. Backend tests use Node.js 24. [Latest release and downloads](https://github.com/b1tc01n21/tara/releases/latest) · [Local installation and update guide](deploy/umbrel/README.md)

### Container image for Umbrel packaging

The Dockerfile packages the release's compiled web app and backend for both amd64 and arm64. From a public checkout containing the installable `tara-wallet/` package, build a local image for the host architecture with:

```sh
docker build -f deploy/umbrel/Dockerfile -t tara-wallet:local tara-wallet/
```

The container runs as UID 1000. The web service listens on port 8080 and the two dashboard widgets on port 8081. Mount persistent directories at `/app/settings` and `/app/vault`. The [community store Compose file](tara-wallet/docker-compose.yml) shows Umbrel's proxy and data-source settings. When packaging the image, the web and backend files are already inside it.

## Author and license

© b1tc01n21. The official app is free to use on your own Umbrel. Its source is available for inspection, and the official Umbrel App Store has permission to distribute it. You can read TARA’s terms and third-party licenses in **Settings → Licenses**. [Terms of use](LICENSE)
