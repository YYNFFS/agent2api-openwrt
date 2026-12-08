#!/bin/sh
# Agent2API 启动包装：把服务的 stdout/stderr 落到日志文件，
# 然后 exec 成真正的 server（pid 不变，procd 照样能管住）。
#
# 服务本身不读 AGENT2API_LOG_FILE（只在 updater 里用），
# 所以重定向放在这里，而不是指望它自己写文件。

LOG="${AGENT2API_LOG_FILE:-/tmp/log/agent2api.log}"
MAX=8388608   # 8 MiB，无轮转，超了就在下次启动时清空

case "$LOG" in
	/tmp/*|/overlay/*|/etc/*|/mnt/*|/root/*) ;;
	*) LOG=/tmp/log/agent2api.log ;;
esac

mkdir -p "$(dirname "$LOG")" 2>/dev/null

if [ -f "$LOG" ]; then
	sz=$(wc -c < "$LOG" 2>/dev/null || echo 0)
	[ "${sz:-0}" -gt $MAX ] && : > "$LOG"
fi

exec /usr/bin/agent2api-server >>"$LOG" 2>&1