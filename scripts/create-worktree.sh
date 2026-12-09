#!/usr/bin/env bash
# Creates a git worktree under .claude/worktrees/<slug> for local (non-Docker) dev,
# ready to run via .local/scripts/dev.sh.
#
# This script does the WIRING only: copies gitignored secrets/env files as-is,
# symlinks backend/data back to the main worktree, copies settings.local.json so
# hooks still work inside the new worktree, links local agent skills so Codex has
# the same capabilities in each checkout (plus the .codex/ config folder), and
# symlinks AGENTS.md/CLAUDE.md back to the main checkout (plus CLAUDE.local.md
# when present). The scripts themselves are NOT copied — they live in .local/,
# which is symlinked below, so every worktree runs the main checkout's copy.
#
# It does NOT install dependencies or build shared — run your project's setup
# script by hand afterwards. Same script repairs an existing checkout later,
# without recreating it.
#
# Finishes by opening the new worktree in its own VS Code window; set NO_CODE=1 to
# skip that.
#
# Usage: .local/scripts/create-worktree.sh <branch-name>
#          [--stack-on <parent-branch> | --stack-base <base-branch>]
#   e.g. .local/scripts/create-worktree.sh dev/issue-50
#        .local/scripts/create-worktree.sh dev/issue-51 --stack-on dev/issue-50
#        .local/scripts/create-worktree.sh dev/issue-52 --stack-base mockup/kotlin/v5
#
# Stacking uses the gh-stack extension. --stack-on branches a new branch off
# <parent-branch> and adds it on top of the parent's stack (or starts a stack
# of the two). --stack-base starts a new stack whose base (the branch its
# bottom PR targets, which is not itself part of the stack) is <base-branch>,
# instead of the repo's default branch. Nothing is pushed: run
# `gh stack submit` from the worktree to open the PRs.
#
# To run the servers, from the worktree:
#   .local/scripts/dev.sh              default ports (3000/5173), one at a time
#   .local/scripts/dev.sh --isolated   own hostname + free ports, several at once

set -euo pipefail

# `--show-toplevel` is the *current* working tree, so running this from inside a
# worktree (easy to do — .local/ is symlinked into every one) would
# nest a worktree under a worktree and point every symlink below at the
# intermediate checkout instead of the main one. `--git-common-dir` always
# resolves to the main checkout's .git regardless of where we're standing; the
# `cd`+`pwd` wrapper is required because it returns a path relative to cwd when
# we're already in the main checkout.
REPO_ROOT="$(cd "$(git rev-parse --git-common-dir)/.." && pwd)"
CURRENT_ROOT="$(cd "$(git rev-parse --show-toplevel)" && pwd)"
if [[ "$CURRENT_ROOT" != "$REPO_ROOT" ]]; then
  echo "Error: run this from the main checkout ($REPO_ROOT), not from the worktree at $CURRENT_ROOT." >&2
  exit 1
fi
cd "$REPO_ROOT"

usage() {
  echo "Usage: $0 <branch-name> [--stack-on <parent-branch> | --stack-base <base-branch>]" >&2
  exit 1
}

BRANCH=""
STACK_ON=""
STACK_BASE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --stack-on)
      [[ -n "${2:-}" ]] || usage
      STACK_ON="$2"
      shift 2
      ;;
    --stack-base)
      [[ -n "${2:-}" ]] || usage
      STACK_BASE="$2"
      shift 2
      ;;
    -*) usage ;;
    *)
      [[ -z "$BRANCH" ]] || usage
      BRANCH="$1"
      shift
      ;;
  esac
done
[[ -n "$BRANCH" ]] || usage
[[ -z "$STACK_ON" || -z "$STACK_BASE" ]] || usage

SLUG="${BRANCH//\//-}"
WORKTREE_DIR="$REPO_ROOT/.claude/worktrees/$SLUG"

if [[ -e "$WORKTREE_DIR" ]]; then
  echo "Error: $WORKTREE_DIR already exists." >&2
  exit 1
fi

