# CBS 独立日度复盘规程（豆包定时任务触发，自包含）

> 本规程自包含，CB 每夜执行时只读这一份即可，不指向别处。触发由**豆包定时任务「CBS 日度复盘」每日 01:00（Asia/Shanghai）**执行，规则全文在任务 query；该任务须绑定本机执行设备 MeicBook-2019，否则到点不触发，执行环境变化后需重新确认绑定。
> `{{DATE}}` = 复盘日期（前一日，口径 00:00–23:59 本地时区）。

## 1. 触发与取数
- 入口：`scripts/cbs_nightly.sh [--date {{DATE}}]`，默认昨日（Asia/Shanghai）。
- 取数命令：`bash "<SKILL_ROOT>/scripts/daily_review.sh" --date {{DATE}}`，报告落在 `~/.codebuddy/reviews/review-{{DATE}}.md`。
- **只给报告路径不贴明细**；数据取不到记 `n/a`，**禁止估算或编造**。不删用户文件，不改 `~/.codebuddy/settings.json`。

## 2. 必读项（逐项扫报告）
批次数、总耗时（人话）、token 三列（摄入/缓存命中/计费）、按 session、按 model、异常与反思、预估准确率、token 效率、周对比、昨日优化回访、`## 本机优化` / `## 通用优化` 两节。

## 3. 分类判据与四段式（写死，不得扯皮）
- **本机优化** = 路径 / 账号 / 登录态 / node 版本 / 目录布局相关，**换机即失效**；只在本机改，**不 push**。
- **通用优化** = 纪律 / 脚本 / 模板 / 测试 / 文档口径，**任何机器适用**。
- 每条必须四段式：`问题 → 证据（日志名或数字）→ 改法 → 怎么验`，禁止「建议优化一下」空话；两节各 **≥2 条**，写进 `<!-- MANUAL:LOCAL -->` / `<!-- MANUAL:GENERAL -->` 手写区（重跑 daily_review 不覆盖，空则写待办提示）。

## 4. 落地闭环（通用优化）
通用优化派 CodeBuddy 改：**单卡一个主题**（脚本改造 / 文档口径 / 分支与发布 / 报告补数四选一）、**目标 ≤5 分钟**、**断言 ≤4 条**、`--full` 一轮只跑一次（其余 `--changed`）。建/复用 `hotfix/<YYYYMMDD>` → commit → `git merge --no-ff` 到 master → push master 与 hotfix（远程分支保留不删）。
- **自动 push 三条件（同时满足才可自动推）**：①该项分类为通用 ②`tests/run.sh --changed` 与收尾 `--full` 全绿 ③只推 `git@github.com:Meidanlong/codebuddy-supervisor-skill.git` 的 master。任一不满足**先问用户**。本机优化一律不 push。

## 5. 优化前整体筛查（每次改本技能前必做）
出表 `问题类型（重复/冗余/自相矛盾/被证据推翻的旧方案/过期命令）| 位置 | 证据 | 处置（删/改/留）`，只留最新最准确口径；**有真实证据（现象/报错原文/根因/验证方式）的教训保留正文**，只删错误结论与过期命令、历史错误解释。

## 6. 推送后同步线上目录
同步到 `/Users/meidanlong/Library/Application Support/Doubao/Default/.doubao/agent_mode/workspace/.user_skills/codebuddy-supervisor` 到该提交（fetch + reset --hard origin/master；保留未跟踪 `references/lessons-local.md`，不 push）。

## 7. 回访
前一日每条优化标 **已落地 / 未落地（原因 + 新截止日）** + **指标前后对比**，写进报告「昨日优化回访」节。

## 8. 输出（≤10 行）
日期、批次数、总耗时、计费 token、Top3 异常、本次落地什么、需用户拍板什么。

## 9. 硬约束
不改 `~/.codebuddy/settings.json`；不删用户文件；不编造数字；**至少落地 1 条优化，否则写明原因**。
