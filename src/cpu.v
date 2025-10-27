// tiny8_tt_wrapper.v
// Top-level wrapper for Tiny Tapeout GPIO set (clk, rst_n, ui_in[7:0], uo_out[7:0], uio[7:0])
// Minimal serial bootloader to load up to 32 bytes of program code into small on-chip program memory.
// The tiny8 core expects external memory interface; here a tiny on-chip program RAM is provided
// but kept small (32 x 8) to limit gates. For larger programs use external loader + off-chip memory.

module tiny8_tt_wrapper (
    input  wire clk,        // from pad
    input  wire rst_n,      // active low from pad
    input  wire [7:0] ui_in,
    inout  wire [7:0] uio,   // bidir data/loader bus
    output wire [7:0] uo_out
);

    // Boot protocol:
    // ui_in[0] = boot_mode (1 = hold CPU halted and accept loader bytes)
    // ui_in[1] = loader_clock (rising edges accepted)
    // uio is driven by host during loader; pulled high-Z when unused.
    // Loader writes into small on-chip program RAM (32 bytes).
    wire boot_mode = ui_in[0];
    wire loader_clk = ui_in[1];

    // Simple 32-byte program RAM (synchronous write on loader_clk)
    reg [7:0] prog_mem [0:31];
    reg [4:0] prog_wr_addr;
    reg [7:0] loader_data_in;
    reg       loader_write;

    // Tri-state control for uio lines (host drives during boot_mode & when loader_clock active)
    // If boot_mode==1, we sample uio on rising edge of loader_clk.
    // When not in boot mode, CPU may use uio as general-purpose bidir (not driven here).
    genvar i;
    // Internal buffer for open-drain style: we assume host drives when loading.
    // On-chip we never drive uio during boot (simple design). After boot host releases uio and
    // CPU or wrapper can drive uo_out only (we keep uio unused after boot in this minimal wrapper).

    // Loader sampling: sample on rising edge of loader_clk (synchronized to chip clk)
    reg loader_clk_sync, loader_clk_sync_prev;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            loader_clk_sync <= 1'b0;
            loader_clk_sync_prev <= 1'b0;
            prog_wr_addr <= 5'd0;
            loader_write <= 1'b0;
            loader_data_in <= 8'd0;
        end else begin
            // simple synchronizer for loader_clk (ui_in[1] is asynchronous)
            loader_clk_sync_prev <= loader_clk_sync;
            loader_clk_sync <= loader_clk;

            loader_write <= 1'b0;
            if (boot_mode && (loader_clk_sync && !loader_clk_sync_prev)) begin
                // rising edge detected: sample uio
                loader_data_in <= uio;         // sample bus (assumes host drives uio)
                prog_mem[prog_wr_addr] <= uio; // write into program memory
                loader_write <= 1'b1;
                prog_wr_addr <= prog_wr_addr + 5'd1;
            end
            if (!boot_mode) begin
                prog_wr_addr <= 5'd0; // reset address when not booting
            end
        end
    end

    // Small program ROM view for CPU: read from prog_mem at PC
    reg [7:0] prog_read_data;
    always @(posedge clk) begin
        prog_read_data <= prog_mem[0]; // default
    end

    // Instantiate tiny8 core (modified to allow an internal small program ROM)
    // For minimal changes, we'll embed a tiny program fetch mux:
    wire [7:0] cpu_mem_din;
    reg  [7:0] cpu_mem_addr;
    reg        cpu_mem_rd;
    reg  [7:0] cpu_mem_dout;
    reg        cpu_mem_wr;
    wire       cpu_halted;

    // Simple program memory read logic: synchronous read on CPU fetch
    // Here we provide a single-cycle read from prog_mem when address < 32
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prog_read_data <= 8'd0;
        end else begin
            if (cpu_mem_rd) begin
                if (cpu_mem_addr[7:5] == 3'b000) begin
                    // addresses 0..31 map to on-chip program RAM
                    prog_read_data <= prog_mem[cpu_mem_addr[4:0]];
                end else begin
                    prog_read_data <= 8'h00; // default (could map to I/O space)
                end
            end
        end
    end

    // Hook tiny8 core (core defined below or in separate file)
    // Core's interface: clk, rst_n, mem_addr, mem_din, mem_dout, mem_wr, mem_rd, halted
    tiny8 core (
        .clk(clk),
        .rst_n(rst_n & ~boot_mode), // hold core in reset while boot_mode=1 to allow programming
        .mem_addr(cpu_mem_addr),
        .mem_din(prog_read_data),
        .mem_dout(cpu_mem_dout),
        .mem_wr(cpu_mem_wr),
        .mem_rd(cpu_mem_rd),
        .halted(cpu_halted)
    );

    // simple mapping: core writes to mem_addr>=0x80 are mapped to uo_out (MMIO)
    reg [7:0] uo_reg;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            uo_reg <= 8'd0;
        end else begin
            if (cpu_mem_wr) begin
                if (cpu_mem_addr[7:5] == 3'b100) begin // 0x80..0x9F -> mmio out
                    uo_reg <= cpu_mem_dout;
                end
                // additional MMIO mapping can go here
            end
        end
    end

    assign uo_out = uo_reg;

    // For simplicity this wrapper does not implement bi-directional uio drives after boot.
    // You can extend it to map uio[7:0] to memory-mapped IO or CPU bus.

endmodule
