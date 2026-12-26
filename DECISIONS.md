# Decisions

Why the server is set up the way it is.

| Question | Choice | Why |
| --- | --- | --- |
| What to back up | Photos, notes and configuration, not the video library | The first can't be replaced, the second can |
| CPU at 100 °C within 20 s | Frequency cap at 80 %, then a thermal pad, a re-tightened heatsink and no cap | It still peaks at 100 °C, but long loads run cooler at full speed |
| Remote access | Tailscale, no open port | The provider gives no public address |
| HTTPS reverse proxy in front of everything | Only a login proxy in front of a few web tools (since 23 Dec 2026), not in front of Home Assistant | Home automation would depend on one more part |
| Moving the apps from the previous server to this NAS | One at a time, each with its backup, monitoring and scheduled jobs | Otherwise a backup or a monitor can go on checking the old machine and stay green |
| Root access for the AI agent | It never gets the `sudo` password. When a command needs it, the agent writes a script and a person runs it | This limits mistakes. It doesn't stop an intruder: the account is in the `docker` group, which amounts to root |
