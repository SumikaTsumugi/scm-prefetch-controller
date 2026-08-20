//==============================================================
// 顶层模块：三端口独立版本 + 每端口预取缓存去重
//==============================================================
module scm_3port_independent_prefetch_dedup
#(
    parameter ADDR_W     = 7,   // 地址宽度
    parameter DATA_W     = 64,  // 单个数据宽度
    parameter LINE_WORDS = 4,   // 一条线包含4个word
    parameter PF_DEPTH   = 8    // 预取缓存深度
)
(
    input                               CLK,      // 时钟
    input                               RSTn,    // 低有效复位

    input                               RE0,      // 端口0读使能
    input      [ADDR_W-1:0]             Raddr0,   // 端口0读地址
    output     [DATA_W*LINE_WORDS-1:0]   RP0,     // 端口0读数据输出
    output                              RP0Valid,// 端口0输出有效

    input                               RE1,      // 端口1读使能
    input      [ADDR_W-1:0]             Raddr1,   // 端口1读地址
    output     [DATA_W*LINE_WORDS-1:0]   RP1,     // 端口1读数据输出
    output                              RP1Valid,// 端口1输出有效

    input                               RE2,      // 端口2读使能
    input      [ADDR_W-1:0]             Raddr2,   // 端口2读地址
    output     [DATA_W*LINE_WORDS-1:0]   RP2,     // 端口2读数据输出
    output                              RP2Valid,// 端口2输出有效

    input                               WE,       // 写使能
    input      [ADDR_W-1:0]             Waddr,    // 写地址
    input      [DATA_W-1:0]             Din,      // 写数据

    output                              mem0_REN,     // 底层存储端口0读使能
    output     [ADDR_W-1:0]             mem0_Raddr,   // 底层存储端口0读地址
    input      [DATA_W-1:0]             mem0_Dout,    // 底层存储端口0读数据
    input                               mem0_DoutValid,// 底层存储端口0读数据有效

    output                              mem1_REN,     // 底层存储端口1读使能
    output     [ADDR_W-1:0]             mem1_Raddr,   // 底层存储端口1读地址
    input      [DATA_W-1:0]             mem1_Dout,    // 底层存储端口1读数据
    input                               mem1_DoutValid,// 底层存储端口1读数据有效

    output                              mem2_REN,     // 底层存储端口2读使能
    output     [ADDR_W-1:0]             mem2_Raddr,   // 底层存储端口2读地址
    input      [DATA_W-1:0]             mem2_Dout,    // 底层存储端口2读数据
    input                               mem2_DoutValid// 底层存储端口2读数据有效
);

    // 端口0实例：独立处理自己的读写/预取逻辑
    scm_port_4beat_prefetch_dedup #(
        .ADDR_W(ADDR_W),
        .DATA_W(DATA_W),
        .LINE_WORDS(LINE_WORDS),
        .PF_DEPTH(PF_DEPTH)
    ) u_port0 (
        .CLK(CLK),
        .RSTn(RSTn),
        .REN(RE0),
        .Raddr(Raddr0),
        .Dout(RP0),
        .DoutValid(RP0Valid),
        .WE(WE),
        .Waddr(Waddr),
        .Din(Din),
        .mem_REN(mem0_REN),
        .mem_Raddr(mem0_Raddr),
        .mem_Dout(mem0_Dout),
        .mem_DoutValid(mem0_DoutValid)
    );

    // 端口1实例
    scm_port_4beat_prefetch_dedup #(
        .ADDR_W(ADDR_W),
        .DATA_W(DATA_W),
        .LINE_WORDS(LINE_WORDS),
        .PF_DEPTH(PF_DEPTH)
    ) u_port1 (
        .CLK(CLK),
        .RSTn(RSTn),
        .REN(RE1),
        .Raddr(Raddr1),
        .Dout(RP1),
        .DoutValid(RP1Valid),
        .WE(WE),
        .Waddr(Waddr),
        .Din(Din),
        .mem_REN(mem1_REN),
        .mem_Raddr(mem1_Raddr),
        .mem_Dout(mem1_Dout),
        .mem_DoutValid(mem1_DoutValid)
    );

    // 端口2实例
    scm_port_4beat_prefetch_dedup #(
        .ADDR_W(ADDR_W),
        .DATA_W(DATA_W),
        .LINE_WORDS(LINE_WORDS),
        .PF_DEPTH(PF_DEPTH)
    ) u_port2 (
        .CLK(CLK),
        .RSTn(RSTn),
        .REN(RE2),
        .Raddr(Raddr2),
        .Dout(RP2),
        .DoutValid(RP2Valid),
        .WE(WE),
        .Waddr(Waddr),
        .Din(Din),
        .mem_REN(mem2_REN),
        .mem_Raddr(mem2_Raddr),
        .mem_Dout(mem2_Dout),
        .mem_DoutValid(mem2_DoutValid)
    );

endmodule