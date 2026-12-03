# If you come from bash you might have to change your $PATH.
# export PATH=$HOME/bin:$HOME/.local/bin:/usr/local/bin:$PATH

# Add custom completions directory if it exists
if [[ -d "${HOME}/.local/share/zsh/completions" ]]; then
    fpath=(${HOME}/.local/share/zsh/completions $fpath)
fi

export EDITOR="nvim"
export SYSTEMD_EDITOR="$EDITOR"
export FCEDIT="$EDITOR"
export VISUAL="$EDITOR"
export SUDO_EDITOR="$EDITOR"

# Path to your Oh My Zsh installation.
export ZSH="$HOME/.oh-my-zsh"

# Set name of the theme to load --- if set to "random", it will
# load a random theme each time Oh My Zsh is loaded, in which case,
# to know which specific one was loaded, run: echo $RANDOM_THEME
# See https://github.com/ohmyzsh/ohmyzsh/wiki/Themes
ZSH_THEME="robbyrussell"

# Set list of themes to pick from when loading at random
# Setting this variable when ZSH_THEME=random will cause zsh to load
# a theme from this variable instead of looking in $ZSH/themes/
# If set to an empty array, this variable will have no effect.
# ZSH_THEME_RANDOM_CANDIDATES=( "robbyrussell" "agnoster" )

# Uncomment the following line to use case-sensitive completion.
# CASE_SENSITIVE="true"

# Uncomment the following line to use hyphen-insensitive completion.
# Case-sensitive completion must be off. _ and - will be interchangeable.
# HYPHEN_INSENSITIVE="true"

# Uncomment one of the following lines to change the auto-update behavior
# zstyle ':omz:update' mode disabled  # disable automatic updates
# zstyle ':omz:update' mode auto      # update automatically without asking
# zstyle ':omz:update' mode reminder  # just remind me to update when it's time

# Uncomment the following line to change how often to auto-update (in days).
# zstyle ':omz:update' frequency 13

# Uncomment the following line if pasting URLs and other text is messed up.
# DISABLE_MAGIC_FUNCTIONS="true"

# Uncomment the following line to disable colors in ls.
# DISABLE_LS_COLORS="true"

# Uncomment the following line to disable auto-setting terminal title.
# DISABLE_AUTO_TITLE="true"

# Uncomment the following line to enable command auto-correction.
# ENABLE_CORRECTION="true"

# Uncomment the following line to display red dots whilst waiting for completion.
# You can also set it to another string to have that shown instead of the default red dots.
# e.g. COMPLETION_WAITING_DOTS="%F{yellow}waiting...%f"
# Caution: this setting can cause issues with multiline prompts in zsh < 5.7.1 (see #5765)
# COMPLETION_WAITING_DOTS="true"

# Uncomment the following line if you want to disable marking untracked files
# under VCS as dirty. This makes repository status check for large repositories
# much, much faster.
# DISABLE_UNTRACKED_FILES_DIRTY="true"

# Uncomment the following line if you want to change the command execution time
# stamp shown in the history command output.
# You can set one of the optional three formats:
# "mm/dd/yyyy"|"dd.mm.yyyy"|"yyyy-mm-dd"
# or set a custom format using the strftime function format specifications,
# see 'man strftime' for details.
# HIST_STAMPS="mm/dd/yyyy"

# Would you like to use another custom folder than $ZSH/custom?
# ZSH_CUSTOM=/path/to/new-custom-folder

# Which plugins would you like to load?
# Standard plugins can be found in $ZSH/plugins/
# Custom plugins may be added to $ZSH_CUSTOM/plugins/
# Example format: plugins=(rails git textmate ruby lighthouse)
# Add wisely, as too many plugins slow down shell startup.
plugins=(git zsh-autosuggestions kubectl kubectx k9s tmux vi-mode gradle-completion)

source $ZSH/oh-my-zsh.sh

# Show the last three directories in the prompt instead of only the current one.
PROMPT="${PROMPT//\%c/%3~}"

# User configuration

# export MANPATH="/usr/local/man:$MANPATH"

# You may need to manually set your language environment
# export LANG=en_US.UTF-8

# Preferred editor for local and remote sessions
if [[ -n $SSH_CONNECTION ]]; then
  export EDITOR='vim'
else
  export EDITOR='nvim'
fi


