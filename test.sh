#!/bin/sh
# Checks that agent-diff finds every change and leaves the repo state alone.
set -eu
bin="$(cd "$(dirname "$0")" && pwd)/bin/agent-diff"
fail() { echo "FAIL: $*" >&2; exit 1; }

r=$(mktemp -d)
trap 'rm -rf "$r"' EXIT
cd "$r"
git init -q
echo '*.log' >.gitignore
echo a >keep
echo b >gone
git add -A
git -c user.name=t -c user.email=t@t commit -qm init
echo s >staged && git add staged # staged, not committed
echo u >untracked                # untracked before the run

state() { git rev-parse HEAD; git for-each-ref; git stash list; git diff --cached --name-only; }
before=$(state)

[ -z "$("$bin" snapshot)" ] || fail "snapshot printed to stdout"
echo changed >keep
rm gone
echo new >added
echo x >ignored.log
"$bin" done

set -- $(cat .git/agent-diff/review)
got=$(git diff --no-renames --name-status "$1" "$2" | tr '\t\n' ': ')
[ "$got" = "A:added D:gone M:keep " ] || fail "changed files: $got"
[ "$(state)" = "$before" ] || fail "repo state changed"
git status --porcelain | grep -q agent-diff && fail "status shows agent-diff files"

shown=$("$bin" show | grep '^[-+][^-+]' | tr '\n' ' ')
[ "$shown" = "+new -b -a +changed " ] || fail "show: $shown"

rm .git/agent-diff/review
[ -z "$("$bin" show 2>&1)" ] || fail "show without a review printed something"
"$bin" snapshot && "$bin" done
[ ! -e .git/agent-diff/review ] || fail "review written with no changes"

# An edit of the same size, in the same second as the index update. The agent stops later.
echo one >keep && git add keep && "$bin" snapshot && echo two >keep && sleep 1.1 && "$bin" done
[ -s .git/agent-diff/review ] || fail "missed a same-size edit in the same second"

"$bin" snapshot /tmp || fail "non-repo dir should exit 0"

# A parent folder that holds repos: each changed repo gets its own review.
p=$(mktemp -d) # outside $r, which is itself a repo
trap 'rm -rf "$r" "$p"' EXIT
mkdir -p "$p/plain"
for n in one two three; do
  git init -q "$p/$n" && echo a >"$p/$n/f"
done
"$bin" snapshot "$p"
echo b >>"$p/one/f"
echo b >>"$p/two/f"
"$bin" done "$p"
[ -s "$p/one/.git/agent-diff/review" ] || fail "parent: no review in one"
[ -s "$p/two/.git/agent-diff/review" ] || fail "parent: no review in two"
[ ! -e "$p/three/.git/agent-diff/review" ] || fail "parent: review in unchanged repo"
[ ! -e "$p/plain/.git" ] || fail "parent: touched a non-repo folder"
echo PASS
