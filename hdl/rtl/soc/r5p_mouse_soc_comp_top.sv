////////////////////////////////////////////////////////////////////////////////
// R5P: Mouse SoC compatible (can be compiled with Yosys without Slang)
////////////////////////////////////////////////////////////////////////////////
// Copyright 2022 Iztok Jeras
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
///////////////////////////////////////////////////////////////////////////////

module r5p_mouse_soc_comp_top #(
    // constants used across the design in signal range sizing instead of literals
    localparam int unsigned   XLEN = 32,
    // SoC peripherals
    parameter  bit            ENA_GPIO = 1'b1,
    parameter  bit            ENA_UART = 1'b1,
    // GPIO
    parameter  int unsigned   GPIO_DAT = 32,
    // UART
    parameter  int unsigned   FIFO_SIZ = 32,
    // TCB bus
    parameter  bit [XLEN-1:0] IFU_RST = 32'h8000_0000,
    parameter  bit [XLEN-1:0] IFU_MSK = 32'h8000_3fff,
    parameter  bit [XLEN-1:0] GPR_ADR = 32'h8000_3f80,
    parameter  bit [XLEN-1:0] LSU_MSK = 32'h8003_3fff,
    // TCB memory (size in bytes, file name)
    parameter  int unsigned   MEM_SIZ = 2**14,  // 16kB
`ifndef YOSYS_STRINGPARAM
    parameter  string         MEM_FNM = "mem_if.mem"
`else
    parameter                 MEM_FNM = "mem_if.mem"
