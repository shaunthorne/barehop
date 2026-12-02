# Barehop

Minimal Ansible playbook for a two-server AmneziaWG cascade: RU destinations direct from entry, other IPv4 via exit. No management daemon, Docker, PowerShell wrapper or permanent Barehop directory on VPS.

## Requirements

- Ansible Core 2.16+ on Linux or WSL 2 (controller).
- Two clean dedicated Debian 13 / Ubuntu 24.04 VPS, public IPv4 on the interface, systemd, Python 3, kernel-capable virtualization. Keep provider console access: upstream changes kernel, firewall and IPv6 settings. This is not a migration of existing VPN infrastructure.
- SSH key access, root by default. Verify host fingerprints before deployment with regular SSH. For a sudo account use the option below; never disable host-key checking. No automatic key generation or SSH server edits.

In WSL:

    sudo apt update
    sudo apt install ansible-core git
    git clone https://github.com/shaunthorne/barehop.git
    cd barehop
    ansible-playbook deploy.yml

The playbook asks for entry/exit public IPv4 and two RFC1918 VPN networks (/16–/28). Example defaults: 172.16.17.0/24 and 172.16.61.0/24.

To save the four parameters locally:

    cp .env.example .env
    nano .env
    ansible-playbook deploy.yml

The file uses uppercase KEY=VALUE lines, optional matching quotes and full-line comments. It is parsed as data, not sourced as shell code. Values supplied via -e entry_ip=... (and the other lowercase variables) override .env; missing or empty values prompt interactively. Blank subnet responses accept the displayed defaults. .env and logs/ are gitignored. Do not put passwords or private keys there.

For a non-root user with sudo:

    ansible-playbook deploy.yml -e barehop_user=admin -K

For different users, use -e entry_user=... -e exit_user=... (a single -K password is shared; use Ansible Vault/inventory vars if distinct credentials are required). For a specific identity, use --private-key ~/.ssh/id_ed25519. SSH port 22 by default; SSH config can override connection settings.

## Implementation

Upstream installer and CASCADE.md are pinned to v6.4.1 commit b24191ba525e3ca894408bec0b718f58495403dd: https://github.com/bivlked/amneziawg-installer. No fork of the routing algorithm: the playbook extracts the pinned script from the guide and substitutes the two parameters. Upstream's own auxiliary downloads follow its release configuration.

Both nodes are checked first, then installation tasks run on both hosts. --yes --no-reboot exit code 75 triggers ansible.builtin.reboot; maximum five reboots per run. Unexpected codes stop deployment. No --force or automatic downgrade. If interrupted, rerun with identical inputs after inspecting upstream state; incomplete or foreign configurations may need manual intervention. Legacy PowerShell deployments are deliberately rejected.

The exit peer is created using upstream manage_amneziawg.sh; the key-bearing config is transferred with no_log and no persistent controller file. The entry retains the normal AWG configuration, upstream routing script, systemd service/timer and an inline boot guard. IPv6 is disabled per upstream's IPv4-only cascade guide. Table 100, mark 0x1 and ipset ru are reserved for the cascade. Do not use on shared routers.

## Logging and performance

Run from the repository directory so Ansible loads ansible.cfg. Each run creates a private logs/deploy-*.jsonl timing log, with UTC timestamps, per-host task durations and result statuses; installer return codes and remote durations are recorded when available. It excludes raw module output, configuration files and keys. Installer and reboot durations are also printed in the terminal. Ansible still hides raw installer output. The default linear strategy can wait for the slower VPS between tasks.

Watch the upstream installer live on either VPS (as root):

    tail -F /root/awg/install_amneziawg.log

For APT and kernel-build diagnosis:

    tail -F /var/log/apt/term.log
    journalctl -k -b --no-pager | grep -Ei 'oom|out of memory|killed process'
    find /var/lib/dkms -name make.log
    free -m
    vmstat 2

Upstream logs include stage timestamps, but may contain sensitive AWG parameters; inspect/redact before sharing. Timing logs contain no raw output. The upstream installation log is preserved on the VPS even after the staging directory is deleted.

## Verify

After deployment, create a client on entry:

    sudo bash /root/awg/manage_amneziawg.sh add my-client

Use a real VPN client to confirm RU/foreign egress IPs, and repeat after reboot and exit tunnel outage. The playbook checks inner peer reachability, marked route and guard, not client egress. A live two-node deployment has completed successfully; client egress and failure/reboot tests remain outstanding. Do not rely on it for leak-sensitive traffic until those tests pass. No automatic teardown.
