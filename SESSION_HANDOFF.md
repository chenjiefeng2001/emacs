# ENCA SESSION HANDOFF — 2026-08-25

> 供下个 session 使用。当前 HEAD = `329b2453ac7`,工作树干净,
> 全部结论有 tag 与原始数据支撑。请先读完本文再动任何代码。

---

## 0. 项目身份(已三次重定位,勿走回头路)

```text
原名:Next-Gen Emacs Core / ENCA runtime 优化   ← 已终结
现名:ENCA Real Completion / Semantic Latency
(2026-08-26 身份补记:T1-T4 收官后,程序实际运作为"证据链完整的
Emacs 交互性能归因平台";ENCA 继续优化目前无证据支撑。)
```

项目性质已从"架构优化"转型为**语义延迟实验平台**。
最高工程政策(ARCHITECTURE.md §26):

> **No architecture change without millisecond-scale user-path
> attribution.**

内部指标(queue depth、MB/s、utilization)永远不构成改动理由。

---

## 1. 测量基线(全部实测,勿凭记忆引用)

| 路径段 | 延迟 | 状态 |
|---|---|---|
| ENCA capture/snapshot/scheduler/wakeup/transport 合计 | **<0.1ms** | FROZEN |
| completion UI(popup 安装+redisplay,tty)| ~0.3–2ms | MEASURED |
| LSP backend(clangd 19.1.0)candidate-ready | **78–92ms** | DOMINANT,不受我们控制 |

三路基准(P0,tag `enca-p0-baseline-closure`):
Vanilla ≡ ENCA-disabled ≡ ENCA-enabled(所有 cell 比值 0.89–1.09,
纯噪声带;disabled 构建与 vanilla 二进制字节同尺寸 2992936)。
→ **ENCA 自身零回归,已排除嫌疑。**

---

## 2. 阶段状态总表

| 阶段 | 结论 | 证据位置 |
|---|---|---|
| P0 三路基准 | 无回归 | REPORT §24 / results/p0_*.csv |
| P1-P3 core | FROZEN | ARCHITECTURE.md §25/§26 |
| EVS-1 vertical slice | CLOSED | tag enca-evs1-vertical-slice |
| EVS-2 incremental capture | **NO-GO**(capture 快 19000×但 E2E 不动)| REPORT §18 |
| EVS-3 wakeup | GO,20ms 地板消除(E1 p50 19.5ms→0.0008ms)| REPORT §19 |
| EVS-4.0-4.2 synthetic slice + storm | GO | REPORT §20 |
| EVS-4.3 real LSP transport | transport 占比 ~0.01% → simd-json/共享内存永久否证 | REPORT §21 |
| EVS-4.4 UI attribution | redisplay ~2ms,分支 B 不触发 → EVS-5 Render Snapshot 关闭 | REPORT §22 |
| EVS-5 backend attribution | D1 context 否证 / D2 无空间 / **D3 cache 提级** | results/evs5_backend_attribution.log |
| EVS-5.2 Stage A+B+C cache | false_hits=0,C8a=0.10µs,C8b=0.40µs | CACHE.md §7-8 |
| EVS-5.2.6 real UI | **HIT keypress→visible p50=0.58ms** / MISS 90.4ms | CACHE.md §8,REPORT §25 |
| **EVS-5.3 real typing (F1)** | retry 100% / growth avoided 34.4% / edit-interleaved 0%(by design)/ false_hits=0 | REPORT §26,results/evs53_real_typing.log |
| **EVS-5.3.1 C13/C8c full** | 四类完整分布落地;hit 全路径 p50=4.6ms(redisplay 地板 ~4.5ms 主导,引擎 <0.15ms);§25 的 0.58ms 口径已修正 | CACHE.md §11,REPORT §27,results/evs531_ui_typing.log |
| **EVS-5.4 real LSP** | 真 clangd 18.1.3 打通 elisp 用户路径;引擎 source 序列与 loopback 逐 op 一致(32/32);GROWTH 精确复现 F1;false_hit=0 | REAL_LSP.md §6,REPORT §28,results/evs54_real_lsp.log |
| **EVS-5.5 edit trace** | 测量仪器落地:EditRelation/H0-H4 分类 + 引擎真值校验;复用上限按行为双峰(打字链 0% vs 无关区编辑 91%);H0m 键碎片发现;Stage-D 决策公式两端仍缺真实数据 | TRACE.md §6,REPORT §29,results/evs55_trace.log |
| **P0-EIPB Phase 1** | 项目主线升级为全编辑器基准;T1 核心域四构建(A/B/C/D)全量落地:ENCA 影响≈噪声带;**GC 强制暂停 max 190–320ms(vanilla 同样存在)= 首个被数据点名的真实交互停顿源** | EIPB.md,MATRIX.md,REPORT §30,results/eipb_t1.log |

