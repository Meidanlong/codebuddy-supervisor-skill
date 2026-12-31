#!/usr/bin/env bash
# experience sink 覆写示例（不参与运行）
# 复制到 scripts/experience-sinks/<id>/experience-sink.sh 并在 local/local-settings.conf
# 设置 EXPERIENCE_SINK=<id> 后生效；实现 sink_info / sink_add 两个函数即可。

sink_info() {
  printf 'current=<id>\n'
  printf 'dir=<绝对路径>\n'
  printf 'pattern=<文件命名模式>\n'
}

sink_add() {
  local title="" scene="" judge="" how="" counter="" tag=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --title)   title="${2:-}"; shift 2 ;;
      --scene)   scene="${2:-}"; shift 2 ;;
      --judge)   judge="${2:-}"; shift 2 ;;
      --how)     how="${2:-}"; shift 2 ;;
      --counter) counter="${2:-}"; shift 2 ;;
      --tag)     tag="${2:-}"; shift 2 ;;
      *) printf '未知参数: %s\n' "$1" >&2; return 1 ;;
    esac
  done
  local missing=""
  [ -n "$title" ]   || missing="$missing --title"
  [ -n "$scene" ]   || missing="$missing --scene"
  [ -n "$judge" ]   || missing="$missing --judge"
  [ -n "$how" ]     || missing="$missing --how"
  [ -n "$counter" ] || missing="$missing --counter"
  if [ -n "$missing" ]; then
    printf 'experience add 缺少必填参数:%s\n' "$missing" >&2
    return 1
  fi
  # 在此处写入 <绝对路径>，成功打印写入路径并退出 0；ROOT 为仓库根，不拼 $PWD
  printf '<写入的绝对路径>\n'
}