# --- validate stacking before anything is created --------------------------
STACK_PARENT="${STACK_ON:-$STACK_BASE}"
PARENT_REF=""
STACK_CWD=""
STACK_CMD=()
if [[ -n "$STACK_PARENT" ]]; then
  if ! command -v jq >/dev/null 2>&1 || ! gh extension list 2>/dev/null | grep -q 'github/gh-stack'; then
    echo "Error: stacking needs jq and the gh-stack extension (gh extension install github/gh-stack)." >&2
    exit 1
  fi
  if git show-ref --verify --quiet "refs/heads/$STACK_PARENT"; then
    PARENT_REF="$STACK_PARENT"
  elif [[ -n "$STACK_BASE" ]] && git show-ref --verify --quiet "refs/remotes/origin/$STACK_BASE"; then
    # A stack base need not be checked out locally: the bottom PR targets the
    # remote branch.
    PARENT_REF="origin/$STACK_BASE"
  else
    echo "Error: no branch '$STACK_PARENT' to stack on." >&2
    exit 1
  fi
  EXISTING_REF=""
  if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
    EXISTING_REF="$BRANCH"
  elif git show-ref --verify --quiet "refs/remotes/origin/$BRANCH"; then
    EXISTING_REF="origin/$BRANCH"
  fi
  if [[ -n "$EXISTING_REF" ]] && ! git merge-base --is-ancestor "$PARENT_REF" "$EXISTING_REF"; then
    echo "Error: existing branch '$BRANCH' is not built on '$STACK_PARENT'; rebase it onto '$STACK_PARENT' first." >&2
    exit 1
  fi
fi

if [[ -n "$STACK_BASE" ]]; then
  STACK_CWD="$WORKTREE_DIR"
  STACK_CMD=(gh stack init --base "$STACK_BASE" "$BRANCH")
fi

# gh-stack checks out branches in the directory it runs in, so the stack
# command runs from the parent's own worktree (where it only records the
# already-checked-out new branch) rather than from this main checkout. Run from
# the main checkout, `add` records the wrong base, and fails once there are two
# stacks.
if [[ -n "$STACK_ON" ]]; then
  PARENT_WT="$(git worktree list --porcelain |
    awk -v ref="branch refs/heads/$STACK_ON" '/^worktree /{wt=substr($0, 10)} $0 == ref {print wt}')"
  STACK_CWD="${PARENT_WT:-$REPO_ROOT}"
  STACK_CMD=(gh stack init "$STACK_ON" "$BRANCH")

  if [[ -n "$PARENT_WT" ]] && STACK_JSON="$(cd "$PARENT_WT" && gh stack view --json </dev/null 2>/dev/null)"; then
    STACK_TOP="$(jq -r '.branches[-1].name' <<<"$STACK_JSON")"
    if [[ "$STACK_TOP" != "$STACK_ON" ]]; then
      echo "Error: '$STACK_ON' is not the top of its stack (top is '$STACK_TOP'); stacks are a single chain." >&2
      exit 1
    fi
    STACK_CMD=(gh stack add "$BRANCH")
  fi
fi

mkdir -p "$REPO_ROOT/.claude/worktrees"
git worktree prune

# --- ensure symlinked paths still read as ignored in every worktree -------
# A trailing-slash gitignore pattern (e.g. "node_modules/" in .gitignore) only
# matches a real directory, never a symlink — so without a slash-less entry
# here, the symlinks this script creates would show up as untracked.
GIT_COMMON_DIR="$(git rev-parse --git-common-dir)"
EXCLUDE_FILE="$GIT_COMMON_DIR/info/exclude"
mkdir -p "$(dirname "$EXCLUDE_FILE")"
touch "$EXCLUDE_FILE"
if ! grep -qx "backend/data" "$EXCLUDE_FILE" 2>/dev/null; then
  cat >> "$EXCLUDE_FILE" <<'EOF'

# Worktree tooling (.local/scripts/create-worktree.sh) symlinks these instead
# of copying them; slash-less entries so symlinks match too.
backend/data
.agents/skills
EOF
fi

if ! grep -qx ".agents/skills" "$EXCLUDE_FILE" 2>/dev/null; then
  echo ".agents/skills" >> "$EXCLUDE_FILE"
fi

# Existing ".codex/" entry has the same trailing-slash problem for the symlink.
if ! grep -qx ".codex" "$EXCLUDE_FILE" 2>/dev/null; then
  echo ".codex" >> "$EXCLUDE_FILE"
fi

# Same trailing-slash problem: the existing ".local/" entry matches a real
# directory, so the symlink created below would show up as untracked without a
# slash-less entry as well (verified — it reported "?? .local").
if ! grep -qx ".local" "$EXCLUDE_FILE" 2>/dev/null; then
  echo ".local" >> "$EXCLUDE_FILE"
fi

# --- create the worktree ---------------------------------------------------
git fetch origin --quiet || true

if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
  git worktree add "$WORKTREE_DIR" "$BRANCH"
elif git show-ref --verify --quiet "refs/remotes/origin/$BRANCH"; then
  git worktree add -b "$BRANCH" "$WORKTREE_DIR" "origin/$BRANCH"
else
  git worktree add -b "$BRANCH" "$WORKTREE_DIR" ${PARENT_REF:+"$PARENT_REF"}
fi

