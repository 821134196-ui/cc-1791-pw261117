# 两路有符号采样饱和累加模块（Transactional Two-Channel Saturating Accumulator）

单入口、两路通道、批次级**提交 / 取消**语义的 16 位有符号逐笔饱和累加器。
共享一条 valid/ready 命令流，两路数据可任意交错到达；每路维护独立的开放批次累加值与
"本批是否触及饱和"粘滞标志。提交时输出 `{通道号, 累加值, 饱和标志}`；取消时恢复该路
上一次提交值且不产生结果，另一路不受影响、继续计算。输出反压时已给出的结果保持不变，
结果缓冲恰好 2 条；输出不堵塞时入口每拍可接收一笔命令。RTL 为 Verilog-2001 可综合
子集，Yosys 综合结果**无锁存器、无乘法器**。

---

## 1. 需求与实现对照

| 需求（原文要点） | 实现位置 | 验证证据 |
|---|---|---|
| 两路有符号采样共用一个入口，同批数据交错到达 | 单一 `s_valid/s_ready/s_ch/s_data/s_cmd` 命令流，`s_ch` 选通道；两路状态数组独立 | 定向脚本 18 条命令交错编排；压力测试随机交错两通道 |
| 每路按自己的顺序做 16 位有符号逐笔饱和累加 | `rtl/sat_add16.v` + 每通道 `acc[0:1]` | 加法器单元：**1,048,576** 个边界枚举向量 + **400,000** 随机向量，0 错误；每个采样在 TB 中与 32 位整数黄金模型逐拍比对 |
| 由该路结束命令决定提交或取消 | `s_cmd=2'b01 COMMIT` / `2'b10 CANCEL`，同一状态机 `case` 处理 | 定向 5 次提交 + 1 次取消；压力测试含大量随机 commit/cancel |
| 取消后恢复该路上一次提交的值，另一条通道继续计算 | CANCEL 分支 `acc[ch] <= committed[ch]`、清 `sat_seen`；两通道寄存器完全独立 | 波形标记 4（cyc16）：ch0 取消后 `acc0=300`，ch1 仍为 `120` 并随后连续提交 |
| 成功提交输出通道号、累加值、本批是否曾触及饱和 | 输出口 `m_ch / m_acc / m_sat`；payload 在提交沿前采样 `acc/sat_seen` | 5 个定向结果与黄金队列逐一 `MATCH`；随机压力共校验 6,764 个输出，0 错误 |
| 输出堵塞时已给出的结果保持不变 | 输出头寄存器 `q0` 直接驱动 `m_*`；堵塞期间 `q0` 不更新 | TB 相邻周期稳定性检查器；波形 cyc20–49（205–495 ns）`m_acc=150` 恒定 |
| 没有输出堵塞时入口每拍可接一笔 | SAMPLE/CANCEL 的 `s_ready` 恒为 1（复位外）；COMMIT 在 `pop` 或有空槽时 ready | TB 吞吐检查：相邻 SAMPLE 接受时刻间隔恰为 10 ns（一个周期）；定向 cyc9–12 连续 4 笔采样 |
| 结果缓冲最多两条 | 仅 `q0`（输出头）+ `q1`（后备槽）两级寄存器，无第三级 | 结构固定；波形占用编码 `{q0_v,q1_v}` 最大为 `3`（即两槽全满） |
| 波形验证四个指定场景 + 恢复后无重复结果 | `tb/tb_two_ch_sat_acc.v` 定向场景 + `scripts/render_wave.py` 生成 SVG/Markdown | `waves/waveform.svg`（10 个叙述标记）、`waves/waveform_report.md`（场景覆盖表 + 58 周期解码表）、`waves/directed.vcd`；结束断言输出数 == 提交数 == 5 |
| 综合无锁存器和乘法器 | 全部时序逻辑在单个 `posedge clk` always 块；饱和只用 16 位加法 + 溢出判定 + MUX 钳位 | `scripts/synth_check.sh`：Yosys 0.23 网表仅含 104 个 `$_SDFF*` 与门/MUX；`$mul/$macc/$_MUL`、`$dlatch/$_DLATCH`  grep 均为空 |

---

## 2. 目录结构

