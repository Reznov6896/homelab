# Pull requests and other repositories

Eight pull requests sent to the software this server runs, from September to December 2026. State on 26 December.

## Merged

| Date | Project | Change |
| --- | --- | --- |
| Oct | [async_upnp_client #328](https://github.com/StevenLooman/async_upnp_client/pull/328), used by Home Assistant and Music Assistant | Skipping inside a track no longer waits for a `Play` that the device doesn't need: 10.3 s before, 0.4 s after, on one soundbar. 8 new tests. Released in 0.49.0 |
| Oct | [Music Assistant #7067](https://github.com/music-assistant/server/pull/7067) | Brings that release into Music Assistant |
| Dec | [Music Assistant frontend #3731](https://github.com/music-assistant/frontend/pull/3731) | Lyrics keep following after a late seek, 3 new tests. Merged into the branch of [#3643](https://github.com/music-assistant/frontend/pull/3643), which is still open |

## Waiting for a review

| Date | Project | Change |
| --- | --- | --- |
| Oct | [philips-airpurifier-coap #399](https://github.com/kongo09/philips-airpurifier-coap/pull/399) | Auto mode and current temperature on the CX3120 |
| Nov | [Music Assistant frontend #3180](https://github.com/music-assistant/frontend/pull/3180) | Black theme for OLED screens |
| Dec | [Scrutiny #1161](https://github.com/AnalogJ/scrutiny/pull/1161) | Ghost NVMe entries after the drives are renumbered |

## Closed without being merged

| Date | Project | Change | Why |
| --- | --- | --- | --- |
| Sep | [CasaOS #2583](https://github.com/IceWhaleTech/CasaOS/pull/2583) | Out-of-bounds read that crashes the main service | Duplicate: [#2582](https://github.com/IceWhaleTech/CasaOS/pull/2582), by another contributor, had the same fix three days earlier |
| Nov | [Home Assistant frontend #55911](https://github.com/home-assistant/frontend/pull/55911) | Black option for OLED screens | The maintainers want this kept in custom themes |

The CasaOS crash hit this server 170 times in 12.3 days. With the fix of #2582 built here, there were none in the next 21.5 days, and the measurement was posted there.

## Reported

[CasaOS #2588](https://github.com/IceWhaleTech/CasaOS/issues/2588), October: the CLI fails to start about once in 1,000 runs, traced to UPX 3.96. No answer yet.

## Other repositories

- [git-privacy-check](https://github.com/Reznov6896/git-privacy-check): looks for addresses, names and secrets in a repository before it's pushed
- [Smart plug energy cards](https://github.com/Reznov6896/home-assistant-plug-energy-cards) for Home Assistant
- [Hue scenes without the bridge](https://github.com/Reznov6896/home-assistant-hue-scenes)
- [Reolink camera dashboard](https://github.com/Reznov6896/home-assistant-reolink-dashboard) with push-to-talk
- [Fingerbot over Bluetooth](https://github.com/Reznov6896/home-assistant-gl-fingerbot)
- [DDC/CI codes for an ASUS monitor](https://github.com/Reznov6896/asus-xg27aqwmg-ddc)
