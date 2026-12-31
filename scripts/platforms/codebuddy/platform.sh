# codebuddy 平台默认值，供 harness.sh source
# 默认值只在本文件定义；本机差异写 local/local-settings.conf

PLATFORM=codebuddy
CODEBUDDY_BIN="${CODEBUDDY_BIN:-codebuddy}"
CODEBUDDY_RUN_TEMPLATE="{bin} -p {prompt} --model {model} --port 0 --autocompact auto --dangerously-skip-permissions --output-format text --session-id {session}"
CODEBUDDY_MODEL_PICKER=scripts/platforms/codebuddy/model-picker.sh
CODEBUDDY_MODEL_BLACKLIST=""
CODEBUDDY_MODEL_FALLBACK="${CODEBUDDY_MODEL_FALLBACK-}"
CODEBUDDY_MODEL_LIMIT_TTL="${CODEBUDDY_MODEL_LIMIT_TTL:-1800}"
CODEBUDDY_PROCESS_MATCH=codebuddy
CODEBUDDY_KILL_COMMAND="{bin} kill {session}"
EXPERIENCE_SINK=local-files
