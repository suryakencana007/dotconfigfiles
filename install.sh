#!/usr/bin/env bash
# resi-shell installer: pasang dan setel seluruh desktop dari repo dotfiles ini (Arch Linux).
# Idempotent: aman dijalankan berulang. Butuh: Arch dasar terpasang, user dengan sudo, koneksi internet.
#
#   ./install.sh [install] [--dry-run|-n]   semua tahap
#   ./install.sh update [-y]                git pull + paket + stow + plugin (-y: tanpa konfirmasi)
#   ./install.sh doctor                     cek kondisi tanpa mengubah apa pun
#   ./install.sh packages                   daftar paket
#   ./install.sh install --offline          paket (termasuk AUR) dari repo "resi-offline" di pacman.conf, clone git dari
#                                           $RESI_VENDOR (/usr/share/resi-shell/vendor); plugin nvim/tmux menyusul saat update
#   ./install.sh install --chroot           dari installer ISO: di dalam arch-chroot sebagai user target (sudo tanpa
#                                           password lewat drop-in sementara); langkah yang butuh sesi desktop ditunda
#   ./install.sh first-login                dijalankan autostart.lua: selesaikan langkah yang ditunda, sekali saja
#   ./install.sh lockscreen-layout [--force] tulis kotak login lock screen kompak di tengah untuk monitor mesin ini
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CMD="install"; DRY=0; YES=0; CHROOT=0; FORCE=0; OFFLINE=0
FIRST_LOGIN_MARKER="$HOME/.local/state/resi/first-login-pending"
OFFLINE_MARKER="$HOME/.local/state/resi/offline-install-pending"     # plugin nvim/tmux belum diambil (install offline)
RESI_VENDOR="${RESI_VENDOR:-/usr/share/resi-shell/vendor}"           # tarball vendor dari ISO offline (bind-mount saat chroot)
for a in "$@"; do case "$a" in install|update|doctor|packages|first-login|lockscreen-layout|iso-relink) CMD="$a" ;; --force) FORCE=1 ;; --dry-run|-n) DRY=1 ;; -y|--yes) YES=1 ;; --chroot) CHROOT=1; YES=1 ;; --offline) OFFLINE=1 ;; -h|--help) sed -n '2,9p' "$0"; exit 0 ;; *) echo "unknown argument: $a" >&2; exit 2 ;; esac; done

PKGS_FOLD=(zsh git alacritty tmux nvim rofi mpv brave fastfetch fontconfig)  # stow biasa (folder boleh dilipat)
PKGS_NOFOLD=(hypr noctalia claude pi bin gtk containers wireplumber)   # --no-folding: folder tetap nyata (overlay host, resource agent & file render bisa masuk)
HOST="$(cat /etc/hostname 2>/dev/null || hostname)"

