# resi-shell installer ISO

A bootable Arch Linux ISO that installs resi-shell in one go: `archinstall` lays
out the disk (GPT, 1 GiB EFI on `/boot`, the rest Btrfs with `@`, `@home`, `@log`, `@pkg` subvolumes,
`compress=zstd`, optional LUKS), installs Arch with the resi package list, Limine and zram, creates
the user, then `resi-shell install --chroot` runs inside the new system. Snapper is configured for
`/`. The ISO carries an **offline mirror** (the full package closure, the AUR packages pre-built,
and the git clones the installer needs), so a fresh machine installs in a few minutes without
internet. With internet the mirror is still used first and Arch mirrors only
fill in anything missing. Only the nvim/tmux plugins are fetched later, by the first `resi-shell
update` with a connection, which also links the dotfiles repo to GitHub.

## Build (on any Arch machine)

```
sudo pacman -S archiso
sudo resi/iso/build.sh            # -> resi/iso/out/resi-shell-<date>-x86_64.iso + SHA256SUMS
```

The build stages the official `releng` profile, appends `packages.extra`, overlays `airootfs/`, and
bakes the repo's **tracked files as they are in the working tree** into
`/usr/share/resi-shell/dotconfigfiles.tar` (uncommitted edits are included and the version is
marked `-dirty`; untracked files are not, `git add` them first). Work dir `resi/iso/work` (~10 GB, gitignored), output `resi/iso/out`.

The offline mirror is built by `offline-repo.sh`, run as your user (makepkg refuses root): it
resolves the closure of base + kernel + firmware + Limine/Btrfs/snapper + GPU drivers (Mesa, Intel,
AMD, NVIDIA) + `resi/packages.pacman` against an empty package database, downloads the packages
with their signatures and **verifies every one with `gpgv` against this machine's pacman keyring**
(the build fails on a bad or missing signature), builds `yay-bin` and `resi/packages.aur` with
makepkg, runs `repo-add`, and bundles oh-my-zsh, powerlevel10k, fzf-tab, TPM and the enabled Noctalia
plugins (Wallhaven). The installer itself uses `SigLevel = Never` for this repo: `pacstrap -K` gives
the target an empty keyring and no key can be fetched without a network, so the check has to happen
here, at build time. Everything is cached in `resi/iso/cache/` (about
2.5 GB, gitignored) so rebuilds only fetch what changed. The ISO ends up around 4 GB.
`RESI_ISO_ONLINE=1 sudo resi/iso/build.sh` skips the mirror for a small online-only ISO.

## Test in a VM

```
sudo pacman -S qemu-desktop edk2-ovmf
resi/iso/test-vm.sh resi/iso/out/resi-shell-*.iso   # boot the ISO into a 40 GB virtual disk
resi/iso/test-vm.sh                                  # boot the installed system afterwards
# the virtual disk lives in ~/.local/state/resi/vm/ (delete it to start from an empty disk)
# SSH into the VM: host port 2222 is forwarded to the VM's port 22
#   in the VM:  sudo systemctl enable --now sshd
#   on the host: ssh -p 2222 <user>@127.0.0.1
```

The VM has NAT networking by default, so it exercises the mirror but not the no-network path. For a
true offline test run `RESI_VM_NET=0 resi/iso/test-vm.sh <iso>` (no network card at all). A host
folder is shared over 9p and works without networking: in the VM
`mkdir -p /tmp/host && mount -t 9p -o trans=virtio host /tmp/host`, which is
`~/.local/state/resi/vm/share` on the host (handy for copying `/root/resi-install.log` out).

Without network the installer passes `--offline --skip-ntp --skip-wkd --skip-wifi-check
--no-pkg-lookups` to archinstall. These are command-line flags, not JSON keys: without `--skip-ntp`
archinstall waits for an NTP sync forever, and without `--offline` it opens a Wi-Fi dialog that the
stage board hides. The dotfiles repo is then linked to GitHub by the first online `resi-shell update`
(`.git/resi-iso-commit` records the commit the ISO was built from).

## If partitioning fails with `_ped.IOException`

`archinstall` stops with

```
_ped.IOException: Partition(s) N on /dev/sdX have been written, but we have been unable to
inform the kernel of the change, probably because it/they are in use.
```

