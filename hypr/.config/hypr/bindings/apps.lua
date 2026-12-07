-- Aplikasi. Dasar: Omarchy bindings/applications.lua, diarahkan ke app di mesin ini.
o.bind("SUPER + RETURN", "Terminal", "alacritty")
o.bind("SUPER + ALT + RETURN", "Terminal + tmux", "alacritty -e tmux new-session -A -s main")
o.bind("SUPER + SHIFT + RETURN", "Browser", "brave")
o.bind("SUPER + SHIFT + B", "Browser", "brave")
o.bind("SUPER + SHIFT + ALT + B", "Browser (private)", "brave --incognito")
o.bind("SUPER + SHIFT + F", "File manager", "luciole")
o.bind("SUPER + SHIFT + N", "Editor (nvim)", "alacritty -e nvim")
o.bind("SUPER + CTRL + T", "Activity (btop)", "alacritty --class TUI.float -e btop")
o.bind("SUPER + SHIFT + D", "Containers (podman-tui)", "alacritty --class TUI.large -e " .. os.getenv("HOME") .. "/.local/bin/hypr-containers")   -- ala Docker TUI Omarchy
o.bind("SUPER + SHIFT + M", "Music (Spotify)", "spotify")

-- Web app (jendela tanpa tab) lewat Brave
o.bind("SUPER + SHIFT + A", "ChatGPT", "brave --app=https://chatgpt.com")
o.bind("SUPER + SHIFT + Y", "YouTube", "brave --app=https://youtube.com/")
o.bind("SUPER + SHIFT + ALT + G", "WhatsApp", "brave --app=https://web.whatsapp.com/")

-- Launcher & menu lewat rofi (gaya Omarchy). Launcher Noctalia tetap bisa dibuka dari ikon di bar.
o.bind("SUPER + ALT + SPACE", "Apps", os.getenv("HOME") .. "/.local/bin/rofi-toggle apps")