alias nvim-bare="nvim --noplugin"
## VIM MODE IN ZSH
# # enable vim mode
# bindkey -v
# # edit command line with editor
# autoload edit-command-line 
# zle -N edit-command-line
# bindkey -M vicmd v edit-command-line
#
#
# export VI_MODE_SET_CURSOR=true
#
# function zle-keymap-select {
#   if [[ ${KEYMAP} == vicmd ]]; then
#     echo -ne '\e[2 q' # block cursor 
#   else 
#     echo -ne '\e[6 q' # block cursor 
#   fi
# }
# zle -N zle-keymap-select
#
# # start in insert mode
# function zle-line-init(){
#   zle -K viins
#   echo -ne '\e[6 q'
# }
# zle -N zle-line-init
#
#
# function vi-yank-clipboard {
#   zle vi-yank 
#   echo "$CUTBUFFER" | wl-copy
# }
# zle -N vi-yank-clipboard
# bindkey -M vicmd 'y' vi-yank-clipboard



# Compilation flags
# export ARCHFLAGS="-arch $(uname -m)"

# Set personal aliases, overriding those provided by Oh My Zsh libs,
# plugins, and themes. Aliases can be placed here, though Oh My Zsh
# users are encouraged to define aliases within a top-level file in
# the $ZSH_CUSTOM folder, with .zsh extension. Examples:
# - $ZSH_CUSTOM/aliases.zsh
# - $ZSH_CUSTOM/macos.zsh
# For a full list of active aliases, run `alias`.
#
# Example aliases
# alias zshconfig="mate ~/.zshrc"
# alias ohmyzsh="mate ~/.oh-my-zsh"
export JAVA_HOME=$(readlink -f /usr/bin/java | sed "s:/bin/java::")

alias hist=" history |  fzf " #--bind 'enter:become({+2})'"
alias lg="lazygit"

# # alias zoxide if installed
# which zoxide >/dev/null 2>&1  && alias cd="zoxide"

source <(fzf --zsh)

if [ -e "$HOME/.zsh_custom" ]
then
  source ~/.zsh_custom
fi
# coursier stuff
COURSIER_FOLDER="$HOME/.local/share/coursier/bin"
if [ -e "$COURSIER_FOLDER" ]; then 
  export PATH="$PATH:$COURSIER_FOLDER"
fi 
export PATH=$HOME/.local/bin:$PATH
export PATH=~/.npm-global/bin:$PATH

if [ -f "~/.zsh_custom" ]; then
	source ~/.zsh_custom
fi
export PATH="$HOME/.npm-global/bin:$PATH"
export PATH="$HOME/.cargo/bin:$PATH"
# Krew section
if [ -f "$KREW_ROOT"]; then 
  export PATH="${KREW_ROOT:-$HOME/.krew}/bin:$PATH"
fi 
if [ -z "$GOPATH" ]
then
  export GOPATH="$HOME/go"
  export PATH=$PATH:$GOPATH/bin
fi 
#
[ -f "$HOME/.kubectl_aliases" ] && source ~/.kubectl_aliases

#export DOCKER_HOST=unix:///run/user/1000/podman/podman.sock
alias docker-compose="docker compose"
command -v workmux >/dev/null 2>&1 && alias wm='workmux' && eval "$(workmux completions zsh)"


# mise
export MISE_OVERRIDE_TOOL_VERSIONS_FILENAMES=none
eval "$(~/.local/bin/mise activate zsh)"


if [ -e "/opt/nvim-linux-x86_64/bin" ]; then
	export PATH="$PATH:/opt/nvim-linux-x86_64/bin"
fi 

# opencode
export PATH=/home/carlo/.opencode/bin:$PATH

#export PATH="${ASDF_DATA_DIR:-$HOME/.asdf}/shims:$PATH"

export PATH="$PATH:/usr/local/cuda-13/bin"
export PATH="$PATH:/home/carlo/workspace/llama.cpp/build/bin"


alias claude='systemd-run --user --scope -p MemoryMax=12G claude'

alias cd_mono="cd $HOME/workspace/camunda/monorepo/"
alias cd_wt="cd $HOME/workspace/camunda/monorepo_worktrees"
alias pi-dev='firejail --profile="$HOME/.config/firejail/camunda-monorepo.profile" pi'
source  ~/.c8ctl-zsh-completions.zsh

# Add JBang to environment
alias j!=jbang
export PATH="$HOME/.jbang/bin:$PATH"

partition() {
  echo $(( $1 >> 51 ))
}

# Gradle worker limits
alias grw='systemd-run --user --scope -q -p CPUQuota=400% -p MemoryHigh=12G nice -n 10 ./gradlew'

eval "$(atuin init zsh)"

# Custom shell functions (cd_branch, ...)
[ -f "$HOME/.zsh_functions" ] && source "$HOME/.zsh_functions"