---

## 3. 当前架构快照

```text
keypress
  └─ ENCA(<0.1ms:capture→snapshot→scheduler→wakeup)
       └─ Completion Engine
            ├─ Cache HIT(exact / Stage-B grow)<1ms → popup → visible
            └─ MISS → LSP(loopback 注入 90ms 或真 clangd)→ visible
```

关键组件位置:
- `src/enca/completion/cache.{h,c}` — 有界 LRU + prefix 字节存储 +
  `lookup_grow`(Stage-B)+ `on_edit` 保守失效 + lang_hash 绑定
- `src/enca/lsp/*` — session/transport/jsonrpc(手写最小 codec)+
  clangd spawn(exec_argv 支持)+ loopback shuffler + 可配 delay
- `src/enca-evs.c` — elisp 面:`enca-evs-complete PREFIX CURSOR`
  返回 (CANDIDATES ENGINE-MS SOURCE);另有 bump-revision/stats/
  wait-committed 等
- 测试:`test_ctcache.c`(Stage C 全矩阵)、`test_evs5.c`(归因)、
  `test_dstate.c`(adopt/torture)

---

## 4. 冻结清单(重开需新实验指认毫秒级收益)

多线程 UI、redisplay.c 重构、并行 GC、allocator 替换、NUMA、
work stealing、shared-memory LSP、SIMD JSON、Rust 化 core、自定义
GUI renderer、Range Snapshot、tree-sitter、cross-revision reuse
(Stage D,见下)。

硬门禁:**false_hit = 0**,任何阶段不可豁免。

---

## 5. 下一步(按优先级)

### 主线 — P0-EIPB(自 2026-08-25 起,见 bench/eipb/EIPB.md)
全编辑器系统基准,所有后续性能决策的依据。纪律:禁综合分、
百分位强制、A/B/C/D 四构建、tty/GUI 分离、§26 归因门禁不变。
- Phase 1(T1 核心交互)✅(REPORT §30 / MATRIX.md);
- Phase 2+2.1(T2 尾延迟归因)✅(REPORT §31/§32);
- Phase 3.0–3.3(T3 用户路径覆盖)✅ Atlas 冻结 v1(REPORT §33-36);
- Phase 4.1(SOAK-30M)✅ 2026-08-26(REPORT §37 /
  bench/eipb/phase4/report/PHASE4_1.md):G2 RSS 斜率、G3 退出
  挂死(p32 未复现,tty 域清除)、G4 停顿行稳定 全过;G1 尾放大
  A/D/B 过、C 2.15 边际不过→学说 7 判 UNRESOLVABLE(四构建绝对
  尾 p99 收敛于 451–642ms 带,C 只是头部基线最低)。**新发现:
  插入打字中位数 30 分钟 ~4× 增长,全构建含禁用 B 共有 → 饱和
  vs 无界是 SOAK-2H 的核心问题**;
- Phase 4.2(SOAK-2H)✅ 2026-08-26(REPORT §38 /
  bench/eipb/phase4/report/PHASE4_2.md):零 harness 改动,
  C-D-A-B 单 shuffle 连续四块,8.03h 墙钟,4/4 teardown clean,
  p32 挂死累计 8/8 未复现。**核心判决:打字漂移 2h 不饱和**
  (type-c 末段 B ~344 / C ~295 / D ~70 / A ~65 ms;B、C 尾段
  加速,D 唯一准稳态)→ 长会话退化候选成立,禁用 B 最差 →
  ENCA 再度排除。ta/overall D 1.26 过,C/A/B 3.51/3.75/5.88
  FAIL-as-measured UNRESOLVED(绝对尾离开 T4.1 收敛带,位置与
  构建混淆,归学说 3 多会话)。RSS 平(71–96 KB/h)、memlimit
  四构建同步棘轮 +23–24MB → 漂移与内存压力解耦;
