#!/usr/bin/env bash
# Rebuild zorxd/zephyr main: upstream main + the PRs and topic branches in integration.txt,
# each merged with --no-ff. git rerere remembers conflict resolutions between rebuilds.
#
#   rebuild.sh status            PR states (merged/closed?), topics that need a refresh
#   rebuild.sh refresh <topic>   move a topic onto current upstream main + its deps
#   rebuild.sh build             reset branch "integration" to upstream main in the worktree, merge all
#   rebuild.sh continue          after resolving a conflict (git add + git commit), go on
#   rebuild.sh twister           build-only check of the integration branch
#   rebuild.sh push              force-push it to fork main, tag it integ/<date>, push the topics
#
# Environment: REPO, WT, UPSTREAM, FORK, BASE, BRANCH, TAG (defaults below);
# NO_FETCH=1 skips the fetch when one was just done.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
LIST=${LIST:-$HERE/integration.txt}
REPO=${REPO:-$HOME/zephyrproject/zephyr}
WT=${WT:-$HOME/zephyrproject/scratch/wt-integ}
TOPIC_WT=${TOPIC_WT:-$HOME/zephyrproject/scratch/wt-topic}
VENV=${VENV:-$HOME/zephyrproject/.venv}
UPSTREAM=${UPSTREAM:-origin}
FORK=${FORK:-fork}
GH_REPO=${GH_REPO:-zephyrproject-rtos/zephyr}
BASE=${BASE:-$UPSTREAM/main}
BRANCH=${BRANCH:-integration}
TAG=${TAG:-integ/$(date +%F)}

die() { echo "error: $*" >&2; exit 1; }
g() { git -C "$REPO" "$@"; }

# "kind name deps..." lines, comments and blank lines removed
entries() { sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$LIST"; }

# Ref for a list entry or a dep: pr:<n> or <n> after "pr" -> refs/pr/<n>, else a branch
ref_of() {
	case $1 in
	pr:*) echo "refs/pr/${1#pr:}" ;;
	*) echo "refs/heads/$1" ;;
	esac
}

fetch() {
	[ -z "${NO_FETCH:-}" ] || return 0
	echo "Fetching $UPSTREAM, $FORK and the PR heads..."
	g fetch -q "$UPSTREAM"
	g fetch -q "$FORK"
	local refspecs=() kind name deps d
	while read -r kind name deps; do
		[ "$kind" = pr ] && refspecs+=("+pull/$name/head:refs/pr/$name")
		for d in $deps; do
			case $d in pr:*) refspecs+=("+pull/${d#pr:}/head:refs/pr/${d#pr:}") ;; esac
		done
	done < <(entries)
	g fetch -q "$UPSTREAM" "${refspecs[@]}"
}

pr_state() { gh pr view "$1" -R "$GH_REPO" --json state --jq .state; }
pr_title() { gh pr view "$1" -R "$GH_REPO" --json title --jq .title; }

# A topic's own commits: its first-parent chain down to upstream, without the dep merges
own_commits() { g rev-list --reverse --first-parent --no-merges "refs/heads/$1" "^$BASE"; }

cmd_status() {
	fetch
	local stale=0 kind name deps d
	while read -r kind name deps; do
		if [ "$kind" = pr ]; then
			local st
			st=$(pr_state "$name")
			case $st in
			OPEN) ;;
			MERGED) echo "PR #$name is MERGED: remove it from integration.txt"; stale=1 ;;
			*) echo "PR #$name is $st, not merged: still included, remove it if abandoned" ;;
			esac
		else
			g rev-parse -q --verify "refs/heads/$name" >/dev/null || { echo "topic $name: no such branch"; stale=1; continue; }
			g merge-base --is-ancestor "$BASE" "refs/heads/$name" || echo "topic $name: not on current $BASE (refresh when convenient)"
			for d in $deps; do
				g merge-base --is-ancestor "$(ref_of "$d")" "refs/heads/$name" ||
					{ echo "topic $name: $d changed, run: rebuild.sh refresh $name"; stale=1; }
			done
		fi
	done < <(entries)
	[ $stale = 0 ] && echo "No merged PRs, all topics up to date with their deps."
	return 0
}

cmd_refresh() {
	local topic=$1 line deps own oldbase newbase
	line=$(entries | awk -v t="$topic" '$1 == "topic" && $2 == t')
	[ -n "$line" ] || die "$topic is not a topic in $LIST"
	deps=$(echo "$line" | awk '{ for (i = 3; i <= NF; i++) print $i }')
	fetch
	own=$(own_commits "$topic")
	[ -n "$own" ] || die "$topic has no commits of its own on top of $BASE"
	oldbase=$(g rev-parse "$(echo "$own" | head -1)^")

	[ -d "$TOPIC_WT" ] || g worktree add -q --detach "$TOPIC_WT" "$BASE"
	cd "$TOPIC_WT"
	git checkout -q --detach -f "$BASE"
	for d in $deps; do
		git merge -q --no-ff --no-edit -m "Merge $d into the $topic base" "$(ref_of "$d")" ||
			die "conflict merging $d under $topic: resolve in $TOPIC_WT, commit, then run: git -C $TOPIC_WT rebase --onto HEAD $oldbase $topic"
	done
	newbase=$(git rev-parse HEAD)
	echo "Moving $(echo "$own" | wc -l) commits of $topic onto $BASE + deps..."
	if ! git rebase -q --onto "$newbase" "$oldbase" "$topic"; then
		echo "Conflict in $TOPIC_WT. Resolve it (rerere may already have), git add, then:"
		echo "  git -C $TOPIC_WT rebase --continue"
		exit 1
	fi
	git checkout -q --detach
	echo "$topic is now $(git rev-parse --short "$topic")"
}

