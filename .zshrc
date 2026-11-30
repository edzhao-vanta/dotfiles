export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="devcontainers"

plugins=(
  git
  zsh-autosuggestions
  zsh-history-substring-search
  zsh-syntax-highlighting
)

# zsh-completions isn't an oh-my-zsh plugin; it only needs to be on fpath before oh-my-zsh runs compinit.
fpath+=$ZSH/custom/plugins/zsh-completions/src
zstyle ':omz:update' mode disabled

source $ZSH/oh-my-zsh.sh

[ -f /etc/profile.d/ona-secrets.sh ] && . /etc/profile.d/ona-secrets.sh

# Rex terminals start in $HOME, unlike Ona's SSH sessions, which start in the repo.
if [[ -n $REX_BLOCK && $PWD == $HOME ]]; then
  cd /workspaces/obsidian
fi

alias codex='codex --approve-for-me'

# Personal scripts, such as clean-worktrees.
export PATH="$HOME/dotfiles/bin:$PATH"
