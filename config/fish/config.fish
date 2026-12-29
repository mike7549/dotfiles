## Source from conf.d before our fish config
source /usr/share/cachyos-fish-config/conf.d/done.fish

function fish_greeting
end

set -x JAVA_HOME $(dirname $(dirname $(readlink -f $(which java))))
set -x CAPACITOR_ANDROID_STUDIO_PATH /usr/bin/android-studio
set -x ANDROID_SDK_ROOT /opt/android-sdk/
set -x CHROME_BIN /usr/bin/chromium
set -x EDITOR /usr/bin/nvim

# Format man pages
set -x MANROFFOPT "-c"
set -x MANPAGER "sh -c 'col -bx | bat -l man -p'"

# Set settings for https://github.com/franciscolourenco/done
set -U __done_min_cmd_duration 10000
set -U __done_notification_urgency_level low

## Environment setup
# Apply .profile: use this to put fish compatible .profile stuff in
if test -f ~/.fish_profile
  source ~/.fish_profile
end

# Add ~/.local/bin to PATH
if test -d ~/.local/bin
    if not contains -- ~/.local/bin $PATH
        set -p PATH ~/.local/bin
    end
end

# Add depot_tools to PATH
if test -d ~/Applications/depot_tools
    if not contains -- ~/Applications/depot_tools $PATH
        set -p PATH ~/Applications/depot_tools
    end
end


## Functions
# Functions needed for !! and !$ https://github.com/oh-my-fish/plugin-bang-bang
function __history_previous_command
  switch (commandline -t)
  case "!"
    commandline -t $history[1]; commandline -f repaint
  case "*"
    commandline -i !
  end
end

function __history_previous_command_arguments
  switch (commandline -t)
  case "!"
    commandline -t ""
    commandline -f history-token-search-backward
  case "*"
    commandline -i '$'
  end
end

if [ "$fish_key_bindings" = fish_vi_key_bindings ];
  bind -Minsert ! __history_previous_command
  bind -Minsert '$' __history_previous_command_arguments
else
  bind ! __history_previous_command
  bind '$' __history_previous_command_arguments
end

# Fish command history
function history
    builtin history --show-time='%F %T '
end

function backup --argument filename
    cp $filename $filename.bak
end

# Copy DIR1 DIR2
function copy
    set count (count $argv | tr -d \n)
    if test "$count" = 2; and test -d "$argv[1]"
        set from (echo $argv[1] | trim-right /)
        set to (echo $argv[2])
        command cp -r $from $to
    else
        command cp $argv
    end
end


function update_all
	echo -e "\e[1;32m==>\e[0m Looking for new Plug version"
    nvim --headless +'PlugUpgrade' +qa >/dev/null 2>&1
	printf '\n'
	echo -e "\e[1;32m==>\e[0m Updating Plug Plugins"
	nvim --headless +'PlugUpdate' +qa >/dev/null 2>&1
	printf '\n'
    if type -q protonplus
        protonplus update all
    else
		printf '\n'
        echo -e "\e[1;32m==>\e[0m ProtonPlus not installed, skipping"
        printf '\n'
    end

    # config.fish is symlinked from the dotfiles repo, so find the script from there
    set -l appimage_script (path resolve ~/.config/fish/config.fish | path dirname)/../../scripts/update_appimages.sh
    echo -e "\e[1;32m==>\e[0m Updating AppImages"
    if test -x $appimage_script
        $appimage_script update
    else
        echo "update_appimages.sh not found, skipping"
    end
    printf '\n'

    arch-update
end

function create_pyvenv
    if test (count $argv) -lt 2 -o (count $argv) -gt 4
        echo "Usage: create_pyvenv <venv_name> <requirements_file> [python_version] [env_file]"
        return 1
    end

    set -l python_bin python

    if test (count $argv) -ge 3
        pyenv install "$argv[3]"
        set -l resolved_version (pyenv latest --known "$argv[3]")
        set python_bin (pyenv root)/versions/$resolved_version/bin/python
    end

    $python_bin -m venv "$HOME/.venv/$argv[1]"
    source "$HOME/.venv/$argv[1]/bin/activate.fish"

    python -m pip install -r "$argv[2]"

    if test (count $argv) -eq 4
        cp "$argv[4]" "$HOME/.venv/$argv[1]/.env"
    end
end

function pyvenv
    if test (count $argv) -ne 1
        echo "Usage: pyvenv <venv_name>"
        return 1
    end
    source "$HOME/.venv/$argv[1]/bin/activate.fish"
    set -l env_file "$HOME/.venv/$argv[1]/.env"
    if test -f $env_file
        if string match -q '#!*' (head -1 $env_file)
            source $env_file
        else
            for line in (grep -v '^\s*#' $env_file | grep -v '^\s*$')
                set -l parts (string split -m 1 '=' $line)
                set -l value (string replace -r '^"(.*)"$' '$1' -- $parts[2])
                set value (string replace -r "^'(.*)'\$" '$1' -- $value)
                set -gx (string replace -r '^\s*export\s+' '' $parts[1]) $value
            end
        end
    end