merge_entries() {
	cd "$WT"
	local kind name deps ref msg
	while read -r kind name deps; do
		ref=$(ref_of "$( [ "$kind" = pr ] && echo "pr:$name" || echo "$name")")
		git merge-base --is-ancestor "$ref" HEAD && continue # already in
		if [ "$kind" = pr ]; then
			[ "$(pr_state "$name")" != MERGED ] || { echo "skip PR #$name: merged upstream"; continue; }
			msg="Merge PR #$name: $(pr_title "$name")"
		else
			msg="Merge $name"
		fi
		echo "$msg"
		if ! git merge -q --no-ff --no-edit -m "$msg" "$ref"; then
			if [ -z "$(git diff --name-only --diff-filter=U)" ]; then
				echo "  conflicts resolved by rerere"
				git commit -q --no-edit
			else
				echo "Conflict in $WT:"
				git diff --name-only --diff-filter=U | sed 's/^/  /'
				echo "Resolve, git add, git commit --no-edit, then: rebuild.sh continue"
				exit 1
			fi
		fi
	done < <(entries)
	echo "Done: $(git rev-parse --abbrev-ref HEAD) = $(git rev-parse --short HEAD)," \
		"$(git rev-list --count --no-merges "$BASE"..HEAD) commits on top of $BASE"
}

cmd_build() {
	fetch
	[ -d "$WT" ] || g worktree add -q --detach "$WT" "$BASE"
	cd "$WT"
	git checkout -q -f -B "$BRANCH" "$BASE"
	merge_entries
}

cmd_continue() {
	cd "$WT"
	git rev-parse -q --verify MERGE_HEAD >/dev/null && die "merge still in progress: git add, git commit --no-edit"
	merge_entries
}

cmd_twister() {
	local out=$WT/../twister-integ
	# shellcheck disable=SC1091
	source "$VENV/bin/activate"
	export ZEPHYR_BASE=$WT
	local t=$WT/tests/drivers
	"$WT/scripts/twister" --build-only -j "$(nproc)" -O "$out" --inline-logs \
		-p pic32cx_sg41_cult -p pic32cx_sg61_cult -p pic32cz_ca70_cult -p sam_e70_cult \
		-p sam_e70_xplained/same70q21 -p same54_xpro -p sama5d27_som1_ek1 \
		-T "$WT/samples/hello_world" \
		-T "$t/build_all/ethernet" -T "$t/build_all/i2c" -T "$t/build_all/spi" -T "$t/build_all/can" \
		-T "$t/build_all/flash" -T "$t/build_all/mspi" -T "$t/build_all/gpio" -T "$t/build_all/dac" \
		-T "$t/build_all/adc" -T "$t/build_all/pwm" -T "$t/build_all/entropy" \
		-T "$t/build_all/watchdog" -T "$t/build_all/rtc" \
		-T "$t/spi/spi_loopback" -T "$t/rtc/rtc_api" -T "$t/dma/loop_transfer" -T "$t/flash/common" \
		-T "$t/can/api" -T "$t/i2c/i2c_api" -T "$t/hwinfo/api" -T "$t/uart/uart_basic_api" \
		-T "$t/entropy/api" -T "$t/watchdog/wdt_basic_api" -T "$t/pwm/pwm_api" -T "$t/adc/adc_api" \
		-T "$t/dac/dac_api" -T "$t/gpio/gpio_basic_api" -T "$WT/tests/subsys/usb/device_next" \
		-T "$WT/tests/subsys/dfu/img_util"
}

cmd_push() {
	cd "$WT"
	local branch old kind name deps
	branch=$(git rev-parse --abbrev-ref HEAD)
	[ "$branch" != HEAD ] || die "no integration branch checked out in $WT"
	git fetch -q "$FORK"
	old=$(git rev-parse "$FORK/main")
	echo "fork main: $(git rev-parse --short "$old") -> $(git rev-parse --short HEAD) ($branch)"
	git push --force-with-lease="main:$old" "$FORK" "HEAD:refs/heads/main"
	git tag -f "$TAG" HEAD
	git push -f "$FORK" "refs/tags/$TAG"
	while read -r kind name deps; do
		[ "$kind" = topic ] && git push -q --force-with-lease "$FORK" "refs/heads/$name:refs/heads/$name"
	done < <(entries)
	echo "Pushed main, tag $TAG and the topic branches."
}

case ${1:-} in
status) cmd_status ;;
refresh) [ $# = 2 ] || die "usage: rebuild.sh refresh <topic>"; cmd_refresh "$2" ;;
build) cmd_build ;;
continue) cmd_continue ;;
twister) cmd_twister ;;
push) cmd_push ;;
*) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
