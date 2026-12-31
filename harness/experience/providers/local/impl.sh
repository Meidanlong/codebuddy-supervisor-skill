# local experience sink，供 harness/h.sh source

x_info() {
  printf 'current=local\n'
  printf 'dir=%s/.hns/experience\n' "$PWD"
  printf 'pattern=%s/.hns/experience/YYYYMMDD-HHMMSS-<slug>.md\n' "$PWD"
}

x_add() {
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

  local slug
  slug="$(printf '%s' "$title" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9-' '-' | sed 's/^-*//; s/-*$//')"
  [ -n "$slug" ] || slug="item"

  local dir="$PWD/.hns/experience"
  mkdir -p "$dir" || return 1
  local path="$dir/$(date +%Y%m%d-%H%M%S)-$slug.md"
  {
    printf '# %s\n\n' "$title"
    printf '## 触发场景\n%s\n\n' "$scene"
    printf '## 判据\n%s\n\n' "$judge"
    printf '## 做法\n%s\n\n' "$how"
    printf '## 反例\n%s\n\n' "$counter"
    printf 'tag: %s\n' "${tag:-无}"
  } >"$path" || return 1
  printf '%s\n' "$path"
}
