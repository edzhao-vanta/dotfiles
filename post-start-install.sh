#! /bin/bash
set -x

# Refuse to run if EFS_MOUNT_POINT isn't set
: "${EFS_MOUNT_POINT:?EFS_MOUNT_POINT must be set}"

# All of these segments will be symlinked from the home directory to your EFS drive.
# Herdr only links config.toml because its directory also holds sockets and logs.
for segment in .agents .claude .claude.json .codex .zsh_history .config/herdr/config.toml; do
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

# Claude Code only: Codex keeps its own adapted copies of some of these in ~/.agents/skills.
for skill in oncall-loop scoseg-bu-provision ship-it taste-pass trim-pr-description; do
  (cd "$obsidian_dir" && just marketplace skills add ./skills --skill "$skill" --agent claude-code --global --copy --yes) \
    || echo "WARNING: failed to install skill $skill"
done

if command -v rex >/dev/null 2>&1; then
  rex skill setup || echo "WARNING: failed to set up the rex skill"
fi
