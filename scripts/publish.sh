#!/usr/bin/env bash
# 把当前目录推成一个新的 GitHub 仓库，并打出第一个 release。
#
# 用法：
#   GITHUB_TOKEN=ghp_xxx ./scripts/publish.sh
#   GITHUB_TOKEN=ghp_xxx OWNER=myorg REPO=agent2api-openwrt PRIVATE=1 ./scripts/publish.sh
#
# 令牌：环境变量 GITHUB_TOKEN / GH_TOKEN，或 /root/.github-token 文件，
# 或已登录的 `gh auth token`。经典 token 要 repo + workflow 两个 scope
#（仓库里有 .github/workflows，少 workflow 会被 GitHub 拒收）。
# 令牌只出现在这一次的 push 地址里，push 完立刻把 remote 还原成不带令牌的 URL。
#
# 做的事：建仓库 → 首次提交 → 打 tag v$VERSION → push → 建 release。
# dist/ 里有 ipk 就一并上传；没有就只建 release 骨架，等 Actions 出包。
#
# 环境变量：
#   VERSION   版本号，默认 3.6.1（tag 为 v$VERSION）
#   OWNER     仓库属主，默认取令牌对应的登录名；组织填组织名
#   REPO      仓库名，默认 agent2api-openwrt
#   PRIVATE   1 = 私有仓库，默认 0
#   BRANCH    分支名，默认 main

set -euo pipefail

VERSION=${VERSION:-3.6.1}
REPO=${REPO:-agent2api-openwrt}
PRIVATE=${PRIVATE:-0}
BRANCH=${BRANCH:-main}
API=https://api.github.com
UPLOADS=https://uploads.github.com

die() { printf '× %s\n' "$*" >&2; exit 1; }
say() { printf '→ %s\n' "$*"; }

# ── 令牌 ────────────────────────────────────────────────────
token=${GITHUB_TOKEN:-${GH_TOKEN:-}}
if [ -z "$token" ] && [ -f /root/.github-token ]; then
	token=$(tr -d ' \r\n' < /root/.github-token)
fi
if [ -z "$token" ] && command -v gh >/dev/null 2>&1; then
	token=$(gh auth token 2>/dev/null || true)
fi
[ -n "$token" ] || die "缺令牌：export GITHUB_TOKEN=ghp_xxx（repo 权限）后重跑"

api() { # api METHOD PATH [JSON_BODY]
	local method=$1 path=$2 body=${3:-}
	if [ -n "$body" ]; then
		curl -sS -X "$method" \
			-H "Authorization: Bearer $token" \
			-H "Accept: application/vnd.github+json" \
			-H "X-GitHub-Api-Version: 2022-11-28" \
			-d "$body" "$API$path"
	else
		curl -sS -X "$method" \
			-H "Authorization: Bearer $token" \
			-H "Accept: application/vnd.github+json" \
			-H "X-GitHub-Api-Version: 2022-11-28" \
			"$API$path"
	fi
}

# ── 令牌是谁 ────────────────────────────────────────────────
user_json=$(api GET /user)
login=$(printf '%s' "$user_json" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("login",""))' 2>/dev/null || true)
[ -n "$login" ] || die "令牌无效或没有 user 读权限：$(printf '%s' "$user_json" | head -c 200)"
OWNER=${OWNER:-$login}
say "令牌身份：$login；目标仓库：$OWNER/$REPO"

# ── 建仓库（已存在就跳过）────────────────────────────────────
if api GET "/repos/$OWNER/$REPO" | grep -q '"full_name"'; then
	say "仓库已存在，直接推"