- Phase 5(T5)外部 IDE 同 trace 对比(主线最后项);另:
  G1 型尾放大的多会话分辨(学说 3,N≥2 交错会话)是 T4 遗留
  的唯一 UNRESOLVED 项,可与 T5 并行或其后。
- Phase 5(T5)外部 IDE 同 trace 对比(最后做)。
**T1 已点名 GC 停顿(max ~190–320ms,vanilla 同在)= 第一个真实
交互停顿候选;任何针对它的改动仍需 §26 归因流程。**

### 候选 — F2/cross-revision(Stage D)
前置条件已部分兑现:EVS-5.5 轨迹仪器落地(TRACE.md),给出逐行为
复用上限——打字链 0%、参数生长 80%、无关区编辑 91%、混合合成 15.4%,
以及 H0m 键碎片这一低成本替代线索。**仍缺的两端**:真实用户
edit-after-completion 行为占比(决定 P(H1) 的实际权重)与本机真实
项目后端延迟(决定乘数)。决策公式 = P(H1)×backend_latency − 复杂度
成本;任一端补齐前维持关闭。启动顺序不变:先契约修订(CACHE.md §2
扩展,纳入 H0m 键归一化议题),再实现;false_hit=0 绝对门禁不变。

### 候选 2 — C13/C8c 完整版 ✅ 已完成(2026-08-25,EVS-5.3.1)
真实打字四类 × 真实 popup/redisplay 全分布已落地(CACHE.md §11 /
REPORT §27)。关键新事实:hit 类 keypress→visible p50=4.6ms,几乎
全是 tty redisplay 地板(引擎侧 <0.15ms);§25 的 0.58ms 是 buffer
未显示时的口径,引用需带修正说明。Stage-D 决策输入已就绪。

### 候选 3 — 真实 LSP 替换 fake server ✅ 已完成(2026-08-25,EVS-5.4)
WSL `apt install clangd` 即可(Ubuntu 18.1.3,免密 root)。enca-evs-start
已支持字符串 BACKEND 直 spawn 真 server;`enca-evs-lsp-sync` 推文档状态
(version==revision)。关键结论:后端替换对缓存层透明(source 序列逐 op
一致);合成小文档下真 miss 仅 ~5ms,但**真实项目仍以 §21 的 78–92ms 为
准**,后端主导性结论不变。顺带修复两个潜伏缺陷(帧边界丢失 + 缺原型),
详见 REAL_LSP.md §6.1 / REPORT §28.5。

### 明确不做
继续优化 runtime/scheduler/snapshot/transport;为命中率堆缓存
复杂度;任何 §26 禁令清单内项目。

---

## 6. 环境备忘(踩过的坑)

- **构建**:WSL Ubuntu ~/enca-p11(fork,--enable-enca,已打
  wake/completion/cache/lsp OBJ 补丁)。同步脚本:
  `bench/enca/evs23_sync_build.sh`(幂等,逐组守卫)。
- **运行 tty 基准**:`script -qec "./src/emacs -nw -Q -l <file>"`,
  TERM=xterm-256color。echo-area message 会互相覆盖 → 结果必须
  写文件(见各 harness 的 --emit/log 模式)。
