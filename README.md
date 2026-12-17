# pi-provision

Tooling for provisioning and managing Raspberry Pis in the homelab cluster — flashing microSD cards, joining k3s nodes, and orchestrating updates via GitHub Actions.

## Fleet

- **pi5-16**: Raspberry Pi 5 (16GB) — k3s cluster member
- **pi5-8**: Raspberry Pi 5 (8GB) — k3s cluster member
- **pizero**: Raspberry Pi Zero 2 W — standalone
- **pi1**: Raspberry Pi 1 Model B Rev 2 (512MB) — standalone

Each is reachable at `<hostname>.local` over SSH (e.g. `ssh pi@pi5-16.local`) once its hostname has been set post-flash. See `pi-fleet`'s `fleet.yaml` for the authoritative SSH targets, and this repo's `fleet/` directory for each Pi's provisioning steps.

### Setting a unique hostname (post-flash)

Both flash scripts leave the default hostname `raspberrypi`, which collides
across multiple devices on the same network. After flashing, bring boards up
**one at a time**, SSH in while `raspberrypi.local` is still unambiguous, and
rename:

```bash
ssh pi@raspberrypi.local
sudo hostnamectl set-hostname <name>   # e.g. pi5-16, pi5-8, pizero, pi1
sudo reboot
```

Once renamed, that Pi is reachable at `<name>.local` and the next board can
be powered on and claim `raspberrypi.local` in turn.

## Fleet management via GitHub Actions

All non-interactive, scheduled, and one-off Pi operations run through GitHub Actions workflows. Each run signs an ephemeral SSH certificate through OpenBao's SSH CA (via GitHub OIDC and `actions-openbao/sign-ssh`, under the `pi-fleet` OpenBao role), resolves the target's SSH host/user through `pi-fleet`'s `resolve-target` action, then runs the appropriate script or `fleet/<name>/provision.sh` against it.

Each Pi has its own `fleet/<name>/provision.sh`, which chains together whatever that Pi's role needs from `scripts/`:
- `fleet/pi1/provision.sh`, `fleet/pizero/provision.sh` (standalone): `scripts/ca-trust.sh` then `scripts/install-node-exporter.sh`
- `fleet/pi5-16/provision.sh` (cluster): `scripts/ca-trust.sh` then `scripts/join-node.sh`
- `fleet/pi5-8/provision.sh` (cluster, serial-HDMI): `scripts/ca-trust.sh`, `scripts/join-node.sh`, then `scripts/label-node.sh`

Three workflows handle different triggers:

### Sync workflow (`sync.yml`)

Runs on every merge to `main`. Provisions every Pi under `fleet/` by running its `provision.sh`.

All scripts invoked here are idempotent, so rerunning a Pi's `provision.sh` on an unrelated change is harmless.

### Scheduled workflow (`scheduled.yml`)

Runs on a cron schedule. Currently: `scripts/check-updates.sh` daily at noon UTC against every Pi under `fleet/`. The cron expression is hardcoded in the workflow (a GitHub Actions limitation).

### Adhoc workflow (`adhoc.yml`)

Manually triggered via `workflow_dispatch` in GitHub. Choose an action and (except for `taint-existing-nodes.sh`) a Pi name from the dropdown inputs. Supports:
- `provision` — runs the chosen Pi's `fleet/<name>/provision.sh`
- `apply-updates.sh` — choose any Pi to manually trigger upgrades
- `taint-existing-nodes.sh` — cluster-wide operation, leave target blank

`install-node-exporter.sh`, `join-node.sh`, and `label-node.sh` are only reachable via `provision` now — they aren't direct-dispatch options.

A `mode` input (`upgrade`/`dist-upgrade`, default `upgrade`) also applies only to `apply-updates.sh` — GitHub Actions always shows every input regardless of the chosen action, so just ignore it for the other two. `mode: upgrade` runs exactly as before, ungated. `mode: dist-upgrade` additionally runs `scripts/simulate-updates.sh` first (a non-mutating dry run whose output, including any packages that would be *removed*, lands in the job log/summary) and then pauses for manual approval in the `pi-dist-upgrade-approval` GitHub Environment — a `pi-update-approvers` team member must click Approve in the Actions UI before the real `dist-upgrade` runs.

To add a new Pi: add it to `admin-openbao`'s `locals.tf`, `pi-fleet`'s `fleet.yaml`, and this repo's `fleet/<name>/provision.sh` first, then dispatch against it here.

## CI/automation mode

All scripts support non-interactive mode when run from CI by setting environment variables instead of prompting:

**Required for all scripts:**
- `PI_SSH` — SSH target (e.g. `pi@pi5-8.local`)
- `SSH_KEY_FILE` — path to SSH private key

**Required for `scripts/join-node.sh` only:**
- `K3S_JOIN_TOKEN` — k3s agent token (fetched from OpenBao in CI; the control plane operator would read it locally via `sudo cat /var/lib/rancher/k3s/server/node-token` instead)

**Optional:**
- `LABEL` — for `scripts/label-node.sh`, defaults to `hardware=serial-hdmi`
- `PI_NAME` — for `scripts/check-updates.sh`, `scripts/apply-updates.sh`, and `scripts/simulate-updates.sh`, defaults to the hostname from `$PI_SSH`
- `MODE` — `upgrade` or `dist-upgrade`, for `scripts/apply-updates.sh` (defaults to `upgrade`) and `scripts/simulate-updates.sh` (defaults to `dist-upgrade`)

Each workflow run signs its own ephemeral SSH key/certificate through OpenBao's SSH CA via GitHub OIDC (no static per-Pi key stored anywhere) and fetches the shared k3s join token from `homelab/pi/k3s-join-token` using Kubernetes ServiceAccount auth and the `pi-provision-deploy` role (pre-provisioned in `admin-openbao`) — that token fetch is unrelated to SSH access and unchanged from before.

