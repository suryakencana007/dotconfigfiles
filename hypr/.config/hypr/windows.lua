-- Window rules. Dasar: Omarchy default/hypr/windows.lua + apps/system.lua + apps/terminals.lua.
-- Sintaks rule: https://wiki.hypr.land/Configuring/Basics/Window-Rules/

o.window(".*", { suppress_event = "maximize" })

-- Semua window dapat tag default-opacity; app tertentu melepasnya di bawah.
o.window(".*", { tag = "+default-opacity" })

-- Perbaiki drag di XWayland.
o.window({ class = "^$", title = "^$", xwayland = true, float = true, fullscreen = false, pin = false }, { no_focus = true })

-- Tag terminal (dipakai binding clipboard universal).
o.window("(Alacritty|kitty|com.mitchellh.ghostty|foot|wezterm|TUI\\..*)", { tag = "+terminal" })

-- Window mengambang di tengah.
o.window({ tag = "floating-window" }, { float = true })
o.window({ tag = "floating-window" }, { center = true })
o.window({ tag = "floating-window" }, { size = { 875, 600 } })
o.window("(TUI.float|imv|mpv|org.gnome.Evince|org.pulseaudio.pavucontrol|nm-connection-editor|blueman-manager)", { tag = "+floating-window" })

-- Dialog portal (file picker, screen share) selalu mengambang.
o.window("xdg-desktop-portal-gtk", { tag = "+floating-window" })
o.window({ class = "(luciole|Luciole|thunar|Thunar|brave-browser)", title = "^(Open.*Files?|Open [F|f]older.*|Save.*Files?|Save.*As|Save|All Files|[C|c]hoose.*)" }, { tag = "+floating-window" })

-- Jendela daftar keybinding (Super+K): class sendiri supaya ukurannya tidak ditimpa tag floating-window.
o.window("^hypr-keybindings$", { float = true })
o.window("^hypr-keybindings$", { center = true })
o.window("^hypr-keybindings$", { size = { 900, 860 } })
o.window("^hypr-keybindings$", { tag = "+terminal" })

-- TUI besar (podman-tui, dll): mengambang di tengah, lebih lega dari TUI.float.
o.window("^TUI.large$", { float = true })
o.window("^TUI.large$", { center = true })
o.window("^TUI.large$", { size = { 1100, 760 } })
o.window("^TUI.large$", { tag = "+terminal" })

-- Pemasang paket (menu Install > Package / AUR): daftar + pratinjau info paket butuh jendela lebih tinggi.
o.window("^hypr-pkg-install$", { float = true })
o.window("^hypr-pkg-install$", { center = true })
o.window("^hypr-pkg-install$", { size = { 1000, 800 } })
o.window("^hypr-pkg-install$", { tag = "+terminal" })

-- Theme carousel (Super+Shift+Ctrl+Space): overlay satu layar penuh, mengambang & disematkan di atas segalanya.
o.window("^hypr-theme-carousel$", { float = true })
o.window("^hypr-theme-carousel$", { move = "0 0" })
o.window("^hypr-theme-carousel$", { pin = true })
o.window("^hypr-theme-carousel$", { border_size = 0 })
o.window("^hypr-theme-carousel$", { rounding = 0 })
o.window("^hypr-theme-carousel$", { tag = "-default-opacity" })
o.window("^hypr-theme-carousel$", { opacity = "1 1" })

-- nwg-displays (Setup > Monitors): mengambang di tengah, ukuran diatur aplikasinya sendiri.
o.window("^nwg-displays$", { float = true })
o.window("^nwg-displays$", { center = true })

-- Jendela Settings Noctalia (dari docs Noctalia).
o.window("dev.noctalia.Noctalia", { float = true })
o.window("dev.noctalia.Noctalia", { size = { 1080, 920 } })

-- Media tanpa transparansi.
local media = "^(zoom|vlc|mpv|org.kde.kdenlive|com.obsproject.Studio|imv)$"
o.window(media, { tag = "-default-opacity" })
o.window(media, { opacity = "1 1" })

-- Spotify selalu dibuka di workspace 5 (fokus ikut pindah; pakai "5 silent" kalau tidak mau pindah).
o.window("^(Spotify|spotify)$", { workspace = "5" })

-- Cegah idle/lock saat window bertag noidle terbuka.
o.window({ tag = "noidle" }, { idle_inhibit = "always" })

-- Waydroid (full UI) sebagai HP: jendela portrait 720x1280 di monitor HDMI, sama dengan
-- persist.waydroid.width/height; density 320 di Android -> sw360dp (bukan tablet).
o.window("^Waydroid$", { float = true })
o.window("^Waydroid$", { monitor = "HDMI-A-1" })
o.window("^Waydroid$", { size = { 720, 1280 } })
o.window("^Waydroid$", { center = true })
o.window("^Waydroid$", { tag = "-default-opacity" })

-- Opacity default, diterapkan terakhir setelah app sempat opt-out.
o.window({ tag = "default-opacity" }, { opacity = "0.985 0.96" })