```
/workspace
├── rtl/
│   ├── sat_add16.v            # 16 位有符号饱和加法器（溢出检测 + 钳位，无乘法器）
│   └── two_ch_sat_acc.v      # 顶层：共享命令入口 + 两通道事务状态 + 2 条结果 FIFO
├── tb/
│   ├── tb_two_ch_sat_acc.v    # 定向四场景自检 TB + 随机交错压力 TB（约 750 行）
│   └── tb_sat_add16.v         # sat_add16 全边界枚举 + 40 万随机向量单元测试
├── scripts/
│   ├── run_sim.sh             # 一键流程：编译 → 定向 → 单元 → 5 种子压力 → 渲染波形
│   ├── synth_check.sh         # Yosys 综合 + 网表/统计表格的无锁存、无乘法器断言
│   └── render_wave.py         # 纯 Python 标准库 VCD 解析 → SVG 时序图 + Markdown 报告
├── waves/                     # 生成物（已随交付提供，脚本可重新生成）
│   ├── waveform.svg           # 1699×860 带相位带/周期号/10 个标记的时序图（浏览器打开）
│   ├── waveform_report.md      # 四场景覆盖表、标记表、cyc0–57 逐周期解码表
│   ├── directed.vcd           # 定向场景原始 VCD（GTKWave / Surfer 可打开）
│   ├── directed_sim.log       # 定向仿真完整日志（含每个 ACC/OUT/CHECKPOINT）
│   ├── sat_add_unit.log       # 加法器单元测试日志
│   ├── stress_1/2/42/777/2026.log  # 五个随机种子各 3000 命令
│   ├── stress_big.log          # 扩展压力：12000 命令 / 3010 结果
│   └── synth.log               # Yosys 综合日志与单元统计表
└── build/                     # 编译产物（*.out）与综合网表 synth_netlist.v
```

---

## 3. 接口与协议

### 3.1 端口表（`rtl/two_ch_sat_acc.v`）

| 端口 | 方向 | 位宽 | 说明 |
|---|---|---:|---|
| `clk` | input | 1 | 时钟，上升沿触发全部寄存器 |
| `rst` | input | 1 | **同步高有效**复位；复位期间 `s_ready=0`，所有状态/缓冲清零 |
| `s_valid` | input | 1 | 输入命令有效（valid/ready 握手） |
| `s_ready` | output | 1 | 入口可接收；`fire = s_valid & s_ready` |
| `s_ch` | input | 1 | 通道号：`1'b0` = 通道 0，`1'b1` = 通道 1 |
| `s_data` | input | 16 | 采样数据，二进制补码有符号数 `[-32768, +32767]`（仅 SAMPLE 使用） |
| `s_cmd` | input | 2 | 命令编码，见下 |
| `m_valid` | output | 1 | 结果有效（等于输出头槽 `q0_v`） |
| `m_ready` | input | 1 | 下游可接收；`pop = m_valid & m_ready` |
| `m_ch` | output | 1 | 结果所属通道号（=`q0_ch`） |
| `m_acc` | output | 16 | 该批提交的饱和累加值（有符号）（=`q0_acc`） |
| `m_sat` | output | 1 | 本批执行期间**曾**触及正/负饱和轨（粘滞标志）（=`q0_sat`） |

### 3.2 命令编码

| `s_cmd` | 宏 | 行为 |
|---:|---|---|
| `2'b00` | `CMD_SAMPLE` | 把 `s_data` 以 16 位有符号饱和加法累加到 `s_ch` 的开放批次；若本次加法溢出（触及任一轨），置位该通道 `sat_seen` |
| `2'b01` | `CMD_COMMIT` | 成功结束 `s_ch` 的当前批次：`committed[ch] ← acc[ch]`，把结果 `{ch, acc[ch], sat_seen[ch]}` 推入 2 条结果缓冲，并清除该通道 `sat_seen` |
| `2'b10` | `CMD_CANCEL` | 取消 `s_ch` 的当前批次：`acc[ch] ← committed[ch]`（恢复上一次提交值；复位后首次取消恢复为 0），清除 `sat_seen`；**不产生输出** |
| `2'b11` | — | 未使用编码：入口按非 COMMIT 处理（ready=1），状态机 `default` 保持状态，等价空操作 |

握手规则遵循标准 valid/ready：命令在 `s_valid && s_ready` 的上升沿被接收；未握手时主方应保持命令与载荷稳定（TB 的负沿驱动即按此实现，反压期间同一 COMMIT 保持数十拍）。