when something still holds the target disk while the kernel is asked to re-read the partition
table: a mount left behind by an earlier attempt, swap, an open LUKS/LVM/md device, or — the case
that fails on every boot — the ISO itself booted from that disk (Loopback through Limine, an ISO
file on its ESP, Ventoy on the internal disk). The new table is **already on disk**, so reboot the
ISO before trying again; re-running `resi-iso-install` in the same session fails identically.
`resi-iso-install` checks this before touching the disk (mounts, swap, device-mapper holders) and
stops with the holder named instead of letting archinstall get that far.

In the live shell:

```sh
findmnt -no SOURCE /run/archiso/bootmnt   # the live medium: if it is the target disk, use a USB stick
findmnt -rn | grep sdXn                   # what is still mounted
swapon --show                             # swap
dmsetup ls --tree                         # open LUKS/LVM mappings
cat /proc/mdstat                          # md arrays
```

## Resume a failed install

If a stage fails (`Installing the desktop: packages, shell, dotfiles, services failed (exit 1)`),
the disk is **not** wiped and the target stays mounted at `/mnt`, so the run can be continued:

```sh
resi-iso-resume -n     # show the plan (prepare? install? finish?), change nothing
resi-iso-resume        # prepare (only if needed) -> install -> finish
```

The `install` phase is idempotent: packages already installed are skipped, so only the failed step
is really redone (a few minutes, not a reinstall). Phases are re-run from scratch when the state is
missing (target unmounted, repo gone, sudoers drop-in already removed, offline mirror no longer
bound); `prepare` re-extracts the baked repo, so pass `--prepare` only if you want that. If `install`
fails again, `finish` is **not** run: the drop-in and the mount stay in place so a fix can be
followed by another `resi-iso-resume`.

Known blocker on ISOs built before commit `5447d6e`: `hypr-lock widgets --init` exited 1 on a fresh
home (the function's status was that of the last `grep` in `write_widgets`), and `install.sh` runs
with `set -e`, so the desktop stage died at `Lock screen (hyprlock)` — the very last step — leaving
`boot_splash` and `finish` unrun. Existing machines never hit it because
`~/.config/hypr/hyprlock-widgets.conf` already existed there. `resi-iso-resume` neutralises it by
writing that file before the rerun; it does not edit the target's repo, so its working tree stays
clean for `git pull`.

## What the live installer does

1. `resi-iso-install` starts on tty1 (`/root/.zlogin`). It checks the network; with the offline
   mirror present it puts `[resi-offline]` first in the live `pacman.conf` (and, without network,
   removes the Arch repos so pacstrap never tries to download). Then it asks: target
   disk (fzf), hostname, username + password, LUKS yes/no, timezone (fzf), keyboard layout, and an
   optional git name/email for the dotfiles repo. A summary box ends with `[ Install ] [ Back ]`;
   Back returns to the questions with the previous answers as defaults.
2. It writes `/root/resi/user_configuration.json` and `user_credentials.json` and runs
   `archinstall --silent` for the base system only (Btrfs layout, Limine, user, NetworkManager, zram).
3. `resi-iso-postinstall` runs in three phases: `prepare` copies the baked repo to
   `/home/<user>/dotconfigfiles` (as a git repo tracking `origin/main`), sets up snapper and adds a
   temporary NOPASSWD sudoers drop-in (plus the mirror bind-mount and a local-only `pacman.conf`
   when installing offline); `install` runs `resi-shell install --chroot [--offline]` as the user,
   which installs the desktop packages, shell, dotfiles and services; `finish` restores a clean
   `pacman.conf` pointing at the normal Arch mirrors, removes the drop-in, copies the log to
   `/var/log/resi-install.log` and unmounts.
   The last install step is the boot splash (`resi/boot/setup-boot-splash.sh`): Plymouth theme "Resi Arch",
   `quiet splash`, Limine entry "Resi Arch". The ISO's own boot menu is branded by `build.sh`
   ("Resi Arch installer", `resi/boot/iso-splash.png` for the BIOS menu).
4. On first login Hyprland runs `resi-shell first-login`, which finishes the steps that need a live
   session (GTK theme via gsettings, greeter sync).

While installing, the screen shows only a stage board (one line per stage with a spinner, the
elapsed time and a sub-status taken from the log: the current `resi-shell` step and the pacman
`installing foo (178/420)` counter). Everything else goes to `/root/resi-install.log`; press
Ctrl+Alt+F2 and `tail -f` it to watch. A failed stage shows the last error lines from the log and
leaves the target mounted at `/mnt`. `RESI_VERBOSE=1 resi-iso-install` (or the kernel parameter
`resi.verbose`) prints the full output instead. `RESI_ISO_DRY=1 resi-iso-install` only writes the
JSON files, useful to inspect the plan without touching a disk.