- **PowerShell 陷阱**:不要对源码做跨行正则替换(`` `n `` 与
  `\n` 字面量事故各发生一次);多行编辑一律用 Edit 工具。
- **clangd JSON**:didChange 曾缺一个闭括号(c1ddc7d 修复);
  新增 writer 后务必离线 json.loads 校验(check_json.py 模式)。
- **子进程句柄**:probe/harness 必须调用 session_destroy,否则
  clangd 继承句柄导致父管道 EOF 永不到来(假死)。
- **原生套件**:34201 checks / 0 failures;ASan clean;
  TSan(WSL gcc)0 warnings——回归门槛不得低于此。
- **TSan 脚本**:`bench/enca/evs23_tsan.sh`(gcc -std=gnu2x,
  含全部模块)。
- **WSL clangd/valgrind 已装**(apt,root 免密):clangd 18.1.3。
  B2 原生测试臂现会真跑,套件总时长变长属正常。
- **构建树单对象重编**:必须 `make -C src enca-evs.o`;在 ~/enca-p11
  根目录裸 `make src/enca-evs.o` 会走内建规则、缺 include 路径而失败
  (静默 `|| true` 会让人误读产物)。
- **新头文件纪律**:enca-evs.c 曾因缺 memory.h/jsonrpc.h 触发隐式
  int 声明(-Wimplicit-function-declaration 只警告不报错,-O2 下碰巧
  无害)。新增对 enca 内存/JSON API 的调用前先补显式 include,并
  `grep 'implicit declaration' build.log` 应为 0。

---

## 7. 关键文档索引

```text
bench/enca/evs2/EVS2.md              契约+closure(§10-§12)
bench/enca/evs4/COMPLETION.md        completion 契约+outcome
bench/enca/evs4/EVS43.md             LSP transport 归因契约+结果
bench/enca/evs4/UI_ATTRIBUTION.md    T0-T12 + R 阶梯契约
bench/enca/evs5/EVS5.md              5.0 契约(C1-C10 矩阵)+归因 outcome
bench/enca/evs5/CACHE.md             缓存契约 §1-7 + outcome §8-10
src/enca/snapshot/EVS2-DECISION.md   存储决策(含 NO-GO 附录)
src/enca/ARCHITECTURE.md             §25 状态冻结 / §26 Performance Freeze
bench/REPORT.md                      §14-§26 全部 closure 叙事
```

原始数据:`bench/results/*.csv/*.log`。

---

## 8. 一句话给下一个 session

> 所有内部路径都已证明无罪并被冻结;唯一真实的杠杆是把
> edit-interleaved 的 0% 复用率提上去且永不返回错误候选——
> 在拿到真实用户场景占比数据之前,克制就是最好的工程。
>
> (2026-08-25 补:EVS-5.3.1 已给出全分布;hit 类可见延迟已触到
> tty 绘画地板,缓存与引擎侧再无毫秒可榨。Stage-D 仍按 §5 候选 1
> 的前置条件保持关闭。)
>
> (2026-08-25 再补:EVS-5.4 用真 clangd 走通全路径并证明缓存语义
> 对后端替换完全透明;真实项目后端主导性不变。下一优先级仍是
> §5 候选 1 的前置条件——拿到真实用户 edit-after-completion 占比
> 数据之前,不做 Stage-D。)
>
> (2026-08-25 三补:EVS-5.5 把"等数据"变成了"有仪器地等"。复用
> 上限按行为双峰:无关区编辑 91% / 打字链 0%;另发现 H0m 键碎片
> 这一可能更便宜的替代方向。Stage-D 的 Go/No-Go 现在是一个乘法
> 公式,只差真实用户分布与本机真实项目延迟两个实测输入。)
>
> (2026-08-25 四补:主线升级为 P0-EIPB 全编辑器基准。Phase 1 已
> 用四构建数据证明 ENCA 在核心交互域≈零影响,并点名了第一个真正
> 的交互停顿源——GC 强制暂停 max ~190–320ms,vanilla 同样存在。
> 下一个 session 从 EIPB Phase 2(font-lock 链/文件 I/O/多窗口)
> 开始,别回头做 runtime。)
>
> (2026-08-26 五补:Phase 2/2.1/3.0–3.3 已收官,Atlas 冻结 v1;
> Phase 4.1 SOAK-30M 四构建落地——G1 尾放大 C 2.15 边际不过但
> 绝对尾收敛、按学说 7 判 UNRESOLVABLE;真正的新信号是**全构建
> 共有的打字中位数 ~4× 漂移**(含禁用 B),饱和 vs 无界交给
> SOAK-2H(`EIPB_SOAK_SECS=7200`,~8.5h,建议过夜)。p32 退出挂死
> 在 tty soak 下未复现。工具教训:pid 别用 %.4f 发射;TA 判读以
> 绝对 head/tail 带为准。别回头做 runtime,也别在 2H 之前谈归因。)
>
> (2026-08-26 六补:SOAK-2H 收官,Phase 4 全部完成。核心判决:
> 打字漂移 2h 不饱和——B ~344/C ~295/D ~70/A ~65 ms,B、C 尾段
> 还在加速,唯一准稳态是 full-ENCA D;禁用 B 最差 ⇒ ENCA 再度
> 排除,长会话退化候选成立但与内存压力解耦(RSS 平、memlimit
> 四构建同步棘轮)。注意:T4.1 的"绝对尾收敛带"论证在 2H 失效,
> C/A/B 的 ta FAIL 记 UNRESOLVED 而非 UNRESOLVABLE——单会话 +
> 位置混淆(C 头位最差),多会话分辨是学说 3 议题。下个 session
> 主线只剩 Phase 5(外部 IDE 同 trace 对比);动手前重读 §0–§2
> 与 PHASE4_2.md §6 读数纪律。)
>
> (2026-08-26 七补:评审定调两条纪律——①D 的准稳态**不记 ENCA
> 功**(已写入 PHASE4_2 §6 增补);②B/C 长跑退化是悬案,随
> Phase 5 做 Rider R 最小归因,任何阶段不得回头改 ENCA。
> Phase 5 契约已冻结(bench/eipb/phase5/PHASE5.md):P5-0 探针
> 先行(外部 IDE 能发射分段轨迹才入组,否则 OUT-OF-SCOPE);
> P5-1 六行同轨迹矩阵(keypress→request→backend→result→visible,
> W6 = t0 vs t+2h 会话龄对,直连 Rider R);P5-2 只比可解释路径
> (OBSERVED-NOT-COMPARABLE 是一等结果)。)
>
> (2026-08-26 八补:Rider R1 收官——判定 **②**:GC/内存字段充分、
> 但与 B/C 漂移无一致同步(B 两次 soak 漂移同向而 GC 率符号相反:
> t41 gcs/op 比 1.29 / t42 0.23;memlimit 棘轮四构建共有且增量
> 与延迟跳变零耦合;gcpause 无趋势;漂移仅 typing 类有 ⇒ 非全局
> 内存压力画像)。正式缺字段:gc-cons-threshold 从未发射(唯一
> 能救阈值增长故事的字段不可回读)、逐窗 p95。R2 跳过(前提
> 不存在);R3 门控=先书面选定二分变量才许动台架(当前没有变量
> 经得起推敲,D 的稳态已削弱"fork base"故事);R4 免费搭 P5-1
> W6。主线现在做 P5-0 探针;若 W6 显示外部 IDE 同形漂移 → fork
> 追查关闭、rider 以"unexplained-but-scoped"收官。判定书:
> bench/eipb/phase5/report/RIDER_R1.md。)
>
> (2026-12-07 九补:漂移归因轮收官。H1 未决(空闲老化不产生现象,
> 漂移需要累积工作);H2 以"效应真实但小 30 倍"关闭;H3 **SUPPORTED**
> (pair 1R2:封存 control + 替换 treatment;undo 全程 0/NIL 而 control
> 2369→26412,typing growth 19.02x→8.89x 低 53%,w40 112.4→75.7ms
> 低 33%,两条腿均过冻结 25%;pair VALID,混杂全在带内,load1 标记
> 但 control 更高且按 3.2 非门控)。结论:累积 undo-list 状态是 T4
> 连续负载下打字漂移的重要贡献者;treatment 销毁 undo 历史,是归因
> 操作绝不是配置。H4 不自动跟进;R3 保持门控。报告
> bench/eipb/phase5/report/H3_RESULTS.md。
> 教训:WSL 机器会在无客户端时关机,两次杀死 treatment(win08/
> win11);setsid 不足以保命,**附加 wsl 会话**持有前台任务才跑完 2h。
> 剩余可选台架项均需新授权:H5 受控重复 2h、H3 第二构建 4h、
> P5-1 W6 8-9h。)