# Failure here leaves a usable plain worktree, so warn instead of aborting the
# wiring below. A parent with no worktree that is already stacked lands here.
STACKED=""
if [[ -n "$STACK_CWD" ]]; then
  if (cd "$STACK_CWD" && "${STACK_CMD[@]}" </dev/null); then
    STACKED=1
  else
    echo "Warning: worktree created, but stacking on '$STACK_PARENT' failed." >&2
    echo "  Retry from $STACK_CWD: ${STACK_CMD[*]}" >&2
  fi
fi

# --- symlink backend/data (shared MySQL instance means DB rows referencing
# audio messages must resolve to the same files across every worktree) -----
if [[ -d "$REPO_ROOT/backend/data" ]]; then
  ln -s "$REPO_ROOT/backend/data" "$WORKTREE_DIR/backend/data"
fi

# --- copy gitignored .claude scripts/settings (needed for hooks) ----------
mkdir -p "$WORKTREE_DIR/.claude"
[[ -f "$REPO_ROOT/.claude/settings.local.json" ]] && cp "$REPO_ROOT/.claude/settings.local.json" "$WORKTREE_DIR/.claude/"

# --- symlink agents/skills (read-only config; keeps worktree in sync with
# any later edits in the main checkout instead of going stale). Guarded with
# `! -e` on the destination too: if the target repo tracks a path we'd
# otherwise symlink over, `git worktree add` already created a real file
# there, and `ln -s` would fail (fatal under `set -e`, aborting before the
# VS Code launch below ever runs) ------------------------------------------
[[ -d "$REPO_ROOT/.claude/agents" && ! -e "$WORKTREE_DIR/.claude/agents" ]] && ln -s "$REPO_ROOT/.claude/agents" "$WORKTREE_DIR/.claude/agents"
[[ -d "$REPO_ROOT/.claude/skills" && ! -e "$WORKTREE_DIR/.claude/skills" ]] && ln -s "$REPO_ROOT/.claude/skills" "$WORKTREE_DIR/.claude/skills"

# --- symlink AGENTS.md/CLAUDE.md/CLAUDE.local.md/.npmrc (gitignored, personal; not brought in
# by `git worktree add` since they're untracked, so every worktree needs its
# own link back to stay in sync with the main checkout. REPO_ROOT/CLAUDE.md is
# itself just a symlink to AGENTS.md, so both worktree links point at
# REPO_ROOT/AGENTS.md directly). Same for backend/frontend's own AGENTS.md/
# CLAUDE.md -------------------
[[ -f "$REPO_ROOT/AGENTS.md" && ! -e "$WORKTREE_DIR/AGENTS.md" ]] && ln -s "$REPO_ROOT/AGENTS.md" "$WORKTREE_DIR/AGENTS.md"
[[ -f "$REPO_ROOT/AGENTS.md" && ! -e "$WORKTREE_DIR/CLAUDE.md" ]] && ln -s "$REPO_ROOT/AGENTS.md" "$WORKTREE_DIR/CLAUDE.md"
[[ -f "$REPO_ROOT/backend/AGENTS.md" && ! -e "$WORKTREE_DIR/backend/AGENTS.md" ]] && ln -s "$REPO_ROOT/backend/AGENTS.md" "$WORKTREE_DIR/backend/AGENTS.md"
[[ -f "$REPO_ROOT/backend/AGENTS.md" && ! -e "$WORKTREE_DIR/backend/CLAUDE.md" ]] && ln -s "$REPO_ROOT/backend/AGENTS.md" "$WORKTREE_DIR/backend/CLAUDE.md"
[[ -f "$REPO_ROOT/frontend/AGENTS.md" && ! -e "$WORKTREE_DIR/frontend/AGENTS.md" ]] && ln -s "$REPO_ROOT/frontend/AGENTS.md" "$WORKTREE_DIR/frontend/AGENTS.md"
[[ -f "$REPO_ROOT/frontend/AGENTS.md" && ! -e "$WORKTREE_DIR/frontend/CLAUDE.md" ]] && ln -s "$REPO_ROOT/frontend/AGENTS.md" "$WORKTREE_DIR/frontend/CLAUDE.md"
[[ -f "$REPO_ROOT/CLAUDE.local.md" && ! -e "$WORKTREE_DIR/CLAUDE.local.md" ]] && ln -s "$REPO_ROOT/CLAUDE.local.md" "$WORKTREE_DIR/CLAUDE.local.md"
[[ -f "$REPO_ROOT/.npmrc" && ! -e "$WORKTREE_DIR/.npmrc" ]] && ln -s "$REPO_ROOT/.npmrc" "$WORKTREE_DIR/.npmrc"