c_step=$'\e[1;34m'; c_ok=$'\e[1;32m'; c_warn=$'\e[1;33m'; c_btn=$'\e[1;7m'; c_off=$'\e[0m'
step() { printf '\n%s==> %s%s\n' "$c_step" "$*" "$c_off"; }
ok()   { printf '%s  ✓ %s%s\n' "$c_ok" "$*" "$c_off"; }
warn() { printf '%s  ! %s%s\n' "$c_warn" "$*" "$c_off"; }
run()  { if (( DRY )); then printf '  [dry] %s\n' "$*"; else "$@"; fi; }
have() { command -v "$1" >/dev/null 2>&1; }
# Satu paket per baris; komentar boleh di baris sendiri atau di belakang nama paket ("pkg  # alasan").
# Komentar di belakang dulu ikut terkirim ke pacman sebagai nama paket dan membatalkan update (2026-09-28).
pkglist() { sed -E 's/#.*//; s/^[[:space:]]+//; s/[[:space:]]+$//' "$1" | grep -v '^$' || true; }
in_repo() { case "$(realpath -m "$1" 2>/dev/null)" in "$REPO"/*) return 0 ;; *) return 1 ;; esac; }   # path (setelah symlink) ada di dalam repo?

# Kotak pesan + pertanyaan Yes/No (ala gum di Omarchy, tapi memakai fzf yang sudah ada; fallback y/N).
box() { local w=0 l; for l in "$@"; do (( ${#l} > w )) && w=${#l}; done
  local bar; bar="$(printf '─%.0s' $(seq 1 $((w + 4))))"
  printf '┌%s┐\n' "$bar"; for l in "$@"; do printf '│  %s%*s  │\n' "$l" $((w - ${#l})) ''; done; printf '└%s┘\n' "$bar"; }   # padding per karakter, bukan byte
confirm() { # $1 pertanyaan; tombol horizontal [ Yes ] [ No ] ala gum confirm. Sukses bila Yes.
  [[ -t 0 ]] || { local a; read -rp "$1 [y/N] " a; [[ $a =~ ^[Yy] ]]; return; }
  local sel=0 key
  printf '\033[?25l'
  while true; do
    printf '\r\033[K  %s   ' "$1"
    if (( sel == 0 )); then printf '%s  Yes  %s    No   ' "$c_btn" "$c_off"; else printf '   Yes    %s  No   %s' "$c_btn" "$c_off"; fi
    IFS= read -rsn1 key </dev/tty || { sel=1; break; }
    case "$key" in
      $'\e') if read -rsn2 -t 0.05 key </dev/tty; then [[ $key == '[C' || $key == '[D' || $key == '[Z' ]] && sel=$((1 - sel))
              else sel=1; break; fi ;;                      # Esc sendiri = No
      $'\t'|h|l|j|k|' ') sel=$((1 - sel)) ;;
      y|Y) sel=0; break ;;
      n|N|q) sel=1; break ;;
      '') break ;;                                          # Enter
    esac
  done
  printf '\033[?25h\n'
  (( sel == 0 ))
}

require_arch() { have pacman || { echo "Not Arch Linux (pacman not found)."; exit 1; }; }

sudo_keepalive() {
  (( DRY )) && return 0
  # chroot installer: tidak ada yang bisa mengetik password, jadi jangan pernah memunculkan prompt (sudo -n)
  if (( CHROOT )); then sudo -n true 2>/dev/null || { echo "sudo needs a password inside the chroot; the installer's temporary sudoers drop-in is missing."; exit 1; }; return 0; fi
  sudo -v || { echo "sudo is required."; exit 1; }
  ( while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) 2>/dev/null &
}

# ---------- tahap ----------
# --offline (installer ISO): semua paket, termasuk AUR yang sudah dibangun, datang dari repo pacman "resi-offline"
# yang dipasang installer di pacman.conf target; jadi tanpa -Sy/-Syu, tanpa makepkg, tanpa jaringan.
pacman_packages() {
  step "Official repo packages ($(pkglist "$REPO/resi/packages.pacman" | wc -l))"
  if (( OFFLINE )); then run sudo pacman -S --needed --noconfirm $(pkglist "$REPO/resi/packages.pacman")
  else run sudo pacman -Syu --needed --noconfirm $(pkglist "$REPO/resi/packages.pacman"); fi
  ok "pacman done"
}

aur_helper() {
  step "AUR helper (yay)"
  if have yay; then ok "yay already installed"; return; fi
  if (( OFFLINE )); then run sudo pacman -S --needed --noconfirm yay-bin && ok "yay installed from the offline repo" || warn "yay-bin not in the offline repo; run resi-shell update online later"; return; fi
  local tmp; tmp="$(mktemp -d)"
  run git clone --depth=1 https://aur.archlinux.org/yay-bin.git "$tmp/yay-bin"
  (( DRY )) || (cd "$tmp/yay-bin" && makepkg -si --noconfirm)
  ok "yay installed"
}

aur_packages() {
  step "AUR packages ($(pkglist "$REPO/resi/packages.aur" | wc -l))"
  if (( OFFLINE )); then run sudo pacman -S --needed --noconfirm $(pkglist "$REPO/resi/packages.aur") && ok "AUR packages installed from the offline repo" || warn "some AUR packages are missing from the offline repo; resi-shell update installs them online"; return; fi
  run yay -S --needed --noconfirm $(pkglist "$REPO/resi/packages.aur")
  ok "AUR done"
}

# Clone git, atau tarball vendor dari ISO offline ($RESI_VENDOR/<name>.tar berisi folder <name>/).
clone_or_vendor() { # $1 nama tarball, $2 url, $3 tujuan
  [ -d "$3" ] && return 0
  if [ -f "${RESI_VENDOR:-/nonexistent}/$1.tar" ]; then
    run mkdir -p "$(dirname "$3")"; (( DRY )) || { tar -xf "$RESI_VENDOR/$1.tar" -C "$(dirname "$3")" && [ "$(dirname "$3")/$1" = "$3" ] || mv "$(dirname "$3")/$1" "$3"; }
    echo "  $1: from the offline vendor bundle"
  else
    (( OFFLINE )) && { warn "$1: no vendor bundle and offline; skipped (resi-shell update fetches it)"; return 0; }
    run git clone --depth=1 "$2" "$3"
  fi
}

gpu_drivers() {
  step "GPU drivers (auto-detected)"
  local pci; pci="$(lspci -nn 2>/dev/null | grep -iE 'vga|3d controller|display' || true)"
  echo "$pci" | sed 's/^/  /'
  if grep -qi nvidia <<<"$pci"; then
    # Turing+ memakai nvidia-open; DKMS butuh headers kernel yang berjalan.
    run sudo pacman -S --needed --noconfirm linux-headers nvidia-open-dkms nvidia-utils
    if ! grep -qE '^MODULES=\(.*nvidia' /etc/mkinitcpio.conf; then
      run sudo sed -i 's/^MODULES=(\(.*\))/MODULES=(\1 nvidia nvidia_modeset nvidia_uvm nvidia_drm)/' /etc/mkinitcpio.conf
      run sudo sed -i 's/^MODULES=( /MODULES=(/' /etc/mkinitcpio.conf
      run sudo mkinitcpio -P
    fi
    ok "NVIDIA: nvidia-open-dkms + early KMS"
  fi
  if grep -qiwE 'amd|ati' <<<"$pci"; then      # -w: kata utuh; tanpa itu "ati" cocok dengan "VGA compATIble controller" di setiap mesin
    run sudo pacman -S --needed --noconfirm mesa vulkan-radeon libva-mesa-driver
    ok "AMD: mesa + vulkan-radeon"
  fi
  if grep -qi intel <<<"$pci"; then
    run sudo pacman -S --needed --noconfirm mesa vulkan-intel intel-media-driver
    ok "Intel: mesa + vulkan-intel"
  fi
  # CPU microcode
  if grep -qi amd /proc/cpuinfo; then run sudo pacman -S --needed --noconfirm amd-ucode; else run sudo pacman -S --needed --noconfirm intel-ucode; fi
}

shell_setup() {
  step "zsh, oh-my-zsh, powerlevel10k, fzf-tab"
  local omz="$HOME/.oh-my-zsh"
  clone_or_vendor ohmyzsh https://github.com/ohmyzsh/ohmyzsh.git "$omz"
  clone_or_vendor powerlevel10k https://github.com/romkatv/powerlevel10k.git "$omz/custom/themes/powerlevel10k"
  clone_or_vendor fzf-tab https://github.com/Aloxaf/fzf-tab "$omz/custom/plugins/fzf-tab"
  run mkdir -p "$omz/custom/plugins"
  run ln -sfn /usr/share/zsh/plugins/zsh-autosuggestions "$omz/custom/plugins/zsh-autosuggestions"
  run ln -sfn /usr/share/zsh/plugins/zsh-syntax-highlighting "$omz/custom/plugins/zsh-syntax-highlighting"
  # .zshrc bawaan oh-my-zsh akan digantikan symlink stow; singkirkan kalau bukan symlink
  [ -f "$HOME/.zshrc" ] && [ ! -L "$HOME/.zshrc" ] && ! in_repo "$HOME/.zshrc" && run mv "$HOME/.zshrc" "$HOME/.zshrc.pre-resi"
  if [ "$(getent passwd "$USER" | cut -d: -f7)" != "/usr/bin/zsh" ]; then
    if (( CHROOT )); then run sudo chsh -s /usr/bin/zsh "$USER"; else run chsh -s /usr/bin/zsh; fi
  fi
  ok "shell ready"
}

stow_all() {
  step "Stow configs into \$HOME"
  # file biasa yang akan bentrok dengan symlink -> disingkirkan ke *.pre-resi.
  # Lewati kalau path itu sudah berada di dalam repo (mis. ~/.config/tmux adalah symlink folder ke repo,
  # sehingga tmux.conf terlihat sebagai file biasa): memindahkannya berarti menghapus file di repo.
  for f in .zshrc .p10k.zsh .gitconfig .config/alacritty/alacritty.toml .config/tmux/tmux.conf; do
    [ -e "$HOME/$f" ] && [ ! -L "$HOME/$f" ] && ! in_repo "$HOME/$f" && run mv "$HOME/$f" "$HOME/$f.pre-resi"
  done
  # folder nyata hanya disingkirkan kalau BUKAN hasil stow (tidak berisi symlink ke repo ini)
  for d in hypr noctalia nvim rofi; do
    t="$HOME/.config/$d"
    if [ -d "$t" ] && [ ! -L "$t" ] && ! find "$t" -maxdepth 1 -type l -lname "*$(basename "$REPO")*" 2>/dev/null | grep -q .; then
      run mv "$t" "$t.pre-resi"
    fi
  done
  run mkdir -p "$HOME/.config" "$HOME/.local/bin" "$HOME/.claude"
  (cd "$REPO" && run stow --restow -t "$HOME" "${PKGS_FOLD[@]}")
  (cd "$REPO" && run stow --restow --no-folding -t "$HOME" "${PKGS_NOFOLD[@]}")
  if [ -d "$REPO/hosts/$HOST" ]; then
    (cd "$REPO/hosts" && run stow --restow --no-folding -t "$HOME" "$HOST"); ok "host overlay: $HOST"
  else
    warn "no overlay for host '$HOST' (optional: create hosts/$HOST/)"
  fi
  ok "stow done"
}

tmux_plugins() {
  step "tmux: TPM + plugins"
  local tpm="$HOME/.config/tmux/plugins/tpm"
  clone_or_vendor tpm https://github.com/tmux-plugins/tpm "$tpm"
  if (( OFFLINE )); then warn "tmux plugins (resurrect/continuum) need GitHub; deferred to the first resi-shell update"; return 0; fi
  (( DRY )) || { [ -x "$tpm/bin/install_plugins" ] && "$tpm/bin/install_plugins" >/dev/null 2>&1 || true; }
  ok "tmux ready"
}

nvim_plugins() {
  step "neovim: plugins (lazy.nvim headless)"
  if (( OFFLINE )); then warn "nvim plugins need GitHub; deferred to the first resi-shell update (nvim also installs them on first start)"; return 0; fi
  (( DRY )) || GIT_TERMINAL_PROMPT=0 timeout 300 nvim --headless "+Lazy! install" +qa >/dev/null 2>&1 || warn "lazy install failed/timed out; open nvim and run :Lazy sync"
  ok "nvim ready"
}

dirs_and_git() {
  step "Folders & git identity"
  run mkdir -p "$HOME/Pictures/Screenshots" "$HOME/Pictures/Wallpapers"
  if [ -z "$(git config --global user.name 2>/dev/null)" ] && [ -z "$(git -C "$REPO" config user.name 2>/dev/null)" ]; then
    if (( DRY )); then echo "  [dry] would ask for git name & email"
    elif [ -n "${RESI_GIT_NAME:-}" ] && [ -n "${RESI_GIT_EMAIL:-}" ]; then
      git -C "$REPO" config user.name "$RESI_GIT_NAME"; git -C "$REPO" config user.email "$RESI_GIT_EMAIL"
    elif (( CHROOT )) || [ ! -t 0 ]; then echo "  git identity skipped (set it later: git config user.name/user.email in $REPO)"
    else
      read -rp "  git user.name : " gname; read -rp "  git user.email: " gmail
      git -C "$REPO" config user.name "$gname"; git -C "$REPO" config user.email "$gmail"
    fi
  fi
  ok "folders ready"
}

services() {
  step "System services"
  for s in NetworkManager bluetooth power-profiles-daemon greetd; do run sudo systemctl enable "$s" >/dev/null 2>&1 || warn "failed to enable $s"; done
  run sudo install -Dm644 "$REPO/resi/greetd-config.toml" /etc/greetd/config.toml
  ok "greetd + services enabled"
}

# Keyring dan agen SSH. Idempotent; dipakai install dan update (mesin lama ikut dapat).
system_extras() {
  step "Keyring and SSH agent"
  if [ -f /usr/lib/security/pam_gnome_keyring.so ]; then
    run sudo bash "$REPO/resi/setup-keyring-pam.sh" && ok "gnome-keyring unlocks at login (PAM greetd)" || warn "keyring PAM setup failed"
  else warn "gnome-keyring not installed; keyring PAM skipped"; fi
  if [ -f /usr/lib/systemd/user/gcr-ssh-agent.socket ]; then
    run systemctl --user enable --now gcr-ssh-agent.socket >/dev/null 2>&1 && ok "SSH agent (gcr-ssh-agent.socket)" || warn "could not enable gcr-ssh-agent.socket"
  fi
}

# Arcane (paket stow `containers`): Quadlet rootless Podman. Secret harus ada SEBELUM unit digenerate:
# [Install] WantedBy=default.target membuat systemd menyalakannya di setiap login, jadi tanpa secret
# service-nya gagal dan Restart=always membuatnya restart terus.
arcane_setup() {
  step "Arcane (rootless Podman Quadlet)"
  have podman || { warn "podman not installed; Arcane skipped"; return; }
  [ -f "$HOME/.config/containers/systemd/arcane.container" ] || { warn "arcane.container missing in ~/.config/containers/systemd (stow containers)"; return; }
  run mkdir -p "$HOME/podman"   # PROJECTS_DIRECTORY: bind-mount source for compose projects
  if podman secret inspect arcane-encryption-key >/dev/null 2>&1; then
    ok "podman secret arcane-encryption-key already present"
  elif podman volume inspect arcane-data >/dev/null 2>&1; then
    warn "arcane-encryption-key is missing but the arcane-data volume exists: restore the key from your password manager (NOTES.md); not creating a new one"
    return
  elif have openssl; then
    run sh -c 'openssl rand -hex 32 | podman secret create arcane-encryption-key -' >/dev/null && ok "created podman secret arcane-encryption-key"
    printf '\n  Save this key in your password manager; without it Arcane cannot decrypt its database:\n\n'
    podman secret inspect --showsecret --format '    {{.SecretData}}' arcane-encryption-key
    printf '\n'
  else
    warn "openssl not found; create the secret yourself: openssl rand -hex 32 | podman secret create arcane-encryption-key -"
    return
  fi
  if (( CHROOT )); then warn "Arcane start deferred to first login (no user systemd in the chroot)"; return; fi
  run systemctl --user daemon-reload
  run systemctl --user enable --now podman-auto-update.timer >/dev/null 2>&1 && ok "podman-auto-update.timer enabled" || warn "could not enable podman-auto-update.timer"
  run systemctl --user restart arcane.service && ok "Arcane on http://localhost:3552 (arcane / arcane-admin)" || warn "could not start arcane.service (podman logs arcane)"
}

gtk_theme() {
  step "GTK theme (adw-gtk3 + Papirus, dark mode, JetBrains Mono)"
  if (( CHROOT )); then run mkdir -p "$(dirname "$FIRST_LOGIN_MARKER")"; run touch "$FIRST_LOGIN_MARKER"; warn "deferred to first login (needs a session D-Bus for gsettings)"; return; fi
  # Warna GTK dirender template builtin Noctalia gtk3/gtk4 (aktifkan di Settings > Templates; tersimpan di state).
  # Hook Noctalia yang menyetel gtk-theme adw-gtk3-dark saat tema berganti; ikon dan mode gelap diset di sini.
  have gsettings || { warn "gsettings not found"; return; }
  run gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark'
  [ -d /usr/share/themes/adw-gtk3-dark ] && run gsettings set org.gnome.desktop.interface gtk-theme 'adw-gtk3-dark'
  # Font UI GTK (file-roller, nwg-displays, dialog xdg-desktop-portal-gtk): disamakan dengan terminal,
  # Noctalia, rofi, dan mpv. Luciole TIDAK kena jalur ini (bukan GTK); dia ikut lewat alias fontconfig
  # "monospace" di paket stow fontconfig, karena link ke libfontconfig + pango.
  # Tanpa ini GTK memakai bawaan adwaita-fonts (Adwaita Sans/Mono 11), jadi aplikasi beda font dari shell.
  if fc-list : family 2>/dev/null | grep -q 'JetBrainsMono Nerd Font'; then
    run gsettings set org.gnome.desktop.interface font-name 'JetBrainsMono Nerd Font 11'
    run gsettings set org.gnome.desktop.interface document-font-name 'JetBrainsMono Nerd Font 11'
    run gsettings set org.gnome.desktop.interface monospace-font-name 'JetBrainsMono Nerd Font Mono 11'
    ok "GTK font: JetBrainsMono Nerd Font 11"
  else
    warn "JetBrainsMono Nerd Font not found (install ttf-jetbrains-mono-nerd); GTK font left as is"
  fi
  # Ikon: Papirus-Dark-Resi (Papirus-Dark dengan warna folder mengikuti tema, dibangun hypr-folder-color di home);
  # jatuh ke Papirus-Dark bila skripnya belum ada. Template Noctalia folder-color memperbaruinya tiap tema berubah.
  if [ -d /usr/share/icons/Papirus-Dark ]; then
    if [ -x "$HOME/.local/bin/hypr-folder-color" ]; then run "$HOME/.local/bin/hypr-folder-color" apply >/dev/null 2>&1 || true
    else run gsettings set org.gnome.desktop.interface icon-theme 'Papirus-Dark'; fi
  fi
  ok "GTK dark + Papirus (folder color follows the theme)"
  if have mpv; then
    for m in video/mp4 video/x-matroska video/webm video/quicktime video/x-msvideo audio/mpeg audio/flac audio/ogg audio/x-wav audio/mp4; do run xdg-mime default mpv.desktop "$m"; done
    ok "mpv set as default video/audio player"
  fi
}

greeter() {
  step "Noctalia Greeter"
  if ! have noctalia-greeter; then warn "noctalia-greeter not installed (AUR)"; return; fi
  local tmp; tmp="$(mktemp)"; sed "s/__USER__/$USER/" "$REPO/resi/greeter.toml" >"$tmp"
  run sudo install -o greeter -g greeter -m 644 "$tmp" /var/lib/noctalia-greeter/greeter.toml; rm -f "$tmp"
  run sudo noctalia-greeter passwordless-sync enable "$USER" || warn "passwordless-sync failed (greeter < 1.5?)"
  ok "greeter.toml + passwordless sync"
  greeter_sync
}

# Sync tampilan shell -> greeter. Tanpa sudo: dipakai juga first-login (dijalankan Hyprland tanpa terminal, sudo
# tidak bisa minta password). Auto-sync dinyalakan noctalia/greeter.toml; sync pertama harus dipicu sekali kalau shell
# sedang jalan (tanpa ini greeter tampil bawaan sampai tema berubah, karena /var/lib/noctalia-greeter/sync.toml belum ada).
greeter_sync() {
  if have noctalia && noctalia msg status >/dev/null 2>&1; then
    if (( DRY )); then run noctalia msg greeter-sync; else noctalia msg greeter-sync >/dev/null 2>&1 && ok "greeter synced with the current theme"; fi || warn "greeter-sync failed; run: noctalia msg greeter-sync"
  else
    echo "  (Noctalia is not running: the first sync happens automatically when a wallpaper/theme is picked, or run: noctalia msg greeter-sync)"
  fi
}

finish() {
  step "Done"
  (( CHROOT )) && echo "  Installed from the ISO: GTK theme and greeter sync finish automatically at first login (resi-shell first-login)."
  (( OFFLINE )) && echo "  Offline install: nvim/tmux plugins and the Wallhaven plugin are fetched by the first 'resi-shell update' with internet."
  cat <<MSG
  Manual steps that cannot be automated:
   - Reboot (GPU drivers, greetd, login shell).
   - First login: Noctalia setup wizard (wallpapers in ~/Pictures/Wallpapers, theme). Greeter auto-sync is enabled
     by noctalia/greeter.toml; if the login screen still looks default: noctalia msg greeter-sync. Color templates
     (hyprland, alacritty, gtk3, gtk4, btop) are enabled by noctalia/templates.toml; if the wizard wrote its own list,
     check Settings > Templates so Hyprland, Alacritty, GTK 3, GTK 4 are on (otherwise borders & apps won't follow the theme).
   - GitHub SSH key (ssh-keygen + add it on GitHub) so git push works.
   - Log in to Brave / Spotify. BIOS: hybrid GPU mode if the laptop has an iGPU.
   - New machine: create hosts/$HOST/ for machine-specific bits (lock screen layout, monitors, etc.).
MSG
}

# Drift antara dua salinan resource agent: claude/.claude dan pi/.pi/agent. Isinya HARUS sama kecuali bagian
# platform-specific (frontmatter tools/model, nama "Claude"/"Pi", panduan tool read milik Pi). Beda yang disengaja
# itu dibekukan di resi/agent-drift.allow, sehingga doctor hanya mengeluh saat ada beda BARU. Tanpa cek ini kedua
# salinan menyimpang diam-diam: 2026-12-07 ketemu baris gtk lama di pi, containers/wireplumber hilang di claude,
# dan daftar skrip bin stale di keduanya. Nomor baris sengaja dibuang dari diff supaya baseline tidak ikut berubah
# hanya karena isi bergeser ke atas/bawah.
PKG_DROPPED_ALLOW="$REPO/resi/packages.dropped-ok"
# Paket yang PERNAH tercatat di resi/packages.* menurut riwayat git, sekarang tidak lagi, tapi masih
# terpasang sebagai paket explicit. Nama paket ke stdout, satu per baris.
#
# Kenapa lewat riwayat git dan bukan "semua yang terpasang tapi tidak terdaftar": yang kedua di
# legionarch menghasilkan 41 paket (base, linux, kernel headers, driver GPU hasil deteksi, podman/mise/
# yay yang dipasang on-demand oleh skrip kita, plus editor/game/alat kerja milik user). Isinya berbeda
# di tiap mesin, jadi tidak ada satu dasar yang bisa dilacak repo, dan 41 peringatan palsu membuat cek
# ini diabaikan. Riwayat git menyaring tepat kasus yang mahal: baris yang HILANG dari daftar padahal
# paketnya masih terpasang -- artinya yang berubah daftarnya, bukan keputusan mencabut paket.
#
# Ini arah yang melewatkan hilangnya poppler/ffmpegthumbnailer/exfatprogs selama berhari-hari
# (commit 25f70a0, lihat NOTES.md): semua paket yang ADA di daftar memang terpasang, jadi doctor hijau,
# padahal daftarnya kehilangan tiga baris dan mesin baru kehilangan tiga paket.
#
# Paket yang dicabut dari daftar DAN ikut di-uninstall tidak pernah muncul di sini (thunar, gvfs-dnssd,
# ttf-meslo-nerd): itu pencabutan yang memang disengaja.
# Status: 0 = diperiksa (hasil di stdout), 2 = tidak bisa diperiksa. Dibedakan supaya doctor tidak
# melaporkan "bersih" untuk pemeriksaan yang sebenarnya tidak berjalan.
pkg_dropped() {
  have git && have pacman || return 2
  git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || return 2   # repo dari tarball ISO tanpa .git
  local c tmp; tmp=$(mktemp -d) || return 2
  for c in $(git -C "$REPO" rev-list HEAD -- resi/packages.pacman resi/packages.aur 2>/dev/null); do
    git -C "$REPO" show "${c}:resi/packages.pacman" 2>/dev/null
    git -C "$REPO" show "${c}:resi/packages.aur" 2>/dev/null
  done | pkglist /dev/stdin | LC_ALL=C sort -u >"$tmp/ever"
  # LC_ALL=C di setiap sort/comm: comm menuntut urutan yang sama persis, dan collation locale
  # menempatkan nama berbeda dari byte-order (lihat bug baseline agent drift di NOTES.md).
  cat "$REPO/resi/packages.pacman" "$REPO/resi/packages.aur" | pkglist /dev/stdin | LC_ALL=C sort -u >"$tmp/now"
  pacman -Qeq 2>/dev/null | LC_ALL=C sort >"$tmp/explicit"
  [ -f "$PKG_DROPPED_ALLOW" ] && pkglist "$PKG_DROPPED_ALLOW" | LC_ALL=C sort -u >"$tmp/allow" || : >"$tmp/allow"
  LC_ALL=C comm -23 "$tmp/ever" "$tmp/now" \
    | LC_ALL=C comm -12 - "$tmp/explicit" \
    | LC_ALL=C comm -23 - "$tmp/allow"
  rm -rf "$tmp"
  return 0
}

AGENT_DRIFT_ALLOW="$REPO/resi/agent-drift.allow"
agent_drift_report() {   # $1 = dir kerja; laporan kanonik ke stdout
  local c="$REPO/claude/.claude" p="$REPO/pi/.pi/agent" f d
  # LC_ALL=C: urutan sort/comm harus byte-order, bukan collation locale, supaya baseline identik di semua
  # mesin (dynarch/legionarch dan chroot ISO). Tanpa ini "README.md" berpindah tempat dan doctor lapor drift palsu.
  (cd "$c" && find . -type f | sed 's|^\./||' | LC_ALL=C sort) >"$1/c.lst"
  (cd "$p" && find . -type f | sed 's|^\./||' | LC_ALL=C sort) >"$1/p.lst"
  echo "## only-in-claude"; LC_ALL=C comm -23 "$1/c.lst" "$1/p.lst"
  echo "## only-in-pi";     LC_ALL=C comm -13 "$1/c.lst" "$1/p.lst"
  while read -r f; do
    d=$(diff "$c/$f" "$p/$f" | grep -E '^[<>]')
    [ -n "$d" ] && { echo "## $f"; printf '%s\n' "$d"; }
  done < <(LC_ALL=C comm -12 "$1/c.lst" "$1/p.lst")
  return 0
}

doctor() {
  set +e     # doctor melapor, tidak boleh berhenti diam-diam saat satu cek gagal (mis. hyprctl di luar sesi Hyprland)
  step "Doctor: $HOST"
  local bad=0 dropped dropped_rc
  for p in "${PKGS_FOLD[@]}" "${PKGS_NOFOLD[@]}"; do
    local extra=(); [[ " ${PKGS_NOFOLD[*]} " == *" $p "* ]] && extra=(--no-folding)
    if out=$(cd "$REPO" && stow -n -v "${extra[@]}" -t "$HOME" "$p" 2>&1 | grep -vE 'WARNING|simulation'); [ -z "$out" ]; then ok "stow $p"; else warn "stow $p: $out"; bad=1; fi
  done
  if [ -d "$REPO/hosts/$HOST" ]; then
    if out=$(cd "$REPO/hosts" && stow -n -v --no-folding -t "$HOME" "$HOST" 2>&1 | grep -vE 'WARNING|simulation'); [ -z "$out" ]; then ok "stow host overlay $HOST"; else warn "host overlay $HOST: $out"; bad=1; fi
  fi
  local broken; broken=$(find "$HOME" -maxdepth 6 -xtype l -lname '*dotconfigfiles*' 2>/dev/null); [ -z "$broken" ] && ok "no broken symlinks" || { warn "broken symlinks: $broken"; bad=1; }
  # file kunci harus ada DAN berasal dari repo (stow -n diam saja kalau file sumbernya hilang dari repo)
  for f in .zshrc .p10k.zsh .gitconfig .config/alacritty/alacritty.toml .config/tmux/tmux.conf .config/hypr/hyprland.lua .config/hypr/hyprlock.conf \
           .config/hypr/monitors.lua .config/noctalia/shell.toml .config/noctalia/theme.toml .config/noctalia/plugins.toml .config/noctalia/wallpaper.toml .config/nvim/init.lua .config/rofi/config.rasi .config/mpv/mpv.conf .config/gtk-3.0/gtk.css .config/containers/systemd/arcane.container \
           .local/bin/resi-shell .local/bin/hypr-menu .local/bin/hypr-tui .local/share/applications/nwg-displays.desktop; do
    if [ ! -e "$HOME/$f" ]; then warn "missing: ~/$f"; bad=1
    elif ! in_repo "$HOME/$f"; then warn "not from the repo (plain file replaced the symlink): ~/$f"; bad=1; fi
  done
  ok "key files present and pointing into the repo"
  if [ -f "$HOME/.config/containers/systemd/arcane.container" ] && have podman; then
    podman secret inspect arcane-encryption-key >/dev/null 2>&1 && ok "arcane secret present" || { warn "podman secret arcane-encryption-key missing: arcane.service fails until it exists (create it, then systemctl --user restart arcane.service)"; bad=1; }
  fi
  grep -qF 'require("noctalia")' "$HOME/.config/hypr/hyprland.lua" 2>/dev/null && ok "hyprland.lua loads the Noctalia theme" || { warn "hyprland.lua has no require(\"noctalia\"): borders won't follow the theme"; bad=1; }
  for f in tmux/.config/tmux/tmux.conf alacritty/.config/alacritty/alacritty.toml; do
    [ -e "$REPO/$f.pre-resi" ] && { warn "leftover $f.pre-resi in the repo (old installer bug; compare, then delete)"; bad=1; }
  done
  if have hyprctl && hyprctl version >/dev/null 2>&1; then   # configerrors hanya bisa ditanya ke sesi yang hidup; via SSH/TTY dilewati, bukan problem
    e=$(hyprctl configerrors 2>/dev/null); [ -z "$e" ] && ok "hyprland configerrors empty" || { warn "hyprland: $e"; bad=1; }
  elif have hyprctl; then printf "  - hyprland not running in this session; configerrors check skipped\n"; fi
  have noctalia && { noctalia config validate >/dev/null 2>&1 && ok "noctalia config valid" || { warn "noctalia config invalid"; bad=1; }; }
  have rofi && { rofi -dump-theme >/dev/null 2>&1 && ok "rofi theme valid" || { warn "rofi theme broken"; bad=1; }; }
  [ -x "$HOME/.local/bin/hypr-menu" ] && { HYPR_MENU_CHECK=1 "$HOME/.local/bin/hypr-menu" >/dev/null 2>&1 && ok "hypr-menu: all submenu targets resolve" || { warn "hypr-menu: a submenu points to a missing function (HYPR_MENU_CHECK=1 hypr-menu)"; bad=1; }; }
  # Lock screen: hyprlock harus ada (lock Noctalia dimatikan), warna terender, hypridle hidup di dalam sesi
  if [ -f "$HOME/.config/hypr/hyprlock.conf" ]; then
    if have hyprlock; then
      [ -f "$HOME/.config/hypr/hyprlock-colors.conf" ] && ok "lock screen: hyprlock + Noctalia colors" || { warn "lock screen: hyprlock-colors.conf missing (resi-shell install, or: noctalia msg templates-apply)"; bad=1; }
      if have hyprctl && hyprctl version >/dev/null 2>&1; then
        pgrep -x hypridle >/dev/null && ok "hypridle running (lock before sleep)" || { warn "hypridle not running: suspend will not lock first (resi-shell install starts it)"; bad=1; }
      fi
    else warn "hyprlock not installed: no lock screen (sudo pacman -S hyprlock hypridle)"; bad=1; fi
  fi
  # Ekstensi Brave: brave-flags.conf menunjuk path sistem; kalau belum disalin, Brave menampilkan error saat start
  if grep -qs -- "--load-extension=$BRAVE_EXT_DIR" "$HOME/.config/brave-flags.conf"; then
    [ -f "$BRAVE_EXT_DIR/whatsapp-slim/manifest.json" ] && ok "Brave extensions installed ($BRAVE_EXT_DIR)" || { warn "Brave extensions missing from $BRAVE_EXT_DIR (resi-shell install copies them)"; bad=1; }
  fi
  # Boot splash: tema terpasang → default Plymouth dan hook initramfs harus cocok; belum dipasang = catatan saja (opsional).
  if have plymouth-set-default-theme; then
    if [ -d /usr/share/plymouth/themes/resi ]; then
      if grep -qs '^Theme=resi' /etc/plymouth/plymouthd.conf && { grep -hsE '^HOOKS=' /etc/mkinitcpio.conf /etc/mkinitcpio.conf.d/*.conf || true; } | tail -1 | grep -qw plymouth; then
        ok "boot splash: Resi Arch (plymouth theme + initramfs hook)$(grep -qw splash /proc/cmdline || echo '; shows after the next reboot')"
      else warn "boot splash: theme installed but not the default or the plymouth hook is missing (sudo $REPO/resi/boot/setup-boot-splash.sh)"; bad=1; fi
    else printf '  - boot splash not set up on this machine (optional: sudo %s/resi/boot/setup-boot-splash.sh)\n' "$REPO"; fi
  fi
  # Drift Noctalia: state GUI yang menimpa kunci repo dengan nilai lain membuat mesin berbeda walau repo sama.
  if [ -x "$HOME/.local/bin/noctalia-drift" ]; then
    if out=$("$HOME/.local/bin/noctalia-drift" 2>&1); then ok "noctalia: GUI state does not override the repo config"
    else warn "noctalia: GUI state overrides repo config (machines will differ):"; printf '%s\n' "$out" | sed -n '2,$p' | sed 's/^/    /'; fi
  fi
  if have hyprctl && hyprctl version >/dev/null 2>&1; then   # pemantau latar yang dijalankan autostart.lua (hanya berarti di dalam sesi Hyprland)
    for w in hypr-power hypr-updates hypr-clipboard-toast; do
      [ -x "$HOME/.local/bin/$w" ] || continue
      pgrep -f "^bash $HOME/.local/bin/$w watch" >/dev/null && ok "$w watcher running" || { warn "$w watcher not running (start: resi-shell update, or log in again)"; bad=1; }
    done
  fi
  if have podman && systemctl --user is-enabled --quiet podman.service 2>/dev/null; then
    systemctl --user is-failed --quiet podman.service && { warn "podman.service failed (fix: hypr-docker-db api-setup)"; bad=1; } || ok "podman API service not failed"
  fi
  # Lint: syntax semua skrip bash di bin/ + installer (bash -n), error shellcheck bila terpasang, Python dan Lua.
  local lint_bad="" f
  for f in "$REPO"/bin/.local/bin/* "$REPO/install.sh" "$REPO"/resi/*.sh; do
    [ -f "$f" ] || continue
    case "$(head -1 "$f")" in
      *bash*) bash -n "$f" 2>/dev/null || lint_bad+=" $(basename "$f")(syntax)"
              if have shellcheck; then shellcheck -S error "$f" >/dev/null 2>&1 || lint_bad+=" $(basename "$f")(shellcheck)"; fi ;;
      *python*) python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$f" 2>/dev/null || lint_bad+=" $(basename "$f")(python)" ;;
    esac
  done
  local luac_bin=""; if have luac5.4; then luac_bin=luac5.4; elif have luac; then luac_bin=luac; fi
  if [[ -n $luac_bin ]]; then for f in "$REPO"/hypr/.config/hypr/*.lua "$REPO"/hypr/.config/hypr/bindings/*.lua; do "$luac_bin" -p "$f" 2>/dev/null || lint_bad+=" $(basename "$f")(lua)"; done; fi
  # Plugin Noctalia lokal: `plugins lint` offline, mencocokkan setting manifest dengan kode Luau.
  if have noctalia; then for f in "$REPO"/noctalia/.local/share/resi-plugins/*/plugin.toml; do
    [ -f "$f" ] || continue
    noctalia plugins lint "$(dirname "$f")" >/dev/null 2>&1 || lint_bad+=" $(basename "$(dirname "$f")")(plugin)"
  done; fi
  [ -z "$lint_bad" ] && ok "scripts lint clean (bash -n$(have shellcheck && echo ', shellcheck'), python, lua$(have noctalia && echo ', noctalia plugins'))" || { warn "lint:$lint_bad"; bad=1; }
  have shellcheck || warn "shellcheck not installed (resi-shell update installs it)"
  if [ -f /usr/lib/security/pam_gnome_keyring.so ]; then
    grep -q pam_gnome_keyring /etc/pam.d/greetd 2>/dev/null && ok "keyring unlocks at login (PAM greetd)" || { warn "keyring not in /etc/pam.d/greetd (run: resi-shell update)"; bad=1; }
  fi
  have zsh && { zsh -ic 'exit' >/dev/null 2>&1 && ok "zsh loads its config" || { warn "zsh error"; bad=1; }; }
  have tmux && { [ -f "$HOME/.config/tmux/tmux.conf" ] && tmux -L residoc -f "$HOME/.config/tmux/tmux.conf" new -d -s x 2>/dev/null && tmux -L residoc kill-server && ok "tmux config OK" || { warn "tmux config error/missing"; bad=1; }; }
  [ "$(getent passwd "$USER" | cut -d: -f7)" = "/usr/bin/zsh" ] && ok "login shell is zsh" || warn "login shell is not zsh"
  if have noctalia-greeter; then
    # /var/lib/noctalia-greeter root-only (drwxr-x--- greeter:greeter): isinya tidak bisa dibaca user, TAPI
    # stat pada direktori itu sendiri boleh (induknya /var/lib terbaca). mtime-nya berubah setiap kali sync
    # menulis, jadi itulah bukti sync yang paling langsung, dan tidak bergantung pada teks log.
    #
    # Jangan kembali menebak dari teks log: doctor lama mencari "synced shell appearance to greeter", string
    # yang sudah tidak ada di binary noctalia 5.6 (dicek dengan `strings /usr/bin/noctalia`); sync yang
    # berhasil (pkexec noctalia-greeter-apply-appearance jalan 10:16:54, mtime folder 10:16:55) tetap
    # dilaporkan "never synced" (2026-12-07). Log tetap dipakai sebagai detail bila ada.
    state=/var/lib/noctalia-greeter
    if [ -d "$state" ]; then
      last=$(date -d "@$(stat -c %Y "$state")" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)
      ok "greeter state written $last (/var/lib/noctalia-greeter)"
    else
      warn "greeter never configured: $state missing (run: resi-shell install)"
    fi
  fi
  dropped=$(pkg_dropped); dropped_rc=$?
  if [ "$dropped_rc" = 2 ]; then
    warn "cannot check for packages dropped from the lists (needs git history and pacman in this repo)"
  elif [ -z "$dropped" ]; then
    ok "no package dropped from resi/packages.* while still installed"
  else
    warn "installed but no longer in resi/packages.* (the list lost the line, the machine did not):"
    printf '      %s\n' $dropped
    printf '      %s\n' "a new machine will not get these; put the line back in resi/packages.pacman or .aur," \
           "or record why it should stay unlisted in resi/packages.dropped-ok"
    bad=1
  fi
  if [ -d "$REPO/claude/.claude" ] && [ -d "$REPO/pi/.pi/agent" ]; then
    adtmp=$(mktemp -d); agent_drift_report "$adtmp" >"$adtmp/cur"
    if [ "${RESI_BLESS_AGENT_DRIFT:-0}" = 1 ]; then
      install -m644 "$adtmp/cur" "$AGENT_DRIFT_ALLOW"
      ok "agent drift baseline rewritten: resi/agent-drift.allow ($(grep -c '^##' "$adtmp/cur") sections)"
    elif [ ! -f "$AGENT_DRIFT_ALLOW" ]; then
      warn "no claude/pi drift baseline yet (create it: RESI_BLESS_AGENT_DRIFT=1 resi-shell doctor)"; bad=1
    elif diff -q "$AGENT_DRIFT_ALLOW" "$adtmp/cur" >/dev/null 2>&1; then
      ok "claude/pi agent resources in sync (only the approved platform differences)"
    else
      warn "claude/pi agent resources drifted beyond resi/agent-drift.allow:"
      diff "$AGENT_DRIFT_ALLOW" "$adtmp/cur" | grep -E '^[<>]' | cut -c1-100 | sed 's/^/      /' | head -20
      printf '      %s\n' "outer < / > = the approved baseline vs what the files say now" \
             "inner < / > = the claude copy vs the pi copy" \
             "unify the two copies, or approve: RESI_BLESS_AGENT_DRIFT=1 resi-shell doctor"
      bad=1
    fi
    rm -rf "$adtmp"
  fi
  (cd "$REPO" && git status --short | grep -q . && warn "repo has uncommitted changes" || ok "repo clean")
  (( bad )) && { echo; echo "Problems found. Run: resi-shell install"; return 1; } || echo "All healthy."
}

