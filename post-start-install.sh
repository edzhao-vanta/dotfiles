#! /bin/bash
set -x

# Refuse to run if EFS_MOUNT_POINT isn't set
: "${EFS_MOUNT_POINT:?EFS_MOUNT_POINT must be set}"

# An unmounted mount point is just a local folder: linking into it would hide everything written there once EFS mounts.
if mountpoint -q "$EFS_MOUNT_POINT"; then
  # ~/.codex used to be linked to EFS whole. Make it a real local folder again before linking files inside it.
  if [ -L "$HOME/.codex" ]; then
    rm "$HOME/.codex"
  fi

  # All of these segments will be symlinked from the home directory to your EFS drive.
  # Codex shares only its login and settings: machines writing to one shared ~/.codex break each other's state.
  for segment in .agents .claude .claude.json .codex/auth.json .codex/config.toml .codex/hooks.json .codex/rules \
      .zsh_history .config/gh .config/pup .cursor .cursor-server; do
    efs_path="$EFS_MOUNT_POINT/$segment"
    home_path="$HOME/$segment"
    mkdir -p "$(dirname "$efs_path")" "$(dirname "$home_path")"

    if [ -e "$efs_path" ]; then
      # EFS already has this segment — normal case: relink local to point at it.
      if [ -e "$home_path" ] || [ -L "$home_path" ]; then
        rm -rf "$home_path"
      fi
      ln -s "$efs_path" "$home_path" || true

    elif [ -e "$home_path" ] && [ ! -L "$home_path" ]; then
      # EFS is missing it, but we have a real local copy — seed EFS from it.
      echo "NOTICE: $efs_path missing, restoring from local copy at $home_path"
      if cp -a "$home_path" "$efs_path"; then
        rm -rf "$home_path"
        ln -s "$efs_path" "$home_path" || true
      else
        echo "ERROR: failed to copy $home_path to $efs_path — leaving local copy untouched, not linking"
      fi

    else
      # EFS is missing it, and there's no usable local copy to restore from
      # (either nothing exists locally, or it's just a dangling symlink).
      echo "WARNING: $efs_path missing and no local copy to restore from at $home_path — skipping"
    fi
  done
else
  echo "WARNING: $EFS_MOUNT_POINT is not mounted — skipping EFS links"
fi

# Start Rex only after ~/.claude is linked to EFS, so restored Claude panes see their credentials.
rex server start || echo "WARNING: failed to start the Rex server"


# Clone the SCOSEG knowledge base next to obsidian. This runs on every start, so skip it if the clone already exists.
kb_dir=/workspaces/sco-seg-knowledge-base
if [ ! -d "$kb_dir/.git" ]; then
  git clone https://github.com/VantaInc/sco-seg-knowledge-base.git "$kb_dir" \
    || echo "WARNING: failed to clone sco-seg-knowledge-base"
fi

obsidian_dir=/workspaces/obsidian

# Let fetch overwrite tags that CI moves so pulls never fail with "would clobber existing tag".
# This can't live in .gitconfig: a global tag refspec collides with clone's own and makes `git clone` fail.
tag_refspec='+refs/tags/*:refs/tags/*'
if ! git -C "$obsidian_dir" config --get-all remote.origin.fetch | grep -qxF "$tag_refspec"; then
  git -C "$obsidian_dir" config --add remote.origin.fetch "$tag_refspec" \
    || echo "WARNING: failed to add tag refspec to $obsidian_dir"
fi

# Install the SCOSEG skills from Obsidian's skills registry. Global installs land on EFS,
# so re-running on each start refreshes them with whatever the checkout currently has.
for skill in scoseg-kb scoseg-local-env; do
  (cd "$obsidian_dir" && just marketplace skills add ./skills --skill "$skill" --agent claude-code codex --global --copy --yes) \
    || echo "WARNING: failed to install skill $skill"
done