else
	payload=$(PRIVATE="$PRIVATE" REPO="$REPO" python3 - <<'PY'
import json, os
print(json.dumps({
    "name": os.environ["REPO"],
    "description": "Agent2API 的 OpenWrt 包：procd + UCI + LuCI，musl 静态，aarch64/x86_64",
    "private": os.environ["PRIVATE"] == "1",
    "has_issues": True,
    "has_wiki": False,
    "auto_init": False,
}, ensure_ascii=False))
PY
)
	if [ "$OWNER" = "$login" ]; then
		resp=$(api POST /user/repos "$payload")
	else
		resp=$(api POST "/orgs/$OWNER/repos" "$payload")
	fi
	printf '%s' "$resp" | grep -q '"full_name"' || die "建仓库失败：$(printf '%s' "$resp" | head -c 300)"
	say "已创建 https://github.com/$OWNER/$REPO"
fi

# ── 首次提交与 tag ──────────────────────────────────────────
cd "$(dirname "$0")/.."
[ -d .git ] || git init -q -b "$BRANCH"
git config user.name >/dev/null 2>&1 || git config user.name "Agent2API OpenWrt"
git config user.email >/dev/null 2>&1 || git config user.email "agent2api@users.noreply.github.com"
git add -A
if ! git diff --cached --quiet 2>/dev/null; then
	git commit -q -m "Agent2API $VERSION for OpenWrt"
	say "已提交 $(git rev-parse --short HEAD)"
else
	say "没有待提交的改动"
fi
git branch -M "$BRANCH" 2>/dev/null || true
if ! git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
	git tag -a "v$VERSION" -m "Agent2API $VERSION for OpenWrt"
	say "已打 tag v$VERSION"
fi

# ── 推 ─────────────────────────────────────────────────────
web_url="https://github.com/$OWNER/$REPO"
auth_url="https://x-access-token:$token@github.com/$OWNER/$REPO.git"
clean_url="$web_url.git"
git remote remove origin 2>/dev/null || true
git remote add origin "$auth_url"
trap 'git remote set-url origin "$clean_url" 2>/dev/null || true' EXIT
say "推送 $BRANCH"
git push -q -u origin "$BRANCH"
# 仓库刚建时 workflow 还没登记完，同一条 push 里带 tag 会漏触发；分两步推。
sleep 5
say "推送 tag"
git push -q origin --tags
say "已推送：$clean_url"

# ── release ────────────────────────────────────────────────
body=$(awk '/^## /{n++} n==1 && !/^## /{print} n>=2{exit}' CHANGELOG.md 2>/dev/null || true)
[ -n "$body" ] || body="Agent2API $VERSION for OpenWrt"

release_payload=$(VERSION="$VERSION" BODY="$body" python3 - <<'PY'
import json, os
print(json.dumps({
    "tag_name": "v" + os.environ["VERSION"],
    "name": "v" + os.environ["VERSION"] + " — Agent2API for OpenWrt",
    "body": os.environ["BODY"],
    "draft": False,
    "prerelease": False,
}, ensure_ascii=False))
PY
)
rel=$(api POST "/repos/$OWNER/$REPO/releases" "$release_payload")
rel_id=$(printf '%s' "$rel" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null || true)
rel_url=$(printf '%s' "$rel" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("html_url",""))' 2>/dev/null || true)

if [ -z "$rel_id" ]; then
	say "自动建 release 没成功（可能 tag 已发过 release），交给 Actions 处理"
else
	say "已建 release：$rel_url"
	shopt -s nullglob
	for f in dist/*.ipk; do
		say "上传 $(basename "$f")"
		curl -sS -X POST \
			-H "Authorization: Bearer $token" \
			-H "Content-Type: application/octet-stream" \
			--data-binary "@$f" \
			"$UPLOADS/repos/$OWNER/$REPO/releases/$rel_id/assets?name=$(basename "$f")" >/dev/null
	done
	shopt -u nullglob
fi

cat <<EOF

✅ 完成
   仓库   $clean_url
   Actions $web_url/actions
   Release ${rel_url:-$web_url/releases/tag/v$VERSION}

   tag 推上去后，Actions 会编 aarch64_cortex-a53 与 x86_64 两个 ipk 并挂到 Release；
   本地 dist/ 有 ipk 的话也已经一起传了。
EOF
