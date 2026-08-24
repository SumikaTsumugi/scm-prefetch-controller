module scm_port_4beat_prefetch_dedup #(
    parameter ADDR_W     = 7,   // 地址宽度
    parameter DATA_W     = 64,  // 单个 word 的数据宽度
    parameter LINE_WORDS = 4,   // 一条 line 包含的 word 数
    parameter PF_DEPTH   = 8     // 预取 buffer 深度
) (
    input                               CLK,
    input                               RSTn,

    // 读请求
    input                               REN,
    input      [ADDR_W-1:0]             Raddr,

    // 读数据输出，宽度为一整行
    output reg [DATA_W*LINE_WORDS-1:0]  Dout,
    output reg                          DoutValid,

    // 写请求
    input                               WE,
    input      [ADDR_W-1:0]             Waddr,
    input      [DATA_W-1:0]             Din,

    // 外部存储器读接口
    output reg                          mem_REN,
    output reg [ADDR_W-1:0]             mem_Raddr,
    input      [DATA_W-1:0]             mem_Dout,
    input                               mem_DoutValid
);

    // 输出 next-state：组合逻辑只计算下一值，时序逻辑统一更新端口。
    reg [DATA_W*LINE_WORDS-1:0] Dout_n;
    reg                         DoutValid_n;

    // =========================================================
    // 预取 buffer
    //
    // 每个 entry 保存一条 line：
    //   pf_base_r[i]   : 该 entry 对应的 line 基地址
    //   pf_data_r[i][j]: 该 line 中第 j 个 word
    //   pf_valid_r[i]   : 该 entry 是否有效
    //
    // 这里采用"按整行缓存"的方式，命中时可以直接整行输出。
    // =========================================================
    reg [ADDR_W-1:0] pf_base_r [0:PF_DEPTH-1];
    reg [ADDR_W-1:0] pf_base_n [0:PF_DEPTH-1];

    reg [DATA_W-1:0] pf_data_r [0:PF_DEPTH-1][0:LINE_WORDS-1];
    reg [DATA_W-1:0] pf_data_n [0:PF_DEPTH-1][0:LINE_WORDS-1];

    reg              pf_valid_r [0:PF_DEPTH-1];
    reg              pf_valid_n [0:PF_DEPTH-1];

    // =========================================================
    // 当前前台访问 line 的控制信息
    //
    // base_addr_*  : 当前读请求对应的 line 基地址
    // line_active_* : 是否正在从外部存储器读取当前 line
    // beat_idx_*    : 当前读到 line 内的第几个 word
    // =========================================================
    reg [ADDR_W-1:0] base_addr_r;
    reg [ADDR_W-1:0] base_addr_n;

    reg              line_active_r;
    reg              line_active_n;

    reg [1:0]        beat_idx_r;
    reg [1:0]        beat_idx_n;

    // =========================================================
    // 当前 line 的四个 word 暂存
    //
    // 这里用 lane0 ~ lane3 分别保存整行的四个 word，
    // 最后再拼接成 Dout 输出。
    // lane_ready 表示每个 lane 是否已经收到有效数据。
    // =========================================================
    reg [DATA_W-1:0] lane0_r, lane1_r, lane2_r, lane3_r;
    reg [DATA_W-1:0] lane0_n, lane1_n, lane2_n, lane3_n;

    reg [3:0]        lane_ready_r;
    reg [3:0]        lane_ready_n;

    // =========================================================
    // 预取控制
    //
    // pf_busy_*      : 是否正在执行预取
    // pf_next_base_* : 预取的下一条 line 基地址
    // pf_idx_*       : 当前预取到第几个 word
    // =========================================================
    reg              pf_busy_r;
    reg              pf_busy_n;

    reg [ADDR_W-1:0] pf_next_base_r;
    reg [ADDR_W-1:0] pf_next_base_n;

    reg [1:0]        pf_idx_r;
    reg [1:0]        pf_idx_n;

    // 当前外部存储器访问地址
    reg [ADDR_W-1:0] cur_addr;
    reg [ADDR_W-1:0] pf_cur_addr;

    // =========================================================
    // 命中检测相关
    //
    // pf_hit_exist : 是否命中预取 buffer
    // pf_hit_found  : 作为"找到buffer命中项"的锁存标志，为了实现打一拍再输出buffer中的值，不然dout会在请求瞬间有效从而吞掉上一个值
    // pf_hit_idx    : 命中的 buffer 下标
    // =========================================================
    reg              pf_hit_exist;
    reg              pf_hit_found_r;
    reg              pf_hit_found_n;
    reg [2:0]        pf_hit_idx;

    // =========================================================
    // 插入/分配相关
    //
    // pf_insert_found : 是否已经找到可写入的位置
    // pf_insert_idx   : 预取数据写入的目标 entry
    // =========================================================
    reg              pf_insert_found;

    // =========================================================
    // 写冲突检测
    //
    // 当写地址落在当前读 line 范围内时，认为当前 line 存在读写冲突。
    // 这种情况下，为避免输出不一致，直接阻止某些读路径进入。
    // =========================================================
    reg              wr_conflict_curline;

    // =========================================================
    // pf_free_idx_*：要存入的预取buffer下标，循环，先进先覆盖
    // =========================================================
    // reg pf_free_found;
    reg [2:0]        pf_free_idx_r;
    reg [2:0]        pf_free_idx_n;

    integer i;
    integer j;

    // =========================================================
    // 当前前台 line 的读地址计算
    // base_addr_r + beat_idx_r
    //
    // 这里表示"当前正在读这一行中的第几个 word"。
    // =========================================================
    always @(*) begin
        cur_addr = base_addr_r + beat_idx_r;
    end

    // =========================================================
    // 当前预取地址计算
    // pf_next_base_r + pf_idx_r
    //
    // 这里表示"下一条待预取 line 中的第几个 word"。
    // =========================================================
    always @(*) begin
        pf_cur_addr = pf_next_base_r + pf_idx_r;
    end

    // =========================================================
    // 写冲突检测
    // 如果写地址 Waddr 落在 Raddr 所在 line 范围内，就记为冲突。
    // =========================================================
    always @(*) begin
        wr_conflict_curline = 1'b0;
        if (WE) begin
            for (i = 0; i < LINE_WORDS; i = i + 1) begin
                if (Raddr + i == Waddr) begin
                    wr_conflict_curline = 1'b1;
                end
            end
        end
    end

    // =========================================================
    // buffer 命中检测
    //
    // 在所有有效 entry 中查找是否存在 base == Raddr 的 line。
    // 这里是整行命中，不是单 word 命中。
    // =========================================================
    always @(*) begin
        pf_hit_exist   = 1'b0;
        //pf_hit_found_n = 1'b0;  //多驱动
        pf_hit_idx     = 3'd0;
        for (i = 0; i < PF_DEPTH; i = i + 1) begin
            if (pf_valid_r[i] && (pf_base_r[i] == Raddr) && REN) begin
                pf_hit_exist = 1'b1;
                // pf_hit_found = 1'b1;
                pf_hit_idx   = i;
            end
        end
    end

    // =========================================================
    // 组合逻辑：默认保持 + 状态推进
    //
    // 这一段是核心控制逻辑：
    //   1. 先把 next-state 全部默认成当前值
    //   2. 再根据输入和状态做局部修改
    //
    // 这样写的好处是不会因为遗漏赋值而推断出锁存器。
    // =========================================================
    always @(*) begin
        // 默认保持 buffer 不变
        for (i = 0; i < PF_DEPTH; i = i + 1) begin
            pf_base_n[i]  = pf_base_r[i];
            pf_valid_n[i] = pf_valid_r[i];
            for (j = 0; j < LINE_WORDS; j = j + 1) begin
                pf_data_n[i][j] = pf_data_r[i][j];
            end
        end

        // 默认保持当前控制状态
        base_addr_n   = base_addr_r;
        line_active_n = line_active_r;
        beat_idx_n    = beat_idx_r;

        lane0_n        = lane0_r;
        lane1_n        = lane1_r;
        lane2_n        = lane2_r;
        lane3_n        = lane3_r;
        pf_hit_found_n = pf_hit_found_r;

        // 数据默认保持；有效信号默认拉低，仅在产生新结果时拉高一拍。
        Dout_n      = Dout;
        DoutValid_n = 1'b0;

        lane_ready_n = lane_ready_r;

        pf_busy_n      = pf_busy_r;
        pf_next_base_n = pf_next_base_r;
        pf_idx_n       = pf_idx_r;

        // 默认不访问外部存储器
        mem_REN   = 1'b0;
        mem_Raddr = {ADDR_W{1'b0}};

        // 默认认为没有找到插入点
        pf_insert_found = 1'b0;
        // pf_insert_idx = 0;
        if (pf_free_idx_r) begin
            pf_free_idx_n = pf_free_idx_r;
        end
        else begin
            pf_free_idx_n = 3'd0;
        end

        // -----------------------------------------------------
        // 写操作：如果写入地址落在 buffer 中某一条有效 line 内，
        // 就同步更新该 entry 对应的 word，保证命中时读到最新值。
        // -----------------------------------------------------
        if (WE) begin
            for (i = 0; i < PF_DEPTH; i = i + 1) begin
                if (pf_valid_r[i] &&
                    (pf_base_r[i] <= Waddr) &&
                    (Waddr < (pf_base_r[i] + LINE_WORDS))) begin
                    pf_data_n[i][Waddr - pf_base_r[i]] = Din;
                end
            end
        end

        // -----------------------------------------------------
        // 读命中：直接从 buffer 取整行，不再访问外部存储器
        // -----------------------------------------------------
        if (REN && pf_hit_exist && !wr_conflict_curline) begin
            pf_hit_found_n = 1'b1;
            base_addr_n   = Raddr;
            line_active_n = 1'b0;
            beat_idx_n    = 2'd0;

            if (pf_hit_found_r) begin
                lane0_n = pf_data_r[pf_hit_idx][0];
                lane1_n = pf_data_r[pf_hit_idx][1];
                lane2_n = pf_data_r[pf_hit_idx][2];
                lane3_n = pf_data_r[pf_hit_idx][3];

                lane_ready_n = 4'b0000;

                Dout_n      = {lane3_n, lane2_n, lane1_n, lane0_n};
                DoutValid_n = 1'b1;
                pf_hit_found_n = 1'b0;
            end
        end
        else begin
            // -------------------------------------------------
            // 未命中但有读请求：启动前台 line 读取
            // -------------------------------------------------
            if (REN) begin
                base_addr_n   = Raddr;
                line_active_n = 1'b1;
                beat_idx_n    = 2'd0;

                // 新读请求到来时，为接下来的预取做准备
                pf_busy_n      = 1'b0;
                pf_idx_n       = 2'd0;
                pf_next_base_n = Raddr + LINE_WORDS;
            end

            // -------------------------------------------------
            // 前台读取当前 line
            // 每收到一个 mem_DoutValid，就把数据装入对应 lane
            // -------------------------------------------------
            if (line_active_r) begin
                mem_REN   = 1'b1;
                mem_Raddr = cur_addr;

                // 读完当前 beat 后推进到下一个 beat
                beat_idx_n    = (beat_idx_r == LINE_WORDS-1) ? 2'd0 : (beat_idx_r + 1'b1);
                line_active_n = (beat_idx_r == LINE_WORDS-1) ? 1'b0 : 1'b1;

                // 当前 line 最后一个 word 发出后，进入预取阶段
                if (beat_idx_r == LINE_WORDS-1) begin
                    pf_busy_n = 1'b1;
                    pf_idx_n  = 2'd0;
                end
            end
            // -------------------------------------------------
            // 预取下一条 line
            // 这里的策略是：当前 line 读完后，顺带开始读下一 line。
            // -------------------------------------------------
            else if (pf_busy_r) begin
                mem_REN   = 1'b1;
                mem_Raddr = pf_cur_addr;
                pf_idx_n  = pf_idx_r + 1'b1;
                if (pf_idx_r == LINE_WORDS-1) begin
                    pf_busy_n = 1'b0;
                end
            end

            // -------------------------------------------------
            // 外部存储器返回有效数据
            //
            // 如果当前处于前台读状态，就写入 lane0~lane3。
            // 如果当前处于预取状态，就写入预取 buffer。
            // -------------------------------------------------
            if (mem_DoutValid) begin
                if (line_active_r) begin
                    case (beat_idx_r)
                        2'd0: begin
                            lane0_n         = mem_Dout;
                            lane_ready_n[0] = 1'b1;
                        end
                        2'd1: begin
                            lane1_n         = mem_Dout;
                            lane_ready_n[1] = 1'b1;
                        end
                        2'd2: begin
                            lane2_n         = mem_Dout;
                            lane_ready_n[2] = 1'b1;
                        end
                        2'd3: begin
                            lane3_n         = mem_Dout;
                            lane_ready_n[3] = 1'b1;
                            DoutValid_n     = 1'b1;
                        end
                    endcase
                end
                else begin
                    // -------------------------------------------------
                    // 预取数据写入 buffer
                    //
                    // 先找一个空槽位；如果没有空槽，再尝试按已有 line 覆盖。
                    // 这里没有做复杂替换策略，属于简单分配逻辑。
                    // -------------------------------------------------
                    lane_ready_n    = 4'b0000;
                    // pf_insert_idx = 0;
                    // pf_free_found = 1'b0;

                    for (i = 0; i < PF_DEPTH; i = i + 1) begin
                        if (pf_valid_r[i] && (pf_base_r[i] == (pf_cur_addr - pf_idx_r))) begin
                            pf_data_n[i][pf_idx_r] = mem_Dout;
                            pf_insert_found = 1'b1;
                            // pf_insert_idx = i;
                        end
                    end

                    if (!pf_insert_found) begin
                        if (pf_idx_r == 0) begin
                            pf_valid_n[pf_free_idx_r] = 1'b0;
                            pf_base_n[pf_free_idx_r]  = pf_cur_addr - pf_idx_r; //是否会有竞争冒险
                        end
                        pf_data_n[pf_free_idx_r][pf_idx_r] = mem_Dout;
                        if (pf_idx_r == LINE_WORDS-1) begin
                            pf_valid_n[pf_free_idx_r] = 1'b1;                         
                            pf_free_idx_n = (pf_free_idx_r == PF_DEPTH-1)?0:pf_free_idx_r + 1;
                            //pf_insert_found = 1'b1;
                        end
                    end
                end

                // -------------------------------------------------
                // 当四个 lane 都准备好后，输出整行数据
                // lane_ready_n 的每一位都为 1 时，表示整行已齐
                // -------------------------------------------------
                if (&lane_ready_n) begin
                    // dout_locked_n = 1'b1;
                    // front_done_n  = 1'b1;
                    Dout_n = {lane3_n, lane2_n, lane1_n, lane0_n};
                    // DoutValid_n = 1'b1;
                end
            end
            else begin
                lane_ready_n = 4'b0;
            end
        end

        // 当前 line 的最后一个 beat 发出并且计数器回绕时，
        // 根据同周期的新请求决定下一拍是否继续前台读取。
        // 将该判断放在主组合块末尾，明确它对 line_active_n 的最终优先级。
        if (beat_idx_n == 0 && beat_idx_r == 2'd3) begin
            if (!REN || (REN && pf_hit_exist && !wr_conflict_curline)) begin
                line_active_n = 1'b0;
            end
            else begin
                line_active_n = 1'b1;
            end
        end
    end

    // =========================================================
    // 时序寄存
    //
    // 所有组合逻辑算出的 next-state 在时钟上升沿写回寄存器。
    // 复位为低有效异步复位。
    // =========================================================
    always @(posedge CLK or negedge RSTn) begin
        if (!RSTn) begin
            // 清空预取 buffer
            for (i = 0; i < PF_DEPTH; i = i + 1) begin
                pf_base_r[i]  <= {ADDR_W{1'b0}};
                pf_valid_r[i] <= 1'b0;
                for (j = 0; j < LINE_WORDS; j = j + 1) begin
                    pf_data_r[i][j] <= {DATA_W{1'b0}};
                end
            end

            // 前台读控制复位
            base_addr_r   <= {ADDR_W{1'b0}};
            line_active_r <= 1'b0;
            beat_idx_r    <= 2'd0;

            // lane 暂存复位
            lane0_r <= {DATA_W{1'b0}};
            lane1_r <= {DATA_W{1'b0}};
            lane2_r <= {DATA_W{1'b0}};
            lane3_r <= {DATA_W{1'b0}};

            lane_ready_r <= 4'b0000;

            // 预取控制复位
            pf_busy_r      <= 1'b0;
            pf_next_base_r <= {ADDR_W{1'b0}};
            pf_idx_r       <= 2'd0;
            pf_free_idx_r  <= 3'd0;
            pf_hit_found_r <= 1'b0;

            Dout      <= {DATA_W*LINE_WORDS{1'b0}};
            DoutValid <= 1'b0;
        end
        else begin
            // 更新 buffer
            for (i = 0; i < PF_DEPTH; i = i + 1) begin
                pf_base_r[i]  <= pf_base_n[i];
                pf_valid_r[i] <= pf_valid_n[i];
                for (j = 0; j < LINE_WORDS; j = j + 1) begin
                    pf_data_r[i][j] <= pf_data_n[i][j];
                end
            end

            // 更新控制寄存器
            base_addr_r   <= base_addr_n;
            line_active_r <= line_active_n;
            beat_idx_r    <= beat_idx_n;

            lane0_r <= lane0_n;
            lane1_r <= lane1_n;
            lane2_r <= lane2_n;
            lane3_r <= lane3_n;

            lane_ready_r <= lane_ready_n;

            pf_busy_r      <= pf_busy_n;
            pf_next_base_r <= pf_next_base_n;
            pf_idx_r       <= pf_idx_n;
            pf_free_idx_r  <= pf_free_idx_n;
            pf_hit_found_r <= pf_hit_found_n;

            Dout      <= Dout_n;
            DoutValid <= DoutValid_n;
        end
    end
endmodule