### 3.3 每通道事务状态

每个通道独立维护三组寄存器（共 `2 × (16+16+1) = 66` 个状态位）：

- `acc[ch]`：**当前开放批次**的实时累加值。上电/复位为 0；SAMPLE 在其上逐笔累加；CANCEL 回滚到 `committed[ch]`；COMMIT 后 `acc` 与新的 `committed` 相等，下一批自然从该值继续。
- `committed[ch]`：该通道**上一次成功提交**的值，复位为 0；只有 COMMIT 会改写。
- `sat_seen[ch]`：本批粘滞饱和标志，任何一次 SAMPLE 的溢出都会置 1，COMMIT（结果已携带该值入队）或 CANCEL 后清 0。

两条通道的状态互不共享、互不阻塞：对 ch0 的饱和/取消不会改动 ch1 的 `acc/committed/sat_seen`；输出缓冲满时被反压的只是 COMMIT 命令，**SAMPLE/CANCEL 仍每拍可接收**，因此在输出堵塞期间另一路（乃至同一被堵塞通道之外的命令流）仍可继续计算。

---

## 4. 结果缓冲、反压与稳定性

- 缓冲只有**两个存储槽**：`q0` 是输出头寄存器，其内容直接连续驱动 `m_valid/m_ch/m_acc/m_sat`；`q1` 是后备槽。不存在额外的输出级或隐藏 FIFO。
- 提交空间判定：

  ```verilog
  wire pop         = m_valid & m_ready;
  wire commit_room = pop || !(q0_v && q1_v);
  assign s_ready   = rst ? 1'b0 :
                     (s_cmd == CMD_COMMIT) ? commit_room : 1'b1;
  ```

  即：两个槽全满且本拍没有弹出时，COMMIT 的 `s_ready=0`，反压沿共享入口传播；若本拍恰好发生输出握手（`pop=1`），则即使两槽原先全满也判定有空间——同拍"弹出头 + 轮转 + 压入新结果"，占用始终 ≤ 2。
- 缓冲更新覆盖全部四种情形：`push&pop` 且 q1 有效（q1→q0、新结果→q1，占用保持 2）、`push&pop` 且仅 q0（新结果→q0）、仅 push（空→q0 或 q0 满→q1）、仅 pop（q1 升 q0 或清空 q0）。
- **堵塞稳定性**：当 `m_valid=1 && m_ready=0` 时 `pop=0`；此时若两槽满则 `push` 也不可能成立（`s_ready=0`），若 q1 空则新提交只写入 q1。因此 `q0` 及其驱动的 `m_*` 在整个堵塞窗口内保持不变。TB 用历史寄存器逐拍断言该性质。
- **吞吐**：输出持续可接收时，`pop` 每拍为 1，所有命令（含 COMMIT）均为每拍一笔；TB 专门检查相邻两笔 SAMPLE 的接受时间差恒为 10 ns（100 MHz 周期）。

---

## 5. 饱和加法与综合友好性

`rtl/sat_add16.v` 只使用一个 16 位加法器和标准补码溢出判定：

```verilog
wire [15:0] sum = a + b;                                  // 回绕的 16 位和
wire pos_ov = (~a[15]) & (~b[15]) & ( sum[15]);           // 两正数相加得负 → 正溢出
wire neg_ov = ( a[15]) & ( b[15]) & (~sum[15]);           // 两负数相加得正 → 负溢出
assign sat  = pos_ov | neg_ov;
assign y    = pos_ov ? 16'h7FFF :                        // 钳到 +32767
              neg_ov ? 16'h8000 :                        // 钳到 -32768
                       sum;
```

- 不需要宽位比较器、不需要乘法器；`a+b` 综合为普通进位链（网表中对应 24 个 `$_XOR_` 及 AND/OR 门），钳位由 `$_MUX_` 完成。
- 全部状态位于唯一一个 `always @(posedge clk)` 块，复位为同步复位，不存在任何锁存器推断路径；组合输出均为 `assign`。
- 代码使用 Verilog-2001 语法，Icarus Verilog 11 以 `-g2005 -Wall` 编译**零 warning、零 error**。

---

## 6. 波形验证：定向四场景时间线

测试台 `tb/tb_two_ch_sat_acc.v` 的 `build_directed` 编排 18 条命令（时钟 10 ns，上升沿位于 t = 5 + 10k ns），完整覆盖题目要求的四个场景。关键周期（与 `waves/waveform_report.md` 的 58 行解码表、`waves/directed_sim.log` 完全对应）：

