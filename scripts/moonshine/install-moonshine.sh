#!/bin/bash

dotdir=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
configdir="$HOME/.config"
user=$(id -un)

function install_moonshine {
    echo -e "\e[1;32m==>\e[0m Installing moonshine"
    yay -S --needed --noconfirm moonshine-bin
    if ! command -v moonshine >/dev/null; then
        echo "moonshine is not installed, aborting"
        exit 1
    fi
}

function create_symlinks {
    config=$configdir/moonshine/config.toml
    mkdir -p "$configdir/moonshine"
    # keep an existing config that is not a symlink
    if [[ -f "$config" && ! -L "$config" ]]; then
        mv "$config" "$config.bak.$(date +%Y%m%d%H%M%S)"
    fi
    ln -sf "$dotdir/config/moonshine/config.toml" "$config"
}

function setup_permissions {
    # the moonshine group may inhibit sleep and suspend/restart/shut down (polkit rules)
    sudo usermod -aG moonshine "$user"
    # load the virtual input modules without a reboot
    sudo systemctl restart systemd-modules-load
}

function install_systemd_service {
    echo -e "\e[1;32m==>\e[0m Enabling moonshine systemd service"
    if systemctl --user --quiet is-enabled sunshine 2>/dev/null; then
        echo "WARNING: sunshine is enabled and uses the same ports, disable it with:"
        echo "  systemctl --user disable --now sunshine sunshine-sleep-watch"
    fi
    sudo systemctl daemon-reload
    sudo systemctl enable "moonshine@$user"
    # restart, so a running service picks up the config (ends a running stream)
    sudo systemctl restart "moonshine@$user"
}

install_moonshine
create_symlinks
setup_permissions
install_systemd_service