`endif
)(
    // system signals
    input  logic                clk,  // clock
    input  logic                rst,  // reset (active high)
    // GPIO
    output logic [GPIO_DAT-1:0] gpio_o,  // output
    output logic [GPIO_DAT-1:0] gpio_e,  // enable
    input  logic [GPIO_DAT-1:0] gpio_i,  // input
    // UART
    output logic                uart_txd,
    input  logic                uart_rxd
);

    localparam int unsigned ADR = XLEN;
    localparam int unsigned DAT = XLEN;
    localparam int unsigned BYT = DAT/8;
    localparam int unsigned OFF = $clog2(BYT);
    localparam int unsigned SIZ = $clog2(OFF+1);

////////////////////////////////////////////////////////////////////////////////
// local signals
////////////////////////////////////////////////////////////////////////////////

    // TCB system bus (shared by instruction/load/store)
    logic           tcb_cpu_vld, tcb_mem_vld, tcb_pb0_vld;
    logic           tcb_cpu_rdy, tcb_mem_rdy, tcb_pb0_rdy;
    logic           tcb_cpu_lck, tcb_mem_lck, tcb_pb0_lck;
    logic           tcb_cpu_wen, tcb_mem_wen, tcb_pb0_wen;
    logic           tcb_cpu_ren, tcb_mem_ren, tcb_pb0_ren;
    logic [ADR-1:0] tcb_cpu_adr, tcb_mem_adr, tcb_pb0_adr;
    logic [SIZ-1:0] tcb_cpu_siz, tcb_mem_siz, tcb_pb0_siz;
    logic [BYT-1:0] tcb_cpu_byt, tcb_mem_byt, tcb_pb0_byt;
    logic [DAT-1:0] tcb_cpu_wdt, tcb_mem_wdt, tcb_pb0_wdt;
    logic [DAT-1:0] tcb_cpu_rdt, tcb_mem_rdt, tcb_pb0_rdt;
    logic           tcb_cpu_err, tcb_mem_err, tcb_pb0_err;

    // TCB system bus (shared by instruction/load/store)
    logic [2    -1:0] tcb_dmx_vld,  tcb_per_vld;
    logic [2    -1:0] tcb_dmx_rdy,  tcb_per_rdy;
    logic [2    -1:0] tcb_dmx_lck,  tcb_per_lck;
    logic [2    -1:0] tcb_dmx_wen,  tcb_per_wen;
    logic [2    -1:0] tcb_dmx_ren,  tcb_per_ren;
    logic [2*ADR-1:0] tcb_dmx_adr,  tcb_per_adr;
    logic [2*SIZ-1:0] tcb_dmx_siz,  tcb_per_siz;
    logic [2*BYT-1:0] tcb_dmx_byt,  tcb_per_byt;
    logic [2*DAT-1:0] tcb_dmx_wdt,  tcb_per_wdt;
    logic [2*DAT-1:0] tcb_dmx_rdt,  tcb_per_rdt;
    logic [2    -1:0] tcb_dmx_err,  tcb_per_err;

////////////////////////////////////////////////////////////////////////////////
// R5P Mouse core instance
////////////////////////////////////////////////////////////////////////////////

    r5p_mouse #(
        .IFU_RST (IFU_RST),
        .IFU_MSK (IFU_MSK),
        .GPR_ADR (GPR_ADR),
        .LSU_MSK (LSU_MSK)
    ) cpu (
        // system signals
        .clk     (clk),
        .rst     (rst),
        // TCB system bus (shared by instruction/load/store)
        .tcb_vld (tcb_cpu_vld),
        .tcb_ren (tcb_cpu_ren),
        .tcb_wen (tcb_cpu_wen),
        .tcb_xen (           ),
        .tcb_adr (tcb_cpu_adr),
        .tcb_siz (tcb_cpu_siz),
        .tcb_wdt (tcb_cpu_wdt),
        .tcb_rdt (tcb_cpu_rdt),
        .tcb_err (tcb_cpu_err),
        .tcb_rdy (tcb_cpu_rdy)
    );

    assign tcb_cpu_lck = 1'b0;
    assign tcb_cpu_byt = 'x;  // driven later by logsize2byteena

////////////////////////////////////////////////////////////////////////////////
// instruction fetch/load/store TCB interconnect
////////////////////////////////////////////////////////////////////////////////

    logic [$clog2(2)-1:0] tcb_cpu_sel;

    // decoding memory/peripherals
    tcb_comp_lib_decoder #(
        .ADR (XLEN),
        .DAT (XLEN),
        .IFN (2),
        .DAM ({{12'h800, 4'b001x, 16'bxxxx_xxxx_xxxx_xxxx},   // 0x8002_0000 ~ 0x8003_ffff - peripherals
               {12'h800, 4'b000x, 16'bxxxx_xxxx_xxxx_xxxx}})  // 0x8000_0000 ~ 0x8001_ffff - data memory
    ) tcb_lsu_dec (
        .mon_req_vld (tcb_cpu_vld),
        .mon_req_rdy (tcb_cpu_rdy),
        .mon_req_lck (tcb_cpu_lck),
        .mon_req_wen (tcb_cpu_wen),
        .mon_req_ren (tcb_cpu_ren),
        .mon_req_adr (tcb_cpu_adr),
        .mon_req_siz (tcb_cpu_siz),
        .mon_req_byt (tcb_cpu_byt),
        .mon_req_wdt (tcb_cpu_wdt),
        .sel         (tcb_cpu_sel),
        .err         ()
    );

    // demultiplexing memory/peripherals
    tcb_comp_lib_demultiplexer #(
        .ADR (ADR),
        .DAT (DAT),
        .IFN (2)
    ) tcb_lsu_demux (
        // system signals
        .clk         (clk),
        .rst         (rst),
        // control
        .sel         (tcb_cpu_sel),
        // TCB-Lite subordinate interface
        .sub_req_vld (tcb_cpu_vld),
        .sub_req_rdy (tcb_cpu_rdy),
        .sub_req_lck (tcb_cpu_lck),
        .sub_req_wen (tcb_cpu_wen),
        .sub_req_ren (tcb_cpu_ren),
        .sub_req_adr (tcb_cpu_adr),
        .sub_req_siz (tcb_cpu_siz),
        .sub_req_byt (tcb_cpu_byt),
        .sub_req_wdt (tcb_cpu_wdt),
        .sub_rsp_rdt (tcb_cpu_rdt),
        .sub_rsp_err (tcb_cpu_err),
        // TCB-Lite manager interfaces
        .man_req_vld (tcb_dmx_vld),
        .man_req_rdy (tcb_dmx_rdy),
        .man_req_lck (tcb_dmx_lck),
        .man_req_wen (tcb_dmx_wen),
        .man_req_ren (tcb_dmx_ren),
        .man_req_adr (tcb_dmx_adr),
        .man_req_siz (tcb_dmx_siz),
        .man_req_byt (tcb_dmx_byt),
        .man_req_wdt (tcb_dmx_wdt),
        .man_rsp_rdt (tcb_dmx_rdt),
        .man_rsp_err (tcb_dmx_err)
    );

    // convert from TCB_LOG_SIZE to TCB_BYTE_ENA mode
    tcb_comp_lib_logsize2byteena #(
        .ADR (ADR),
        .DAT (DAT)
    ) tcb_mem_converter (
        // system signals
        .clk         (clk),
        .rst         (rst),
        // TCB-Lite subordinate interface
        .sub_req_vld (tcb_dmx_vld[0]),
        .sub_req_rdy (tcb_dmx_rdy[0]),
        .sub_req_lck (tcb_dmx_lck[0]),
        .sub_req_wen (tcb_dmx_wen[0]),
        .sub_req_ren (tcb_dmx_ren[0]),
        .sub_req_adr (tcb_dmx_adr[0*ADR+:ADR]),
        .sub_req_siz (tcb_dmx_siz[0*SIZ+:SIZ]),
        .sub_req_byt (tcb_dmx_siz[0*BYT+:BYT]),
        .sub_req_wdt (tcb_dmx_wdt[0*DAT+:DAT]),
        .sub_rsp_rdt (tcb_dmx_rdt[0*DAT+:DAT]),
        .sub_rsp_err (tcb_dmx_err[0]),
        // TCB-Lite manager interface
        .man_req_vld (tcb_mem_vld),
        .man_req_rdy (tcb_mem_rdy),
        .man_req_lck (tcb_mem_lck),
        .man_req_wen (tcb_mem_wen),
        .man_req_ren (tcb_mem_ren),
        .man_req_adr (tcb_mem_adr),
        .man_req_siz (tcb_mem_siz),
        .man_req_byt (tcb_mem_byt),
        .man_req_wdt (tcb_mem_wdt),
        .man_rsp_rdt (tcb_mem_rdt),
        .man_rsp_err (tcb_mem_err)
    );

    // register request path to convert from DLY=1 CPU to DLY=0 peripherals
    tcb_comp_lib_register_request #(
        .ADR (ADR),
        .DAT (DAT)
    ) tcb_lsu_register (
        // system signals
        .clk         (clk),
        .rst         (rst),
        // TCB-Lite subordinate interfaces
        .sub_req_vld (tcb_dmx_vld[1]),
        .sub_req_rdy (tcb_dmx_rdy[1]),
        .sub_req_lck (tcb_dmx_lck[1]),
        .sub_req_wen (tcb_dmx_wen[1]),
        .sub_req_ren (tcb_dmx_ren[1]),
        .sub_req_adr (tcb_dmx_adr[1*ADR+:ADR]),
        .sub_req_siz (tcb_dmx_siz[1*SIZ+:SIZ]),
        .sub_req_byt (tcb_dmx_byt[1*BYT+:BYT]),
        .sub_req_wdt (tcb_dmx_wdt[1*DAT+:DAT]),
        .sub_rsp_rdt (tcb_dmx_rdt[1*DAT+:DAT]),
        .sub_rsp_err (tcb_dmx_err[1]),
        // TCB-Lite manager interface
        .man_req_vld (tcb_pb0_vld),
        .man_req_rdy (tcb_pb0_rdy),
        .man_req_lck (tcb_pb0_lck),
        .man_req_wen (tcb_pb0_wen),
        .man_req_ren (tcb_pb0_ren),
        .man_req_adr (tcb_pb0_adr),
        .man_req_siz (tcb_pb0_siz),
        .man_req_byt (tcb_pb0_byt),
        .man_req_wdt (tcb_pb0_wdt),
        .man_rsp_rdt (tcb_pb0_rdt),
        .man_rsp_err (tcb_pb0_err)
    );

    logic [$clog2(2)-1:0] tcb_pb0_sel;

    // decoding peripherals (GPIO/UART)
    tcb_comp_lib_decoder #(
        .ADR (ADR),
        .DAT (DAT),
        .IFN (2),
        .DAM ({{17'bx, 15'bxx_xxxx_x1xx_xxxx},   // 0x40 ~ 0x7f - UART controller
               {17'bx, 15'bxx_xxxx_x0xx_xxxx}})  // 0x00 ~ 0x3f - GPIO controller
    ) tcb_pb0_dec (
        .mon_req_vld (tcb_pb0_vld),
        .mon_req_rdy (tcb_pb0_rdy),
        .mon_req_lck (tcb_pb0_lck),
        .mon_req_wen (tcb_pb0_wen),
        .mon_req_ren (tcb_pb0_ren),
        .mon_req_adr (tcb_pb0_adr),
        .mon_req_siz (tcb_pb0_siz),
        .mon_req_byt (tcb_pb0_byt),
        .mon_req_wdt (tcb_pb0_wdt),
        // control
        .sel         (tcb_pb0_sel),
        .err         ()
    );

    // demultiplexing peripherals (GPIO/UART)
    tcb_comp_lib_demultiplexer #(
        .ADR (ADR),
        .DAT (DAT),
        .IFN (2)
    ) tcb_pb0_demux (
        // system signals
        .clk         (clk),
        .rst         (rst),
        // control
        .sel         (tcb_pb0_sel),
        // TCB-Lite subordinate interface
        .sub_req_vld (tcb_pb0_vld),
        .sub_req_rdy (tcb_pb0_rdy),
        .sub_req_lck (tcb_pb0_lck),
        .sub_req_wen (tcb_pb0_wen),
        .sub_req_ren (tcb_pb0_ren),
        .sub_req_adr (tcb_pb0_adr),
        .sub_req_siz (tcb_pb0_siz),
        .sub_req_byt (tcb_pb0_byt),
        .sub_req_wdt (tcb_pb0_wdt),
        .sub_rsp_rdt (tcb_pb0_rdt),
        .sub_rsp_err (tcb_pb0_err),
        // TCB-Lite manager interfaces
        .man_req_vld (tcb_per_vld),
        .man_req_rdy (tcb_per_rdy),
        .man_req_lck (tcb_per_lck),
        .man_req_wen (tcb_per_wen),
        .man_req_ren (tcb_per_ren),
        .man_req_adr (tcb_per_adr),
        .man_req_siz (tcb_per_siz),
        .man_req_byt (tcb_per_byt),
        .man_req_wdt (tcb_per_wdt),
        .man_rsp_rdt (tcb_per_rdt),
        .man_rsp_err (tcb_per_err)
    );

////////////////////////////////////////////////////////////////////////////////
// memory instances
////////////////////////////////////////////////////////////////////////////////

    localparam int unsigned MEM_ADR = $clog2(MEM_SIZ);

    logic tcb_mem_trn;

    assign tcb_mem_rdy = 1'b1;
    assign tcb_mem_trn = tcb_mem_vld & tcb_mem_rdy;

    logic [XLEN-1:0] mem [0:MEM_SIZ/4-1] = '{default: '0};
    initial  $readmemh(MEM_FNM, mem);

    logic [MEM_ADR-1:2] mem_adr;  // address
    logic       [4-1:0] mem_byt;  // byte_enable
    logic    [XLEN-1:0] mem_wdt;  // write data

    // TODO: handle proper byte mapping
    assign mem_adr = tcb_mem_adr[MEM_ADR-1:OFF];
    assign mem_byt = '1;
    assign mem_wdt = tcb_mem_wdt;

    always_ff @(posedge clk)
    if (tcb_mem_trn) begin
        if (~tcb_mem_wen) begin
            // read
            tcb_mem_rdt <= mem[mem_adr];
        end else begin
            // write
            if (mem_byt[0]) mem[mem_adr][ 7: 0] <= mem_wdt[ 7: 0];
            if (mem_byt[1]) mem[mem_adr][15: 8] <= mem_wdt[15: 8];
            if (mem_byt[2]) mem[mem_adr][23:16] <= mem_wdt[23:16];
            if (mem_byt[3]) mem[mem_adr][31:24] <= mem_wdt[31:24];
        end
    end

    assign tcb_mem_err = 1'b0;

////////////////////////////////////////////////////////////////////////////////
// GPIO
////////////////////////////////////////////////////////////////////////////////

    generate
    if (ENA_GPIO) begin: gen_gpio

        // GPIO controller
        tcb_comp_dev_gpio #(
            .GPIO_DAT (GPIO_DAT),
            .SYS_MIN  (1'b1)
        ) gpio (
            // GPIO signals
            .gpio_o      (gpio_o),
            .gpio_e      (gpio_e),
            .gpio_i      (gpio_i),
            // system signals
            .clk         (clk),
            .rst         (rst),
            // TCB-Lite subordinate interface
            .sub_req_vld (tcb_per_vld[0]),
            .sub_req_rdy (tcb_per_rdy[0]),
            .sub_req_lck (tcb_per_lck[0]),
            .sub_req_wen (tcb_per_wen[0]),
            .sub_req_ren (tcb_per_ren[0]),
            .sub_req_adr (tcb_per_adr[0*ADR+:ADR]),
            .sub_req_siz (tcb_per_siz[0*SIZ+:SIZ]),
            .sub_req_byt (tcb_per_byt[0*BYT+:BYT]),
            .sub_req_wdt (tcb_per_wdt[0*DAT+:DAT]),
            .sub_rsp_rdt (tcb_per_rdt[0*DAT+:DAT]),
            .sub_rsp_err (tcb_per_err[0]),
            // interrupt
            .irq         ()  // TODO
        );

    end: gen_gpio
    else begin: gen_gpio_err

        // error response
        tcb_comp_lib_error #(
            .ADR (ADR),
            .DAT (DAT)
        ) gpio_err (
            // TCB-Lite subordinate interface
            .sub_req_vld (tcb_per_vld[0]),
            .sub_req_rdy (tcb_per_rdy[0]),
            .sub_req_lck (tcb_per_lck[0]),
            .sub_req_wen (tcb_per_wen[0]),
            .sub_req_ren (tcb_per_ren[0]),
            .sub_req_adr (tcb_per_adr[0*ADR+:ADR]),
            .sub_req_siz (tcb_per_siz[0*SIZ+:SIZ]),
            .sub_req_byt (tcb_per_byt[0*BYT+:BYT]),
            .sub_req_wdt (tcb_per_wdt[0*DAT+:DAT]),
            .sub_rsp_rdt (tcb_per_rdt[0*DAT+:DAT]),
            .sub_rsp_err (tcb_per_err[0])
        );

        // GPIO signals
        assign gpio_o = '0;
        assign gpio_e = '0;
        //     gpio_i

    end: gen_gpio_err
    endgenerate

////////////////////////////////////////////////////////////////////////////////
// UART
////////////////////////////////////////////////////////////////////////////////

    generate
    if (ENA_UART) begin: gen_uart

        // baudrate parameters (divider and counter width)
        localparam int unsigned BDR = 50_000_000 / 115_200;  // 50MHz / 115200 = 434.0
        localparam int unsigned UART_BDR = $clog2(BDR);  // a 9-bit counter is required

        // UART controller
        tcb_comp_dev_uart #(
            // UART parameters
            .UART_BDR       (UART_BDR),
            .FIFO_SIZ       (FIFO_SIZ),
            // configuration register parameters (write enable, reset value)
            .CFG_TX_BDR_WEN (1'b0),  .CFG_TX_BDR_RST (UART_BDR'(BDR)),
            .CFG_TX_IRQ_WEN (1'b0),  .CFG_TX_IRQ_RST ('x),
            .CFG_RX_BDR_WEN (1'b0),  .CFG_RX_BDR_RST (UART_BDR'(BDR)),
            .CFG_RX_SMP_WEN (1'b0),  .CFG_RX_SMP_RST (UART_BDR'(BDR/2)),
            .CFG_RX_IRQ_WEN (1'b0),  .CFG_RX_IRQ_RST ('x),
            // TCB parameters
            .SYS_MIN (1'b1)
        ) uart (
            // UART signals
            .uart_txd    (uart_txd),
            .uart_rxd    (uart_rxd),
            // system signals
            .clk         (clk),
            .rst         (rst),
            // TCB-Lite subordinate interface
            .sub_req_vld (tcb_per_vld[1]),
            .sub_req_rdy (tcb_per_rdy[1]),
            .sub_req_lck (tcb_per_lck[1]),
            .sub_req_wen (tcb_per_wen[1]),
            .sub_req_ren (tcb_per_ren[1]),
            .sub_req_adr (tcb_per_adr[1*ADR+:ADR]),
            .sub_req_siz (tcb_per_siz[1*SIZ+:SIZ]),
            .sub_req_byt (tcb_per_byt[1*BYT+:BYT]),
            .sub_req_wdt (tcb_per_wdt[1*DAT+:DAT]),
            .sub_rsp_rdt (tcb_per_rdt[1*DAT+:DAT]),
            .sub_rsp_err (tcb_per_err[1]),
            // interrupts
            .irq_tx      (),
            .irq_rx      ()
        );

    end: gen_uart
    else begin: gen_uart_err

        // error response
        tcb_comp_lib_error #(
            .ADR (ADR),
            .DAT (DAT)
        ) uart_err (
            // TCB-Lite subordinate interface
            .sub_req_vld (tcb_per_vld[1]),
            .sub_req_rdy (tcb_per_rdy[1]),
            .sub_req_lck (tcb_per_lck[1]),
            .sub_req_wen (tcb_per_wen[1]),
            .sub_req_ren (tcb_per_ren[1]),
            .sub_req_adr (tcb_per_adr[1*ADR+:ADR]),
            .sub_req_siz (tcb_per_siz[1*SIZ+:SIZ]),
            .sub_req_byt (tcb_per_byt[1*BYT+:BYT]),
            .sub_req_wdt (tcb_per_wdt[1*DAT+:DAT]),
            .sub_rsp_rdt (tcb_per_rdt[1*DAT+:DAT]),
            .sub_rsp_err (tcb_per_err[1])
        );

        // UART signals
        assign uart_txd = 1'b1;
        //     uart_rxd

    end: gen_uart_err
    endgenerate

endmodule: r5p_mouse_soc_comp_top