| 周期 / 时间 | 脚本命令 | RTL 行为与检查点 |
|---|---|---|
| cyc9–12 / 95–125 ns | SMP ch0 +100；SMP ch1 +50；SMP ch0 +200；SMP ch1 +70 | 两路**同时存在未提交批次**：`acc0=300`、`acc1=120`，`committed=(0,0)` → `CHECKPOINT [P1] PASS @126ns` |
| cyc13 / 135 ns | COMMIT ch0 | R_A `{ch0,300,sat=0}` 入 q0 |
| cyc14 / 145 ns | （同拍）SMP ch0 +32767；输出握手 | **OUT#1 R_A MATCH**（t=145 ns）；ch0 `300+32767` 正溢出 → 钳 `32767`，`sat_seen0=1` |
| cyc15 / 155 ns | SMP ch0 +1000 | `32767+1000` 仍钳在 +32767，粘滞标志保持 → `CHECKPOINT [P2] @156ns: ch0 touched +32767 rail` |
| cyc16 / 165 ns | CANCEL ch0 | `acc0 ← committed0 = 300`、`sat_seen0←0` → `CHECKPOINT [P2] @166ns: ch0 cancel restored … ch1 still open acc1=120`（**一侧先饱和再取消，另一侧不受影响**） |
| cyc17–19 / 175–195 ns | SMP ch1 +10；SMP ch1 +20；COMMIT ch1 | ch1：120→130→150；R_B `{1,150,0}` 入队 |
| cyc20 / 205 ns | TB 拉低 `m_ready`（持续 30 拍）；SMP ch1 −5 | `[P3] OUTPUT STALL: R_B ch=1 acc=150 held`；ch1 继续算到 145——**堵塞期间计算不停止** |
| cyc21 / 215 ns | COMMIT ch1 | R_C `{1,145,0}` 入 q1，缓冲占用 2 条 |
| cyc22 / 225 ns | SMP ch1 +32767 | `145+32767` 正溢出 → `acc1=32767, sat_seen1=1`；缓冲满、输出堵，采样照样被接收 |
| cyc23–49 / 235–495 ns | COMMIT ch1（R_D `{1,32767,1}`）保持有效 | `[P3] INPUT BACKPRESSURE`：两槽满且 `m_ready=0` → `s_ready=0, fire=0`，命令被保持 27 拍；`m_acc` 全程稳定在 **150**（稳定性检查器无报错） |
| cyc50 / 505 ns | `m_ready` 恢复；被保持的 COMMIT 同拍接收 | **OUT#2 R_B MATCH**；同拍轮转：R_C→q0、R_D→q1，占用仍为 2 |
| cyc51 / 515 ns | SMP ch1 −32768；输出握手 | **OUT#3 R_C `{1,145,0}` MATCH**；`32767−32768 = −1`（不触饱和） |
| cyc52 / 525 ns | SMP ch1 −32768；输出握手 | **OUT#4 R_D `{1,32767,sat=1}` MATCH**；`−1−32768` 负溢出 → 钳 `−32768`，`sat_seen1=1` |
| cyc53 / 535 ns | COMMIT ch1 | R_E `{1,−32768,sat=1}` 入空缓冲 |
| cyc54 / 545 ns | 输出握手 | **OUT#5 R_E `{1,−32768,sat=1}` MATCH**。随后断言：`out_count=5 == e_tail=5 == 提交数`，无重复、无乱序、无丢失 |

五个期望结果（TB 独立 32 位整数黄金模型生成，监视器在每个输出握手逐字段比对）：

| 结果 | 弹出时间 | `m_ch` | `m_acc`（十进制） | `m_sat` | 对应批次的逐笔序列 |
|---|---:|---:|---:|---:|---|
| R_A | 145 ns | 0 | **300** | 0 | ch0：100 + 200（其后饱和批次被取消，不输出） |
| R_B | 505 ns | 1 | **150** | 0 | ch1：50 + 70 + 10 + 20 |
| R_C | 515 ns | 1 | **145** | 0 | ch1：提交基准 150 后 −5 |
| R_D | 525 ns | 1 | **32767** | **1** | ch1：基准 145 后 +32767，触及正轨 |
| R_E | 545 ns | 1 | **−32768** | **1** | ch1：基准 32767 后 −32768→−1，再 −32768 触及负轨 |