All scripts bootstrap a `/etc/sudoers.d/pi-provision` NOPASSWD entry on first run so later runs (interactive or CI) don't hit a sudo password prompt. This happens once inside the first `sudo bash -s` elevation and is idempotent.

## Flash a microSD card

For Pi 5, Zero 2 W, and other 64-bit-capable boards:

```bash
bash flash-pi.sh
```

**Requirements:**
- Raspberry Pi OS Lite (64-bit) — Trixie
- An SSH public key at `~/.ssh/id_ed25519.pub` or `~/.ssh/id_rsa.pub`

For the original Pi 1 Model B (ARMv6 — not supported by 64-bit images):

```bash
bash flash-pi-legacy.sh
```

**Requirements:**
- Raspberry Pi OS Lite (32-bit) — Trixie (the 32-bit build supports all Raspberry Pi models, including ARMv6 boards)
- An SSH public key at `~/.ssh/id_ed25519.pub` or `~/.ssh/id_rsa.pub`

Both scripts expect the image at a hardcoded path under `~/Downloads` (see the `IMAGE_PATH` line near the top of each script — update the filename there if you download a newer release). They prompt for the disk identifier and a password, then write the image and configure a first-boot `firstrun.sh` for SSH access (including installing your public key).

**After flashing:**
```bash
ssh pi@raspberrypi.local
```

Note: on this old hardware, first boot can take noticeably longer than on newer Pis — give it a few extra minutes before assuming something's wrong.

## Join a node to the k3s cluster

Run this **on the control plane** (it reads the join token locally, then reaches out over SSH to the Pi):

```bash
bash scripts/join-node.sh
```

Prompts for the Pi's SSH target, reads the local join token, enables the cgroup memory controller if needed (rebooting the Pi if it has to), disables swap, and installs `k3s` as an agent pointed at the control plane (`control.morrisons.site` by default, override with `CONTROL_HOST`).

The node is tainted `dedicated=pi:NoSchedule` by default (override with `NODE_TAINT`), so nothing schedules onto it unless a workload explicitly tolerates that taint. Safe to rerun against an already-joined Pi — it just rewrites the k3s-agent config (including the taint) and restarts the service, briefly flipping that node to `NotReady`.

## Label a node

Run this against a Pi already joined to the cluster:

```bash
bash scripts/label-node.sh
```

Prompts for the Pi's SSH target, then SSHes in to set a `node-label` in `/etc/rancher/k3s/config.yaml` and restarts `k3s-agent` so it takes effect. Defaults to `hardware=serial-hdmi` (for the Pi wired into serial hardware), override with `LABEL`.

Verify from the control plane with:

```bash
kubectl get nodes --show-labels
```

## Check for apt updates

Run this to see which packages are upgradable on a Pi:

```bash
bash scripts/check-updates.sh
```

Prompts for the Pi's SSH target, then refreshes apt's package index and writes a Prometheus textfile metric (`node_apt_upgrades_pending`) so monitoring can alert when updates are available. This script never installs anything — it's notify-only.

Runs automatically on a daily cron schedule against every Pi under `fleet/` (see the `Scheduled` workflow).

**Requires:** The `/etc/sudoers.d/pi-provision` NOPASSWD entry. Run `scripts/install-node-exporter.sh` or `scripts/label-node.sh` against the Pi first if you haven't already.

## Apply apt updates

Run this to actually install pending apt upgrades on a Pi:

```bash
bash scripts/apply-updates.sh
```

Prompts for the Pi's SSH target and confirms the action (since this actually installs packages), then runs `apt-get upgrade -y` and refreshes the `node_apt_upgrades_pending` metric so the alert clears.

Set `MODE=dist-upgrade` to run `apt-get dist-upgrade -y` instead, which can resolve upgrades that plain `upgrade` skips but can also *remove* packages to do it — the interactive confirmation prompt calls this out explicitly when `MODE=dist-upgrade` is set.

Available via the `Adhoc` workflow for one-off manual deployments when you've decided it's a good time to upgrade a Pi. There, `mode: dist-upgrade` is gated behind a dry-run preview (`scripts/simulate-updates.sh`) and a required approval in the `pi-dist-upgrade-approval` environment before this script actually runs — see the Adhoc workflow section above.

**Requires:** The `/etc/sudoers.d/pi-provision` NOPASSWD entry. Run `scripts/install-node-exporter.sh` or `scripts/label-node.sh` against the Pi first if you haven't already.

## Preview a dist-upgrade

Run this to see exactly what `apt-get dist-upgrade` would do on a Pi, without installing or removing anything:

```bash
MODE=dist-upgrade bash scripts/simulate-updates.sh
```

Prompts for the Pi's SSH target, then runs apt's own `-s` (simulate) flag and prints the full output. Also accepts `MODE=upgrade` for parity with `apply-updates.sh`, though `dist-upgrade` is the default here since that's the mode worth previewing before approving. Any package the simulation would *remove* (apt's `Remv` lines) gets printed again under a `::warning::` annotation so it's impossible to miss in the GitHub Actions job summary. Never installs or removes anything itself — notify-only, like `check-updates.sh`.

This is the dry-run step the `Adhoc` workflow runs automatically before the `pi-dist-upgrade-approval` gate when `apply-updates.sh` is dispatched with `mode: dist-upgrade`.

**Requires:** The `/etc/sudoers.d/pi-provision` NOPASSWD entry. Run `scripts/install-node-exporter.sh` or `scripts/label-node.sh` against the Pi first if you haven't already.