# --- symlink local Codex skills (keeps worktree Codex capabilities in sync)
if [[ -d "$REPO_ROOT/.agents/skills" && ! -e "$WORKTREE_DIR/.agents/skills" ]]; then
  mkdir -p "$WORKTREE_DIR/.agents"
  ln -s "$REPO_ROOT/.agents/skills" "$WORKTREE_DIR/.agents/skills"
fi

# --- symlink .codex (gitignored Codex project config; linked so edits in the
# main checkout reach every worktree) ------------------------------------
[[ -d "$REPO_ROOT/.codex" && ! -e "$WORKTREE_DIR/.codex" ]] && ln -s "$REPO_ROOT/.codex" "$WORKTREE_DIR/.codex"

# --- symlink .local (personal working files; linked rather than copied so
# later edits in the main checkout reach every existing worktree) ---------
[[ -d "$REPO_ROOT/.local" && ! -e "$WORKTREE_DIR/.local" ]] && ln -s "$REPO_ROOT/.local" "$WORKTREE_DIR/.local"

# --- symlink .vscode/settings.json so worktree windows inherit the main
# checkout's editor config and stay in sync with later edits there.
#
# The FILE is linked, not the .vscode directory: the ignore rule is
# ".gitignore:28 -> .vscode/settings.json", a file pattern, which matches a
# symlink at that path. A directory symlink is not matched by it and shows up as
# "?? .vscode" (verified). Linking the file also avoids a blanket ".vscode" entry
# in info/exclude, which would hide any launch.json/extensions.json the team may
# track under .vscode/ later (nothing is tracked there today).
if [[ -f "$REPO_ROOT/.vscode/settings.json" && ! -e "$WORKTREE_DIR/.vscode/settings.json" ]]; then
  mkdir -p "$WORKTREE_DIR/.vscode"
  ln -s "$REPO_ROOT/.vscode/settings.json" "$WORKTREE_DIR/.vscode/settings.json"
fi


# --- copy gitignored secrets/env files as-is (same default ports as main) -
[[ -f "$REPO_ROOT/.env" ]] && cp "$REPO_ROOT/.env" "$WORKTREE_DIR/.env"
[[ -f "$REPO_ROOT/backend/.env" ]] && cp "$REPO_ROOT/backend/.env" "$WORKTREE_DIR/backend/.env"

MEDIA_ENV_SRC="$REPO_ROOT/media-processing/.env"
[[ -f "$MEDIA_ENV_SRC" ]] || MEDIA_ENV_SRC="$REPO_ROOT/media-processing/.env.example"
[[ -f "$MEDIA_ENV_SRC" ]] && cp "$MEDIA_ENV_SRC" "$WORKTREE_DIR/media-processing/.env"

[[ -f "$REPO_ROOT/kotlin/.envrc" ]] && cp "$REPO_ROOT/kotlin/.envrc" "$WORKTREE_DIR/kotlin/.envrc"

# NOTE: dependencies are deliberately NOT installed here. setup-checkout.sh is
# run by hand (see the printed steps below) so this script stays fast and never
# spends a minute on npm without being asked. The wiring above is complete, which
# is what lets that step run afterwards: the .npmrc symlink already exists, so
# npm honours its cache=.npm-cache instead of the global cache.

echo ""
echo "Worktree created: $WORKTREE_DIR"
echo "Branch:           $BRANCH"
if [[ -n "$STACKED" && -n "$STACK_BASE" ]]; then
  echo "New stack on:     $STACK_BASE (open the PRs with: gh stack submit)"
elif [[ -n "$STACKED" ]]; then
  echo "Stacked on:       $STACK_ON (open the PRs with: gh stack submit)"
fi
echo "No node_modules yet — run your project's setup script by hand."
echo ""
echo "To close it later, from $REPO_ROOT:"
echo "  .local/scripts/close-worktree.sh $BRANCH"
echo ""

# --- open the worktree in its own VS Code window -----------------------------
# A SEPARATE window per checkout matters here: this worktree lives inside the
# main repo, so a single window covering both would watch and index two full
# copies of the monorepo (plus two node_modules) and get killed. The main
# checkout's .vscode/settings.json excludes .claude/worktrees for that reason;
# rooting a window at the worktree itself keeps each window to one tree.
# `command -v` guard: `code` is absent if the VS Code shell command was never
# installed, and set -e would otherwise abort here after all the real work.
if [[ -z "${NO_CODE:-}" ]] && command -v code >/dev/null 2>&1; then
  code "$WORKTREE_DIR"
else
  if [[ -z "${NO_CODE:-}" ]]; then
    echo "Skipped opening VS Code: no 'code' command on PATH."
    echo "(VS Code > Command Palette > 'Shell Command: Install code command in PATH')"
  fi
fi
echo ""