update_confirm() {
  (( YES )) && return 0
  box "Ready to update?" "" \
      "• git pull dotfiles, upgrade repo + AUR packages, restow, tmux/nvim plugins" \
      "• You cannot stop the update once you start!" \
      "• Make sure you're connected to power or have a full battery" "" \
      "Log: ~/.cache/resi-shell-update.log"
  echo
  confirm "Continue with update?" || { echo "Update cancelled."; exit 1; }
}

# Ala omarchy-update-orphan-pkgs + omarchy-update-pkg-prune: paket yatim ditawarkan untuk dihapus (default No,
# dilewati saat -y: hanya dilaporkan), cache paket dipangkas ke 2 versi terakhir (paccache dari pacman-contrib).
update_cleanup() {
  step "Clean up"
  local -a orphans; mapfile -t orphans < <(pacman -Qtdq 2>/dev/null || true)
  if (( ${#orphans[@]} )); then
    printf '  orphaned: %s\n' "${orphans[@]}"
    if (( YES )); then warn "${#orphans[@]} orphaned package(s) left in place (unattended run)"
    elif confirm "Remove ${#orphans[@]} orphaned package(s)?"; then run sudo pacman -Rns --noconfirm "${orphans[@]}" && ok "orphans removed"
    else echo "  keeping orphaned packages"; fi
  else ok "no orphaned packages"; fi
  if have paccache; then run sudo paccache -rk2 >/dev/null && ok "package cache pruned (2 versions kept)" || warn "paccache failed"
  else warn "paccache not found (pacman-contrib); package cache not pruned"; fi
}

# Ala omarchy-update-restart: tawarkan reboot bila kernel yang berjalan sudah tidak terpasang
# atau binary Hyprland yang berjalan sudah diganti.
update_restart() {
  (( DRY )) && return 0
  local need="" running; running="$(uname -r)"
  [[ -d /usr/lib/modules/$running ]] || need="Linux kernel has been updated (running: $running)."
  local exe; exe="$(readlink /proc/"$(pgrep -x Hyprland | head -1)"/exe 2>/dev/null || true)"
  [[ $exe == *"(deleted)"* ]] && need="${need:-Hyprland has been updated.}"
  [[ -z $need ]] && return 0
  echo; warn "$need"
  if confirm "Reboot now?"; then systemctl reboot; fi
}

# git pull yang ramah: perubahan lokal yang belum di-commit disimpan (stash) lalu dikembalikan,
# cabang yang menyimpang atau konflik saat mengembalikan dihentikan dengan petunjuk, bukan pesan git mentah.
# Repo hasil install ISO: HEAD = satu commit "Installed from ISO" tanpa sejarah, belum punya upstream. Setelah fetch,
# pindahkan HEAD (soft) ke commit asal ISO (.git/resi-iso-commit) supaya pohon kerja = commit itu dan `git pull` bisa
# fast-forward. Tanpa ini update pertama berhenti dengan "local branch has 1 commit not on origin".
iso_relink() {
  local marker="$REPO/.git/resi-iso-commit" base
  [ -f "$marker" ] || return 0
  (( DRY )) && { echo "  [dry] would link the ISO-installed repo to origin/main"; return 0; }
  git -C "$REPO" rev-parse -q --verify origin/main >/dev/null || timeout 120 git -C "$REPO" fetch -q origin main || return 1
  base="$(cat "$marker")"; git -C "$REPO" cat-file -e "${base:-none}^{commit}" 2>/dev/null || base=origin/main
  git -C "$REPO" reset -q --soft "$base" && git -C "$REPO" branch -q --set-upstream-to=origin/main main >/dev/null && rm -f "$marker"
  ok "dotfiles repo linked to origin/main (installed from ISO commit ${base:0:7})"
}

git_sync() {
  step "Dotfiles: git pull"
  cd "$REPO"
  run git fetch -q origin || { warn "git fetch failed (offline?). Continuing with the local copy."; cd - >/dev/null; return 0; }
  iso_relink || { warn "could not link the ISO-installed repo to origin/main; continuing with the local copy."; cd - >/dev/null; return 0; }
  local branch; branch="$(git rev-parse --abbrev-ref HEAD)"
  local dirty; dirty="$(git status --porcelain --untracked-files=no)"
  local behind ahead; behind="$(git rev-list --count HEAD..origin/"$branch" 2>/dev/null || echo 0)"; ahead="$(git rev-list --count origin/"$branch"..HEAD 2>/dev/null || echo 0)"
  if (( ahead > 0 )); then
    warn "Your local branch has $ahead commit(s) that are not on origin/$branch."
    echo "  Run in $REPO:  git pull --rebase && git push   then run: resi-shell update"; exit 1
  fi
  if (( behind == 0 )); then ok "dotfiles already up to date"; cd - >/dev/null; return 0; fi
  local stashed=0
  if [[ -n $dirty ]]; then
    local -a files; mapfile -t files < <(printf '%s\n' "$dirty" | sed 's/^ *\([A-Z?]*\) */\1  /')
    echo; box "Uncommitted changes in $REPO" "" "${files[@]}" "" \
        "origin/$branch has $behind new commit(s). They can be pulled with your changes" \
        "stashed first and re-applied afterwards (git stash / git pull / git stash pop)."
    echo
    if (( YES )) || confirm "Stash local changes, pull, and re-apply them?"; then
      run git stash push -q -m "resi-shell update $(date +%F_%T)" && stashed=1
    else
      echo "Update cancelled. Commit or stash your changes first:  cd $REPO && git status"; exit 1
    fi
  fi
  run git pull -q --ff-only || { warn "git pull failed. Fix it in $REPO (git status), then run: resi-shell update"; exit 1; }
  ok "pulled $behind commit(s) from origin/$branch"
  if (( stashed )); then
    if run git stash pop -q; then ok "local changes re-applied"
    else
      warn "Conflicts while re-applying your local changes:"
      git diff --name-only --diff-filter=U | sed 's/^/    /'
      echo "  Resolve them in $REPO (git status; your changes are also kept in: git stash list), then run: resi-shell update"; exit 1
    fi
  fi
  cd - >/dev/null
}

update() {
  update_confirm; sudo_keepalive
  git_sync
  [ -f "$OFFLINE_MARKER" ] && { step "Finishing the offline install (plugins that need GitHub)"; rm -f "$OFFLINE_MARKER"; }
  step "Update"
  pacman_packages; aur_packages
  step "Upgrade AUR packages"; if run yay -Sua --noconfirm; then ok "AUR up to date"; else warn "AUR upgrade failed; continuing with the rest of the update"; fi
  update_cleanup
  if have mise; then step "Update mise tools"; if MISE_MINIMUM_RELEASE_AGE=0 run mise up; then ok "mise tools up to date"; else warn "mise up failed; continuing"; fi; fi
  stow_all; system_extras; brave_extensions; webapps_default; lock_screen; tmux_plugins; nvim_plugins
  have hyprctl && run hyprctl reload >/dev/null; have noctalia && run noctalia msg config-reload >/dev/null 2>&1 || true
  noctalia_plugins      # plugin yang gagal diunduh saat first-login offline dipasang di sini begitu ada jaringan
  # Podman API: drop-in podman.service terbaru (restart saat balapan login, API persisten) untuk mesin yang sudah punya Podman.
  if have podman && [ -x "$HOME/.local/bin/hypr-docker-db" ]; then
    run "$HOME/.local/bin/hypr-docker-db" api-setup && ok "podman API service configured" || warn "podman API setup failed"
  fi
  arcane_setup
  # autostart.lua only runs at Hyprland start: (re)launch the battery watcher now. hypr-power is single-instance
  # (flock), so this is a no-op when it is already running. Spawned through Hyprland like autostart does.
  if have hyprctl && hyprctl version >/dev/null 2>&1 && [ -x "$HOME/.local/bin/hypr-power" ]; then
    run hyprctl dispatch "hl.dsp.exec_cmd(\"$HOME/.local/bin/hypr-power watch\")" >/dev/null 2>&1 && ok "battery watcher (hypr-power) running" || warn "could not start hypr-power watch"
    [ -x "$HOME/.local/bin/hypr-updates" ] && run hyprctl dispatch "hl.dsp.exec_cmd(\"$HOME/.local/bin/hypr-updates watch\")" >/dev/null 2>&1 && ok "update checker (hypr-updates) running"
    [ -x "$HOME/.local/bin/hypr-clipboard-toast" ] && run hyprctl dispatch "hl.dsp.exec_cmd(\"$HOME/.local/bin/hypr-clipboard-toast watch\")" >/dev/null 2>&1 && ok "clipboard toast (hypr-clipboard-toast) running"
  fi
  [ -x "$HOME/.local/bin/hypr-updates" ] && "$HOME/.local/bin/hypr-updates" check >/dev/null 2>&1 || true   # bersihkan indikator bar
  ok "update done"
  update_restart
}

# Kotak login lock screen kompak di tengah tiap monitor (seperti overlay legionarch/dynarch), untuk mesin tanpa overlay
# host. Ditulis ke ~/.config/noctalia/lockscreen-widgets.toml (di luar repo; path yang sama dipakai overlay host, jadi
# tidak menimpa overlay). Widget Noctalia terikat nama output, karena itu harus dibuat per mesin dari hyprctl.
# State GUI yang menimpa kunci ini dibuang lewat noctalia-drift --fix supaya file yang berlaku.
lockscreen_layout() {
  local f="$HOME/.config/noctalia/lockscreen-widgets.toml"
  [ -e "$f" ] && (( ! FORCE )) && return 0
  have hyprctl && have jq && hyprctl monitors -j >/dev/null 2>&1 || return 0
  local mons; mons=$(hyprctl monitors -j | jq -r '.[] | select(.disabled != true) | "\(.name) \((.width / .scale) | floor) \((.height / .scale) | floor)"')
  [ -n "$mons" ] || return 0
  step "Lock screen layout (compact login box, centered)"
  local order="" body="" name w h
  while read -r name w h; do
    order="${order:+$order, }\"lockscreen-login-box@$name\""
    body+="
    [lockscreen_widgets.widget.\"lockscreen-login-box@$name\"]
    box_height = 70.0
    box_width = 480.0
    cx = $((w / 2)).0
    cy = $((h / 2)).0
    output = \"$name\"
    placement_height = $h.0
    placement_width = $w.0
    rotation = 0.0
    type = \"login_box\"
        [lockscreen_widgets.widget.\"lockscreen-login-box@$name\".settings]
        background_color = \"surface_variant\"
        background_opacity = 0.6
        background_radius = 12.0
        center_password_text = false
        input_opacity = 1.0
        input_radius = 6.0
        layout = \"compact\"
        show_caps_lock = true
        show_keyboard_layout = true
        show_login_button = true
        show_media = true
        show_session_buttons = true
        show_unlock_hint = false
"
  done <<<"$mons"
  if (( DRY )); then echo "  [dry] would write $f for: $(echo "$mons" | awk '{print $1}' | tr '\n' ' ')"; return 0; fi
  {
    echo "# GENERATED by resi-shell (lockscreen_layout) for this machine's outputs; regenerate: resi-shell lockscreen-layout --force"
    echo "[lockscreen_widgets]"; echo "enabled = true"; echo "schema_version = 2"; echo "widget_order = [ $order ]"
    echo "    [lockscreen_widgets.grid]"; echo "    cell_size = 16"; echo "    major_interval = 4"; echo "    visible = true"
    printf '%s\n' "$body"
  } >"$f"
  [ -x "$HOME/.local/bin/noctalia-drift" ] && "$HOME/.local/bin/noctalia-drift" --fix >/dev/null 2>&1 || true
  have noctalia && noctalia msg config-reload >/dev/null 2>&1 || true
  ok "lock screen login box centered on: $(echo "$mons" | awk '{print $1}' | tr '\n' ' ')"
}

# Plugin Noctalia dari noctalia/plugins.toml: pastikan terpasang+aktif (butuh Noctalia jalan + internet). Idempotent.
# Sumber kind="path" (plugin lokal dari repo ini, mis. resi/island) didaftarkan dulu: tanpa itu
# `plugins enable` tidak menemukan plugin-nya. Sumber git bawaan tidak perlu didaftar ulang.
noctalia_plugins() {
  have noctalia && noctalia msg status >/dev/null 2>&1 || return 0
  local conf="$REPO/noctalia/.config/noctalia/plugins.toml"
  local name kind loc
  while read -r name kind loc; do
    [ -n "$name" ] || continue
    run noctalia msg plugins source add "$name" "$kind" "$loc" >/dev/null 2>&1 \
      && ok "plugin source $name ($loc)" || warn "could not register plugin source $name"
  done < <(awk '
    /^\[\[plugins\.source\]\]/ { n=""; k=""; l=""; next }
    /^\[/ { next }
    /^[[:space:]]*name[[:space:]]*=/     { n=$0 }
    /^[[:space:]]*kind[[:space:]]*=/     { k=$0 }
    /^[[:space:]]*location[[:space:]]*=/ { l=$0
      gsub(/^[^"]*"|"[^"]*$/, "", n); gsub(/^[^"]*"|"[^"]*$/, "", k); gsub(/^[^"]*"|"[^"]*$/, "", l)
      if (k == "path") print n, k, l }
  ' "$conf")
  local p; for p in $(sed -n 's/^enabled *= *\[\(.*\)\]/\1/p' "$conf" | tr -s '", ' '\n'); do
    if noctalia msg plugins list 2>/dev/null | grep -q "^$p .*enabled"; then ok "plugin $p enabled"
    else run noctalia msg plugins enable "$p" >/dev/null 2>&1 && ok "plugin $p installed and enabled" || warn "could not enable plugin $p (offline?)"; fi
  done
}

# Dari autostart.lua tiap start Hyprland; hanya bekerja bila penanda ada (ditulis install --chroot).
first_login() {
  [ -f "$FIRST_LOGIN_MARKER" ] || exit 0
  CHROOT=0
  gtk_theme
  arcane_setup
  if have noctalia; then for _ in $(seq 1 30); do noctalia msg status >/dev/null 2>&1 && break; sleep 1; done; fi
  greeter_sync                                  # bukan greeter(): itu butuh sudo (greeter.toml sudah dipasang saat --chroot)
  lockscreen_layout
  noctalia_plugins
  rm -f "$FIRST_LOGIN_MARKER"
  have noctalia && noctalia msg notification-show "resi-shell" "First-login setup finished (GTK theme, greeter sync)." >/dev/null 2>&1 || true
  ok "first-login setup done"
}

# Install offline: Noctalia tidak bisa mengunduh plugin (wallhaven) dari GitHub, jadi state plugin dibawa dari bundle
# vendor ISO (resi/iso/offline-repo.sh) ke ~/.local/state/noctalia/plugins; Noctalia memakainya apa adanya.
noctalia_plugins_vendor() {
  local t="${RESI_VENDOR:-/nonexistent}/noctalia-plugins.tar" d="${XDG_STATE_HOME:-$HOME/.local/state}/noctalia"
  [ -f "$t" ] && [ ! -d "$d/plugins" ] || return 0
  step "Noctalia plugins (offline bundle)"
  run mkdir -p "$d"; (( DRY )) || tar -xf "$t" -C "$d"
  ok "plugins from the offline vendor bundle: $(command ls "$d/plugins/materialized/official" 2>/dev/null | tr '\n' ' ')"
}

# Ekstensi Brave yang kita bawa (resi/brave-extensions, mis. whatsapp-slim dari Omarchy). brave-flags.conf memuatnya
# lewat --load-extension dengan path sistem yang tetap, karena file flag tidak bisa memakai ~ atau $HOME.
BRAVE_EXT_DIR=/usr/local/share/resi-shell/brave-extensions
brave_extensions() {
  [ -d "$REPO/resi/brave-extensions" ] || return 0
  step "Brave extensions"
  if run sudo install -d -m755 "$BRAVE_EXT_DIR" && run sudo cp -r --no-preserve=ownership "$REPO/resi/brave-extensions/." "$BRAVE_EXT_DIR/"; then
    ok "installed to $BRAVE_EXT_DIR: $(command ls "$REPO/resi/brave-extensions" | tr '\n' ' ')"
  else warn "could not install the Brave extensions (Brave will complain about --load-extension until this succeeds)"; fi
}

# Web app bawaan, seperti WhatsApp di Omarchy: dibuat sekali lewat hypr-webapp (ikon dari tema Papirus, jadi jalan
# offline). Penanda mencegahnya dibuat lagi setelah user menghapusnya lewat Remove > Web App.
webapps_default() {
  local marker="$HOME/.local/state/resi/webapps-default-done"
  [ -f "$marker" ] && return 0
  step "Default web apps"
  if [ -f "$HOME/.local/share/applications/WhatsApp.desktop" ]; then ok "WhatsApp already present"
  elif (( DRY )); then run "$HOME/.local/bin/hypr-webapp" install WhatsApp https://web.whatsapp.com/ whatsapp
  elif "$HOME/.local/bin/hypr-webapp" install WhatsApp https://web.whatsapp.com/ whatsapp >/dev/null; then ok "WhatsApp (web app, Brave window)"
  else warn "could not create the WhatsApp web app (hypr-webapp install WhatsApp https://web.whatsapp.com/ whatsapp)"; fi
  run mkdir -p "$(dirname "$marker")"; run touch "$marker"
}

# Lock screen = hyprlock (hypr-lock). Warna dirender Noctalia ke ~/.config/hypr/hyprlock-colors.conf saat tema berubah;
# sebelum render pertama file itu disalin dari hyprlock-colors.default.conf supaya `source =` di hyprlock.conf tidak gagal.
# hypridle (kait loginctl lock-session + kunci sebelum suspend) dijalankan autostart.lua; di sesi yang hidup distart di sini.
lock_screen() {
  step "Lock screen (hyprlock)"
  have hyprlock || { warn "hyprlock not installed; Super+Ctrl+L and idle lock will not work until it is (pacman -S hyprlock hypridle)"; return 0; }
  [ -f "$HOME/.config/hypr/hyprlock-colors.conf" ] || run cp "$HOME/.config/hypr/hyprlock-colors.default.conf" "$HOME/.config/hypr/hyprlock-colors.conf"
  # daftar widget per mesin (clock, date, user, hostname, battery) bila belum ada. Kosmetik: jangan pernah menggagalkan install (set -e).
  run "$HOME/.local/bin/hypr-lock" widgets --init || warn "hypr-lock widgets --init failed (lock screen still works, widgets stay empty: hypr-lock widgets)"
  if have hypridle && have hyprctl && hyprctl version >/dev/null 2>&1 && ! pgrep -x hypridle >/dev/null; then
    run hyprctl dispatch "hl.dsp.exec_cmd(\"hypridle\")" >/dev/null 2>&1 && ok "hypridle started (lock before sleep, loginctl lock-session)"
  fi
  ok "hyprlock ready (colors: $([ -f "$HOME/.config/hypr/hyprlock-colors.conf" ] && echo rendered || echo default))"
}

# Boot splash "Resi Arch" ala Omarchy: tema Plymouth, hook initramfs, `quiet splash`, branding Limine (lihat skripnya).
# Hanya di `install` (bukan update): mengubah initramfs dan konfigurasi bootloader.
boot_splash() {
  step "Boot splash (Plymouth theme, Limine branding)"
  if ! have plymouth-set-default-theme; then warn "plymouth not installed; boot splash skipped"; return; fi
  if run sudo bash "$REPO/resi/boot/setup-boot-splash.sh"; then ok "boot splash: Resi Arch"
  else warn "boot splash setup failed; the system still boots with the default text boot (retry: sudo $REPO/resi/boot/setup-boot-splash.sh)"; fi
}

install_all() {
  require_arch; sudo_keepalive
  pacman_packages; aur_helper; aur_packages; gpu_drivers
  shell_setup; stow_all; tmux_plugins; nvim_plugins; dirs_and_git; services; system_extras; arcane_setup; gtk_theme; greeter; brave_extensions; webapps_default; lock_screen; boot_splash
  (( CHROOT )) || { lockscreen_layout; noctalia_plugins; }   # di chroot tidak ada Hyprland/Noctalia: first-login yang mengerjakannya
  if (( OFFLINE )); then noctalia_plugins_vendor; run mkdir -p "$(dirname "$OFFLINE_MARKER")"; run touch "$OFFLINE_MARKER"; fi   # plugin nvim/tmux menyusul saat online
  finish
}

case "$CMD" in
  install)  install_all ;;
  update)   require_arch
            if [[ -z ${RESI_UPDATE_LOGGED:-} && -t 1 ]] && have script; then   # simpan log seperti omarchy-update
              exec env RESI_UPDATE_LOGGED=1 script -qefc "$(printf '%q ' "$0" "$@")" "$HOME/.cache/resi-shell-update.log"
            fi
            update ;;
  doctor)   doctor ;;
  packages) echo "# pacman"; pkglist "$REPO/resi/packages.pacman"; echo "# aur"; pkglist "$REPO/resi/packages.aur"
            # Daftar penuh "terpasang tapi tidak terdaftar", yang di doctor disaring lewat riwayat git.
            # Di sini tidak disaring: sebagai informasi memang itu yang ingin dilihat.
            if have pacman; then
              echo "# installed explicitly but not in either list (base system, hardware drivers, on-demand tools, your own)"
              cat "$REPO/resi/packages.pacman" "$REPO/resi/packages.aur" | pkglist /dev/stdin | LC_ALL=C sort -u >"${TMPDIR:-/tmp}/resi-listed.$$"
              pacman -Qeq 2>/dev/null | LC_ALL=C sort | LC_ALL=C comm -23 - "${TMPDIR:-/tmp}/resi-listed.$$"
              rm -f "${TMPDIR:-/tmp}/resi-listed.$$"
            fi ;;
  first-login) first_login ;;
  lockscreen-layout) lockscreen_layout ;;
  iso-relink) iso_relink ;;        # internal: dipakai installer ISO (resi-iso-postinstall) saat online
esac