> 说明：`waves/waveform_report.md` 周期表中的 `occ` 列是 2 位拼接值 `{q0_v,q1_v}`：`0`=空、`2`=`10`=仅 q0 有效（1 条）、`3`=`11`=两槽全满（2 条），并非条目数 3。cyc0 的 `m_ch=x` 出现在复位/首拍之前，属仿真初值，不影响任何检查。

### 波形产物怎么看

- **`waves/waveform.svg`**：可直接用浏览器打开的时序图（无 GTKWave 也能看）。包含 clk/rst/相位带（P1 双路开放 → P2 ch0 饱和取消 → P3 ch1 提交与堵塞 → P4 恢复排空）、全部接口与内部探针行、周期编号、以及 10 个琥珀色编号标记和底部图例；蓝=输入握手、绿=输出握手、红=饱和标志。
- **`waves/waveform_report.md`**：四场景覆盖证据表、10 个标记的周期/时间/事件表、cyc0–57 共 18 列逐周期解码表（握手信号采样于沿前 200 ps，内部状态采样于沿后 2 ns，即 NBA 之后）。
- **`waves/directed.vcd`**：原始 VCD（timescale 1 ps），可用 `gtkwave waves/directed.vcd` 或 [Surfer](https://surfer-project.org/) 打开查看完整信号层次（含 `dut.acc[0/1]`、`dut.committed[0/1]`、`dut.sat_seen`、`dut.q0_*`、`dut.q1_*`、`dut.next_acc`）。
- 波形由 `scripts/render_wave.py` 从 VCD + `directed_sim.log` 的叙述标记重新生成，**仅用 Python 标准库**（可用 `python3 -I` 隔离运行）。

---

## 7. 自检方法与其余验证证据

测试台不是只看波形，而是三层自动断言：

1. **饱和原语单元测试**（`tb/tb_sat_add16.v`）：Stage A 对 `a=0..65535` 与 16 个边界 `b`（0、±1、±2、127/128、16384、32766/32767、−32768/−32767/−32766、−16384、−128/−129 等）组成 **1,048,576** 个向量；Stage B 再加 **400,000** 个 `$random` 配对；全部与 32 位整数钳位参考 `sat_clamp`（范围 `[-32768, 32767]`）比对 → `TEST_RESULT PASS tb_sat_add16 … errors=0`。
2. **定向场景层次化比对**：每个 SAMPLE 被接收时，TB 立即比对组合输出 `dut.next_acc` 与 `dut.add_sat` 对黄金模型；`#1` 后再比对 NBA 后的 `dut.acc[]`、`dut.sat_seen[]`；P1/P2 检查点断言两路未提交/恢复状态；输出监视器维护期望结果队列，逐握手比对 `{ch,acc,sat}` 并做堵塞稳定性与 10 ns 吞吐检查；末尾计数断言 + 看门狗超时（2 ms 仿真时间）。
3. **随机交错压力**（同一 TB 的 `+STRESS` 模式）：随机生成两通道交错的 SAMPLE/COMMIT/CANCEL（数据含全范围随机值与边界值），输出侧用随机 stall burst（`stall_left` 与 `($random & 3)`）制造长期反压，脚本/期望数组容量 16384 条。本次一键流程的 5 个种子（`1 2 42 777 2026`，各 `+N=3000`）结果：

   | 种子 | 命令数 | 校验输出数 | commit 保持周期 | output-stall 周期 | 结果 |
   |---:|---:|---:|---:|---:|---|
   | 1 | 3000 | 783 | 1536 | 2739 | PASS, 0 errors |
   | 2 | 3000 | 748 | 1552 | 2710 | PASS, 0 errors |
   | 42 | 3000 | 721 | 1480 | 2626 | PASS, 0 errors |
   | 777 | 3000 | 741 | 1427 | 2616 | PASS, 0 errors |
   | 2026 | 3000 | 761 | 1552 | 2770 | PASS, 0 errors |

   另有扩展长跑 `waves/stress_big.log`：种子 31337、`N=12000`，**3010 个输出全部 MATCH，0 errors**（日志中可见大量缓冲满反压与双轨饱和/取消恢复序列）。合计随机压力 **27,000 条命令、6,764 个输出**零错误。

### 综合检查（`scripts/synth_check.sh`，Yosys 0.23）

`read_verilog` 两个 RTL → `hierarchy -top two_ch_sat_acc` → `check`（无错误）→ `synth -top` → `stat` → `write_verilog -noexpr build/synth_netlist.v`。最终统计 413 个单元：

| 类别 | 单元与数量 |
|---|---|
| 状态触发器（共 **104**） | `$_SDFFCE_PN0P_` × **66**（= 2 通道 × (16 acc + 16 committed + 1 sat_seen)，带使能/同步复位）；`$_SDFFE_PP0P_` × **38**（= 2 缓冲槽 × (1 valid + 1 ch + 16 acc + 1 sat)） |
| 组合逻辑 | `$_MUX_` ×124、`$_ANDNOT_` ×78、`$_OR_` ×32、`$_XOR_` ×24、`$_NAND_` ×17、`$_NOT_` ×9、`$_ORNOT_` ×8、`$_XNOR_` ×7、`$_AND_` ×5、`$_NOR_` ×5 |
| 乘法器 | **无** `$mul / $macc / $mult / $_MUL`（网表 grep 与最终 stat 表双重断言） |
| 锁存器 | **无** `$dlatch / $_DLATCH / DLATCH_`（网表 grep 与最终 stat 表双重断言；日志中 `PROC_DLATCH pass` 横幅是 Yosys 常规 pass 名称，不代表生成了锁存器） |

脚本末尾打印 `SYNTH CHECK PASSED (no latches, no multipliers)` 并以 `SDFF instances in netlist: 104` 收尾；任一禁单元出现即退出码非 0。

---

## 8. 一键复现

环境依赖：`iverilog`（Icarus Verilog，实测 11.0）、`yosys`（实测 0.23）、`python3`（3.x，仅标准库；渲染脚本可用 `python3 -I`）。无需任何波形 GUI 或第三方 Python 包。

```bash
cd /workspace

# 1) 全部仿真检查 + 重新生成 waves/waveform.svg 与 waves/waveform_report.md
bash scripts/run_sim.sh
#    阶段：编译定向 TB（-Wall 零 warning）→ 定向 18 命令/5 结果 →
#          sat_add16 单元（1,048,576+400,000 向量）→ 5 个随机压力种子 → 渲染波形

# 2) 综合与无锁存/无乘法器断言（产物 build/synth_netlist.v、waves/synth.log）
bash scripts/synth_check.sh

# 3) 单独运行定向场景并保留 VCD（run_sim.sh 内部等价命令）
iverilog -g2005 -Wall -o build/tb_top.out \
    rtl/sat_add16.v rtl/two_ch_sat_acc.v tb/tb_two_ch_sat_acc.v
vvp build/tb_top.out +DUMP

# 4) 自定义随机压力（N=命令数，SEED=随机种子）
vvp build/tb_top.out +STRESS +N=10000 +SEED=1234

# 5) 查看波形
#    浏览器直接打开 waves/waveform.svg
#    或：gtkwave waves/directed.vcd / surfer waves/directed.vcd
```

所有日志写入 `waves/*.log`（仓库 `.gitignore` 按 `*.log` 忽略日志，但脚本可随时重建）；
`waves/waveform.svg`、`waves/waveform_report.md`、`waves/directed.vcd` 与 `rtl/`、`tb/`、`scripts/` 均为交付源/证据产物。

---

## 9. 设计边界与说明

- 本交付按需求固定**两路**通道（`s_ch` 1 bit、状态数组深度 2）；缓冲深度固定 **2**。若未来需要更多通道或更深缓冲，参数化点分别是 `s_ch` 位宽/数组深度与 q 槽数量，事务语义不变。
- 复位为同步高有效；复位释放后的第一个批次，取消会恢复到 `committed=0`（复位值），符合"上一次提交的值"在无历史提交时为零的自然定义。
- 饱和语义为标准有符号饱和：数学和超出 `[-32768, 32767]` 时钳到对应轨，并在**该笔加法**置 `sat`；批次级 `m_sat` 是批次内所有采样 `sat` 的粘滞或。
- 接口为周期精确的同步 valid/ready 协议；TB 驱动在负沿更新激励、在正沿采样 DUT，避免竞争。
- 本次交付未执行 git commit（按要求仅交付工作区文件）；当前分支 `pointwise-delivery`。
