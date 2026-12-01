# Barehop
Minimal PowerShell deployment of a two-server AmneziaWG cascade (RU direct / other IPv4 via exit).

Experimental MVP for two clean, dedicated Debian 13 or Ubuntu 24.04 VPS with public IPv4, systemd and root SSH. PowerShell 7 and OpenSSH on the controller. No Docker or management daemon.
Upstream: https://github.com/bivlked/amneziawg-installer (v6.4.1), including its CASCADE.md routing script. The upstream installer changes kernel, firewall and system settings; do not run on a production/shared server. Use provider console access as a fallback.

Run `pwsh -File ./barehop.ps1`. Supply two public IPv4 addresses and non-overlapping VPN networks in CIDR (e.g. 172.16.17.0/24 and 172.16.61.0/24). SSH port 22 for MVP. A dedicated SSH key is created in ~/.ssh if needed; install its public key manually as prompted and verify host fingerprints against the provider console. No password storage or automatic SSH configuration changes.

The installer uses --yes --no-reboot and treats exit 75 as a reboot request, waiting for a different boot ID before resuming. Nodes are installed sequentially to keep console output simple. A failed stage stops deployment; rerun with the same inputs. No forced reinstall. The guide's IPv4-only setup disables IPv6 on both servers. Do not use this on IPv6-dependent VPS.

After deployment, create ordinary client profiles on entry using upstream manage_amneziawg.sh. Test from a real client against a Russian and a foreign IP, and repeat after reboot and exit outage. The MVP has not been tested on live VPS; do not rely on it for leak-sensitive traffic until these tests pass. No automatic teardown.
