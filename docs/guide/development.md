# Development tools

Menu > Install > Development sets up a language or tool with one click. Installed ones show a ✓, and
Menu > Remove > Development lists only what is installed.

## Languages

Most languages are installed through [mise](https://mise.jdx.dev), which is set up the first time you
need it.

| Through | Environments |
|---|---|
| mise | Ruby on Rails, Node.js, Bun, Deno, Go, PHP, Laravel, Symfony, Python (with uv), Elixir, Phoenix, Java, Zig, .NET, Clojure, Scala |
| rustup | Rust |
| opam | OCaml |

`resi-shell update` also updates the tools mise manages.

## Databases in containers

**Docker DB** starts a development database as a container: MySQL, PostgreSQL, Redis, MongoDB, MariaDB
or MSSQL. Each one listens only on this machine (`127.0.0.1`) and uses development passwords.

The containers run on **rootless Podman**, which is offered for installation the first time. The
`docker` and `docker compose` commands keep working through Podman's compatibility layer. If Docker is
already installed, it is used instead.

## Containers

<kbd>Super</kbd>+<kbd>Shift</kbd>+<kbd>D</kbd> (or Menu > Setup > Containers) opens podman-tui to look
at containers, images and logs.

For the same thing in a browser there is [Arcane](https://getarcane.app) on
`http://localhost:3552` (`arcane` / `arcane-admin` until you change it). It runs as a rootless Podman
Quadlet from the `containers` package of the repo and manages the same engine as the CLI and
podman-tui, so a database started from the menu shows up there. `resi-shell install` and `update` set
it up and create its encryption key on a new machine; the port is bound to this machine only.

::: warning Keep the encryption key
Arcane encrypts its database with a Podman secret that the installer creates once and prints. Save it
in your password manager: without it a restored `arcane-data` volume cannot be read. `resi-shell
doctor` warns when the secret is missing. The reasoning is in the
[design notes](https://github.com/suryakencana007/dotconfigfiles/blob/main/NOTES.md).
:::

## Web apps

Menu > Install > Web App turns a website into an app: its own window, its own icon in the launcher.
Remove it again under Menu > Remove > Web App.

**WhatsApp** is preinstalled this way: a launcher entry that opens `web.whatsapp.com` in its own Brave
window. A small bundled Brave extension ("WhatsApp Slim") collapses the chat
list to an avatar rail when the window is narrower than 1100 px, so WhatsApp stays usable in a tiled
layout, and switches WhatsApp Web to follow the desktop's dark/light theme. Removing WhatsApp under
Menu > Remove > Web App is permanent; the installer does not bring it back.
