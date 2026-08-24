`timescale 1ps/1fs

module tb_scm_port_4beat_prefetch_dedup;

    localparam ADDR_W     = 7;
    localparam DATA_W     = 64;
    localparam LINE_WORDS = 4;
    localparam PF_DEPTH   = 8;
    // 外部接口约束：每次读请求的 REN 必须连续覆盖两个时钟上升沿。
    localparam REN_HOLD_CYCLES = 2;

    reg                     CLK;
    reg                     RSTn;

    reg                     REN;
    reg  [ADDR_W-1:0]       Raddr;

    wire [DATA_W*LINE_WORDS-1:0] Dout;
    wire                    DoutValid;

    reg                     WE;
    reg  [ADDR_W-1:0]       Waddr;
    reg  [DATA_W-1:0]       Din;

    wire                    mem_REN;
    wire [ADDR_W-1:0]       mem_Raddr;
    reg  [DATA_W-1:0]       mem_Dout;
    reg                     mem_DoutValid;

    scm_port_4beat_prefetch_dedup #(
        .ADDR_W(ADDR_W),
        .DATA_W(DATA_W),
        .LINE_WORDS(LINE_WORDS),
        .PF_DEPTH(PF_DEPTH)
    ) dut (
        .CLK(CLK),
        .RSTn(RSTn),
        .REN(REN),
        .Raddr(Raddr),
        .Dout(Dout),
        .DoutValid(DoutValid),
        .WE(WE),
        .Waddr(Waddr),
        .Din(Din),
        .mem_REN(mem_REN),
        .mem_Raddr(mem_Raddr),
        .mem_Dout(mem_Dout),
        .mem_DoutValid(mem_DoutValid)
    );

    // 时钟
    initial CLK = 1'b0;
    always #5 CLK = ~CLK;

    // 简单内存：地址 -> 数据
    // 规则：返回数据 = 64'h1000_0000_0000_0000 + addr
    function [DATA_W-1:0] mem_model_data;
        input [ADDR_W-1:0] addr;
        begin
            mem_model_data = 64'h1000_0000_0000_0000 + addr;
        end
    endfunction

    // 固定 1 拍延迟返回
    reg pending_valid;
    reg [ADDR_W-1:0] pending_addr;

    always @(posedge CLK or negedge RSTn) begin
        if (!RSTn) begin
            pending_valid <= 1'b0;
            pending_addr  <= {ADDR_W{1'b0}};
            mem_Dout      <= {DATA_W{1'b0}};
            mem_DoutValid <= 1'b0;
        end
        else begin
            mem_DoutValid <= pending_valid;
            if (pending_valid) begin
                mem_Dout <= mem_model_data(pending_addr);
            end

            if (mem_REN) begin
                pending_valid <= 1'b1;
                pending_addr  <= mem_Raddr;
            end
            else begin
                pending_valid <= 1'b0;
            end
        end
    end

    task tick;
        begin
            @(posedge CLK);
            #1;
            $display(
                "T=%0t REN=%0b Raddr=%0d WE=%0b Waddr=%0d mem_REN=%0b mem_Raddr=%0d mem_DoutValid=%0b mem_Dout=%h DoutValid=%0b Dout=%h",
                $time, REN, Raddr, WE, Waddr, mem_REN, mem_Raddr, mem_DoutValid, mem_Dout, DoutValid, Dout
            );
        end
    endtask

    initial begin
        REN = 1'b0;
        Raddr = {ADDR_W{1'b0}};
        WE = 1'b0;
        Waddr = {ADDR_W{1'b0}};
        Din = {DATA_W{1'b0}};

        RSTn = 1'b0;
        repeat (3) tick;
        RSTn = 1'b1;
        tick;

        //========================
        // Test 1: 前台读 A=10，连续 4 beat
        //========================
        $display("---- TEST 1: line A ----");
        REN   = 1'b1;
        Raddr = 7'd10;
        repeat (REN_HOLD_CYCLES) tick;
        REN   = 1'b0;
        tick;   // 收 A
        tick;   // 发/收 A+1
        tick;   // 发/收 A+2
        tick;   // 发/收 A+3
        tick;   // 线完成，DoutValid 应拉高

        //========================
        // Test 2: 空窗期后台预取 A+4..A+7
        //========================
        $display("---- TEST 2: background prefetch A+4..A+7 ----");
        repeat (4) tick;

        //========================
        // Test 3: 新前台读 B=20，打断后台，前台优先
        //========================
        $display("---- TEST 3: line B ----");
        REN   = 1'b1;
        Raddr = 7'd20;
        repeat (REN_HOLD_CYCLES) tick;
        REN   = 1'b0;
        tick;
        tick;
        tick;
        tick;
        tick;

        //========================
        // Test 4: 空窗期后台预取 B+4..B+7
        //========================
        $display("---- TEST 4: background prefetch B+4..B+7 ----");
        repeat (4) tick;

        //========================
        // Test 5: 前台命中 pf buffer 的情况
        // 由于前面后台已经预取了 B+4..B+7，
        // 这里直接读 B+4，应该命中 pf buffer，DoutValid 仍然拉高。
        //========================
        $display("---- TEST 5: pf hit on B+4 ----");
        REN   = 1'b1;
        Raddr = 7'd24; // B+4
        repeat (REN_HOLD_CYCLES) tick;
        REN   = 1'b0;
        tick;
        tick;
        tick;
        tick;
        tick;

        // 结束
        $finish;
    end

endmodule
