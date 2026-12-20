# Jetpac live subscription

Cloud scan of public Hysteria2 / Trojan / VLESS pools, filtered for
`sni=maps.google.com` + `insecure=1` so the nodes work with the Jetpac eSIM
line, and republished as a Shadowrocket subscription.

## Subscription URL

```
https://raw.githubusercontent.com/moadmidou2/jetpac-live/main/out/sub.txt
```

Fallback CDN mirror (same file, refreshes within minutes):

```
https://cdn.jsdelivr.net/gh/moadmidou2/jetpac-live@main/out/sub.txt
```

Add it in Shadowrocket: tap `+` -> `Subscribe` -> paste the URL -> Save.
Then open the subscription, pull to refresh, and run the latency test on the
node list. The node with the lowest ping feels fastest on Jetpac (the eSIM
caps downlink at roughly 460 Kbps).

## How it works

- `appveyor.yml` runs `scan.ps1 -OutDir out` on an AppVeyor Windows worker
  every 6 hours (cron `23 */6 * * *` UTC), then `publish.ps1` commits
  `out/sub.txt`, `out/sub-plain.txt` and `out/result.txt` back to `main`
  through the GitHub API (`GH_TOKEN` project secret).
- `.github/workflows/scan.yml` is the same flow for GitHub Actions and is
  kept as a spare; it is currently blocked by a billing lock on the account.
- `sub.txt` is the base64-encoded list of nodes that passed the live 204
  check from the runner (accurate-tested qualifiers first, then all other
  alive Hysteria2 nodes), up to 80 nodes, each with the SNI rewritten to
  `maps.google.com`.
- `result.txt` is the human-readable run summary.
- The runner's own speed/ping numbers come from a datacenter, not Morocco.
  Use them only to shortlist; pick the final node with Shadowrocket's
  latency test on the phone.
