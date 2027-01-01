# 本机平台适配模板（不参与运行，不提交具体实现）
# 使用方法：复制到 local/platforms/<id>/platform.sh，按本机实际探测结果填写。
# 下列 <id>/<ID>/<命令...> 均为占位符，禁止把真实平台命令写进仓库模板。

# 将下面每行的 <id>/<ID> 替换为本机平台 id 及其大写形式后取消注释：
PLATFORM="<id>"
# <ID>_BIN="${<ID>_BIN:-<CLI命令名>}"
# <ID>_RUN_TEMPLATE="<启动命令模板，含 {bin} {model} {prompt} {session}>"
# <ID>_MODEL_PICKER="local/platforms/<id>/model-picker.sh"   # 可选；没有则留空并设置 FALLBACK
# <ID>_MODEL_BLACKLIST=""
# <ID>_MODEL_FALLBACK=""
# 限额 TTL 与记录都是平台目录内文件：model-limit-ttl（一行秒数）、model-limit.tsv
# <ID>_PROCESS_MATCH="<进程匹配串>"
# <ID>_KILL_COMMAND="<终止命令模板，含 {bin} {session}>"
EXPERIENCE_SINK=local-files

# 可选钩子：平台有专属会话落盘规则/压缩说明时实现，harness.sh 自动调用
platform_session_file() {
  local session="$1" project_root="$2"
  printf '<该 session 对应的会话文件绝对路径>\n'
}

platform_compact() {
  printf '<当前平台压缩机制说明>\n'
}