end

function adb_connect_mdns
    for line in (avahi-browse --terminate --resolve --parsable --no-db-lookup _adb-tls-connect._tcp)
        if not string match -q '=*' $line
            continue
        end

        set fields (string split ';' $line)
        set uri "$fields[8]:$fields[9]"

        echo "INFO: it will try to connect on $uri"
        set adb_result (adb connect $uri)
        echo $adb_result

        # Note: adb exits with 0 even if the connection fails,
        # so I'm checking its output
        if string match -q '*connected*' $adb_result
            echo "INFO: successfully connected"
            return 0
        end
    end

    echo "ERROR: unable to identify the ADB port on the android device"
    return 1
end

function power_timer 
	set -l usage "Usage: power_time <time> [suspend|hiberante|poweroff] e.g. power_timer 15m hibernate"
	if test (count $argv) -lt 1 -o (count $argv) -gt 2; or not string match -qr '^\d+[smh]?$' -- $argv[1]
		echo $usage >&2
		return 1
	end

	set -l action suspend
	if set -q argv[2]
		set action $argv[2]
	end
	if not contains -- $action suspend hibernate poweroff
		echo "Unknown action '$action'" >&2
		echo $usage >&2
		return 1
	end

	set -l num (string match -r '^\d+' -- $argv[1])
	set -l secs $num
	switch $argv[1]
		case '*h'
			set secs (math "$num * 3600")
		case '*m'
			set secs (math "$num * 60")
	end

	set -l end_time (math (date +%s) + $secs)
	set -l remaining $secs
	while test $remaining -gt 0
		set -l h (math "floor($remaining / 3600)")
		set -l m (math "floor($remaining % 3600 / 60)")
		set -l s (math "$remaining % 60")
		printf '\r%s in %02d:%02d:%02d (Ctrl+C to cancel) ' $action $h $m $s
		sleep 1
		set remaining (math $end_time - (date +%s))
	end

	printf '\r%s now...%-30s\n' $action ''
	systemctl $action
end

function win_reboot
    set -l entry (efibootmgr | string match -r '^Boot[0-9A-Fa-f]{4}\*? .*Windows Boot Manager.*')
    if test -z "$entry"
        echo "ERROR: unable to find Windows Boot Manager entry in efibootmgr"
        return 1
    end

    set -l bootnum (string sub -s 5 -l 4 (string split -f 1 ' ' -- $entry))
    echo "INFO: setting BootNext to $bootnum (Windows Boot Manager) and rebooting"
    sudo efibootmgr -n $bootnum
    and systemctl reboot
end

function run_nvim --description 'nvim, or sudoedit if the file is not writable by me'
    set -l f $argv[1]
    if test -w "$f"; or begin; not test -e "$f"; and test -w (dirname "$f"); end
        nvim $argv
    else
        sudoedit $argv
    end
end

## Useful aliases
# Replace ls with eza
alias ls='eza -al --color=always --group-directories-first --icons' # preferred listing
alias la='eza -a --color=always --group-directories-first --icons'  # all files and dirs
alias ll='eza -l --color=always --group-directories-first --icons'  # long format
alias lt='eza -aT --color=always --group-directories-first --icons' # tree listing
alias l.="eza -a | grep -e '^\.'"                                     # show only dotfiles

# Common use
alias fixpacman="sudo rm /var/lib/pacman/db.lck"
alias tarnow='tar -acf '
alias untar='tar -zxvf '
alias wget='wget -c '
alias psmem='ps auxf | sort -nr -k 4'
alias psmem10='ps auxf | sort -nr -k 4 | head -10'
alias ..='cd ..'
alias ...='cd ../..'
alias ....='cd ../../..'
alias .....='cd ../../../..'
alias ......='cd ../../../../..'
alias dir='dir --color=auto'
alias vdir='vdir --color=auto'
alias grep='grep --color=auto'
alias fgrep='fgrep --color=auto'
alias egrep='egrep --color=auto'
alias hw='hwinfo --short'                                   # Hardware Info
alias big="expac -H M '%m\t%n' | sort -h | nl"              # Sort installed packages according to size in MB
alias gitpkg='pacman -Q | grep -i "\-git" | wc -l'          # List amount of -git packages
alias update='yay -Syu'
alias inst='yay -S'
alias uinst='yay -Rsnc'
alias search='yay -Ss'
alias vim='run_nvim'
# Get fastest mirrors
alias mirror="sudo cachyos-rate-mirrors"

# Cleanup orphaned packages
alias cleanup='sudo pacman -Rns (pacman -Qtdq)'

# Get the error messages from journalctl
alias jctl="journalctl -p 3 -xb"

# Recent installed packages
alias rip="expac --timefmt='%Y-%m-%d %T' '%l\t%n %v' | sort | tail -200 | nl"


fish_config theme choose Dracula
