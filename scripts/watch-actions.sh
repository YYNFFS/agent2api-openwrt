#!/usr/bin/env bash
# 等 GitHub Actions 把 ipk 编完，并把产物拉到 dist/ci/。
#
# 用法：
#   GITHUB_TOKEN=ghp_xxx ./scripts/watch-actions.sh
#   ./scripts/watch-actions.sh --wait 45            # 最多等 45 分钟（默认 40）
#   ./scripts/watch-actions.sh --owner myorg --repo agent2api-openwrt
#
# 令牌依次取：GITHUB_TOKEN / GH_TOKEN / /root/.github-token / `gh auth token`。
# 退出码：0 = 成功拿到产物；1 = 失败；2 = 等超时（进程还在跑）。

set -uo pipefail

OWNER=${OWNER:-}
REPO=${REPO:-}
WAIT_MIN=${WAIT_MIN:-40}
API=https://api.github.com

while [ $# -gt 0 ]; do
	case "$1" in
		--owner) OWNER=$2; shift 2 ;;
		--repo) REPO=$2; shift 2 ;;
		--wait) WAIT_MIN=$2; shift 2 ;;
		-h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) echo "未知参数：$1" >&2; exit 1 ;;
	esac
done

token=${GITHUB_TOKEN:-${GH_TOKEN:-}}
if [ -z "$token" ] && [ -f /root/.github-token ]; then
	token=$(tr -d ' \r\n' < /root/.github-token)
fi
if [ -z "$token" ] && command -v gh >/dev/null 2>&1; then
	token=$(gh auth token 2>/dev/null || true)
fi
[ -n "$token" ] || { echo "× 没有令牌：export GITHUB_TOKEN=... 或写到 /root/.github-token" >&2; exit 1; }

cd "$(dirname "$0")/.."

if [ -z "$OWNER" ] || [ -z "$REPO" ]; then
	url=$(git remote get-url origin 2>/dev/null || true)
	case "$url" in
		*github.com[:/]*)
			slug=${url#*github.com}
			slug=${slug#:}
			slug=${slug#/}
			slug=${slug%.git}
			OWNER=${OWNER:-${slug%%/*}}
			REPO=${REPO:-${slug##*/}}
			;;
	esac
fi
[ -n "$OWNER" ] && [ -n "$REPO" ] || { echo "× 认不出仓库：给 --owner/--repo" >&2; exit 1; }

api() { curl -sS -H "Authorization: Bearer $token" -H "Accept: application/vnd.github+json" "$API$1"; }

jget() { python3 -c "import json,sys;d=json.load(sys.stdin);print(eval(sys.argv[1],{'d':d}))" "$1" 2>/dev/null; }

echo "→ 盯 $OWNER/$REPO 的 workflow（最多等 ${WAIT_MIN} 分钟）"
deadline=$(( $(date +%s) + WAIT_MIN * 60 ))
run_id=''

while :; do
	runs=$(api "/repos/$OWNER/$REPO/actions/runs?per_page=1")
	run_id=$(printf '%s' "$runs" | jget "d['workflow_runs'][0]['id']" || true)
	if [ -z "$run_id" ]; then
		echo "   还没有 run，等 15 秒"
	else
		status=$(printf '%s' "$runs" | jget "d['workflow_runs'][0]['status']" || echo unknown)
		concl=$(printf '%s' "$runs" | jget "d['workflow_runs'][0]['conclusion']" || echo '')
		echo "   run $run_id：$status ${concl:+($concl)}"
		if [ "$status" = "completed" ]; then
			if [ "$concl" != "success" ]; then
				echo "× 这次 run 失败了：https://github.com/$OWNER/$REPO/actions/runs/$run_id" >&2
				exit 1
			fi
			break
		fi
	fi
	if [ "$(date +%s)" -ge "$deadline" ]; then
		echo "… 等超时，run 还在跑：https://github.com/$OWNER/$REPO/actions/runs/${run_id:-}" >&2
		exit 2
	fi
	sleep 20
done

echo "→ 拉产物"
mkdir -p dist/ci
arts=$(api "/repos/$OWNER/$REPO/actions/runs/$run_id/artifacts")
count=$(printf '%s' "$arts" | python3 -c 'import json,sys;print(len(json.load(sys.stdin).get("artifacts",[])))' 2>/dev/null || echo 0)
if [ "$count" = 0 ]; then
	echo "× 这次 run 没有产物" >&2
	exit 1
fi
printf '%s' "$arts" | python3 -c 'import json,sys
for a in json.load(sys.stdin)["artifacts"]:
    print(a["id"], a["name"])' | while read -r aid name; do
	echo "   $name"
	curl -sSL -H "Authorization: Bearer $token" \
		"$API/repos/$OWNER/$REPO/actions/artifacts/$aid/zip" -o "dist/ci/$name.zip"
	unzip -oq "dist/ci/$name.zip" -d "dist/ci/$name" && rm -f "dist/ci/$name.zip"
done
find dist/ci -name '*.ipk' -printf '%p  %s bytes\n' 2>/dev/null || find dist/ci -name '*.ipk'

cat <<EOF

✅ 产物在 dist/ci/，Release 页：
   https://github.com/$OWNER/$REPO/releases/tag/v3.6.1
EOF
