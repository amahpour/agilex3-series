// console.sv - the terminal side: prints the stories and reads what you type.
//
// Printing. The engine drops each token into a FIFO deep enough for a whole
// story, so it never waits for the (slow) JTAG link. The console drains the
// FIFO, looks up each token's bytes in a table and writes them to the JTAG UART
// one at a time, checking that it has room first. After the story it prints
// the speed the way llama2.c does ("achieved tok/s: N"), then "Prompt: ".
//
// Typing. At "Prompt: " you can type up to 62 characters. Each one is echoed
// back (juart-terminal doesn't show what you type) and handed to the
// tokenizer; Backspace takes one off, and Enter starts a story from the line.
// Arrow keys and the like send escape sequences; those are skipped.
// KEY0 starts a story from one of the 512 prompts in ROM instead, and the
// console prints that prompt's text after "Prompt: ". Either way the story is
// then printed from its first token, so it starts with the prompt, the way
// llama2.c prints it.
//
// The console is also what starts the engine, so that a key and the button
// can never both start a story: it starts one only while it sits at "Prompt: ".
`default_nettype none

module console #(
    parameter MEM = "mem/",
    parameter int CLK_HZ = 100_000_000
) (
    input  wire         clk,
    input  wire         rst,
    // what starts a story
    input  wire         auto_go,        // pulse: the story at power-up, from prompt 0
    input  wire         key_go,         // pulse: KEY0 went down
    input  wire  [8:0]  rnd,            // a free-running count: KEY0's prompt
    // the engine
    output logic        start,          // pulse: write a story ...
    output logic [8:0]  psel,           // ... from prompt psel in ROM ...
    output logic        typed,          // ... or from the typed prompt
    input  wire         eng_busy,
    input  wire         tok_valid,
    input  wire  [8:0]  tok_id,
    input  wire         tok_after_bos,
    input  wire         tok_prompt,     // token came from the prompt
    input  wire         story_done,     // pulse
    input  wire  [8:0]  ntok,
    input  wire  [31:0] ncycles,
    output wire         busy,           // a story is under way: not waiting at "Prompt: "
    // the tokenizer
    output logic        tz_clear,
    output logic        tz_put,
    output logic        tz_back,
    output logic        tz_go,
    output logic [7:0]  tz_ch,
    input  wire         tz_busy,
    // JTAG UART (Avalon-MM)
    output logic        av_chipselect,
    output logic        av_address,
    output logic        av_read_n,
    output logic        av_write_n,
    output logic [31:0] av_writedata,
    input  wire  [31:0] av_readdata,
    input  wire         av_waitrequest
);
    localparam int MAXCHARS = 62;  // fits the tokenizer: BOS, a space and 62 tokens

    // ---------------------------------------------------------- token FIFO
    (* ramstyle = "M20K, no_rw_check" *) logic [10:0] fifo[0:511];
    logic [8:0] wp, rp, rp0;
    logic [10:0] fifo_q;
    always_ff @(posedge clk)
        if (tok_valid) fifo[wp] <= {tok_prompt, tok_after_bos, tok_id};
    always_ff @(posedge clk)
        fifo_q <= fifo[rp];
    wire fifo_empty = wp == rp;

    // ---------------------------------------------------------- tables
    logic [12:0] ts_addr;
    logic [7:0]  ts_q;
    rom2 #(.W(8), .D(8192), .FILE({MEM, "tokstr.hex"})) u_ts (.clk(clk), .addr(ts_addr), .q(ts_q));

    // fixed text: "\nPrompt: " (bytes 0-8); the closing message (9-97), whose first
    // byte also ends a prompt line and echoes Enter, and which ends with the next
    // "\nPrompt: "; Backspace's echo, back-space-back (98-100). Bytes 1-4 stand
    // for the four numbers.
    localparam int MSGLEN = 101;
    localparam logic [8*MSGLEN-1:0] MSG = {"\nPrompt: \n\nachieved tok/s: \001\n(\002 tokens in \003 clock cycles at ",
                                           "100 MHz, \004 cycles per token)\n\nPrompt: \010 \010"};

    // ---------------------------------------------------------- divider
    // 64 / 32 bit restoring divider, one quotient bit per clock
    logic        dv_start, dv_busy;
    logic [63:0] dv_n, dv_q;
    logic [31:0] dv_d;
    logic [32:0] dv_r;
    logic [6:0]  dv_i;
    always_ff @(posedge clk) begin
        if (dv_start) begin
            dv_q <= dv_n;
            dv_r <= 33'd0;
            dv_i <= 7'd64;
            dv_busy <= 1'b1;
        end else if (dv_busy) begin
            logic [32:0] t;
            t = {dv_r[31:0], dv_q[63]};
            if (t >= {1'b0, dv_d}) begin
                dv_r <= t - {1'b0, dv_d};
                dv_q <= {dv_q[62:0], 1'b1};
            end else begin
                dv_r <= t;
                dv_q <= {dv_q[62:0], 1'b0};
            end
            dv_i <= dv_i - 7'd1;
            if (dv_i == 7'd1) dv_busy <= 1'b0;
        end
        if (rst) dv_busy <= 1'b0;
    end

    // ---------------------------------------------------------- sequencer
    typedef enum logic [4:0] {
        S_IDLE, S_FIFO, S_FIFO2, S_TOK, S_TOKW, S_TOKB,
        S_DIV1, S_DIV1W, S_DIV2, S_DIV2W, S_MSG, S_NUM, S_DIGIT, S_DIGITW, S_PUTNUM,
        S_PUT, S_RDCTL, S_WRDATA, S_REWIND, S_EDIT, S_POLL, S_POLLW, S_KEY, S_TZW
    } state_t;
    state_t      st, ret, mret;
    // where the console is in a story: not started, printing the prompt line, printing the story
    typedef enum logic [1:0] { PM_NONE, PM_PROMPT, PM_STORY } pmode_t;
    pmode_t      pmode;
    logic [6:0]  mend;
    logic        after_bos, pending;
    logic        ed;                // at "Prompt: ": taking keys, and KEY0
    logic [5:0]  len;               // characters typed on the line
    logic        auto_req, key_req; // a story asked for, not started yet
    logic        label;             // print "\nPrompt: " again before a ROM prompt's text
    logic [7:0]  key;
    logic [1:0]  esc;               // in an escape sequence: 1 after ESC, 2 in ESC [ ..., 3 in ESC O x
    logic [8:0]  tok;
    logic [3:0]  c, wait_n;
    logic [7:0]  ch;
    logic [6:0]  mi;
    logic [31:0] num[1:4];
    logic [31:0] nv;
    logic [3:0]  ndig;
    logic [3:0]  digits[0:9];
    wire  [7:0]  mb = MSG[8*(MSGLEN-1-int'(mi))+:8];  // message byte mi

    assign busy = !ed;

    always_ff @(posedge clk) begin
        dv_start <= 1'b0;
        start <= 1'b0;
        tz_clear <= 1'b0;
        tz_put <= 1'b0;
        tz_back <= 1'b0;
        tz_go <= 1'b0;
        if (story_done) pending <= 1'b1;
        if (tok_valid) wp <= wp + 9'd1;
        if (auto_go) auto_req <= 1'b1;
        if (key_go && ed) key_req <= 1'b1;  // KEY0 counts only at "Prompt: "
        case (st)
            S_IDLE:
                if (!fifo_empty) st <= S_FIFO;
                else if (pending) begin
                    if (pmode == PM_PROMPT) begin  // the story ended inside its prompt
                        mi <= 7'd9; mend <= 7'd10; mret <= S_REWIND;
                        st <= S_MSG;
                    end else begin
                        pending <= 1'b0;
                        st <= S_DIV1;
                    end
                end else if (ed && !eng_busy) begin
                    if (auto_req || key_req) begin  // a prompt from ROM: 0 at power-up, else picked at random
                        start <= 1'b1;
                        psel <= auto_req ? 9'd0 : rnd;
                        typed <= 1'b0;
                        label <= len != 6'd0;  // something typed is on the line: start a new one
                        auto_req <= 1'b0;
                        key_req <= 1'b0;
                        ed <= 1'b0;
                    end else st <= S_POLL;  // any keys?
                end
            S_FIFO: st <= S_FIFO2;  // fifo_q is ready next clock
            S_FIFO2: begin
                {after_bos, tok} <= fifo_q[9:0];
                rp <= rp + 9'd1;
                c <= 4'd0;
                if (fifo_q[9] && pmode == PM_NONE) begin  // a story's first token
                    if (typed) begin  // the typed prompt is on the screen already
                        pmode <= PM_STORY;
                        st <= S_TOK;
                    end else begin  // print the prompt's tokens after "Prompt: " first
                        rp0 <= rp;
                        pmode <= PM_PROMPT;
                        if (label) begin
                            mi <= 7'd0; mend <= 7'd9; mret <= S_TOK;
                            st <= S_MSG;
                        end else st <= S_TOK;
                    end
                end else if (pmode == PM_PROMPT && !fifo_q[10]) begin
                    // the model's first token: end the prompt line, go back and print the story
                    mi <= 7'd9; mend <= 7'd10; mret <= S_REWIND;
                    st <= S_MSG;
                end else st <= S_TOK;
            end
            S_REWIND: begin
                rp <= rp0;
                pmode <= PM_STORY;
                st <= S_IDLE;
            end
            S_TOK: begin
                ts_addr <= {tok, c};
                wait_n <= 4'd3;
                st <= S_TOKW;
            end
            S_TOKW: begin
                wait_n <= wait_n - 4'd1;
                if (wait_n == 4'd1) st <= S_TOKB;
            end
            S_TOKB:
                if (ts_q == 8'd0) st <= S_IDLE;
                else begin
                    c <= c + 4'd1;
                    if (c == 4'd0 && after_bos && ts_q == " ") st <= S_TOK;  // llama2.c drops this space
                    else begin
                        ch <= ts_q;
                        ret <= S_TOK;
                        st <= S_PUT;
                    end
                end
            // tok/s = ntok * CLK_HZ / ncycles and cycles/token = ncycles / ntok
            S_DIV1: begin
                num[2] <= 32'(ntok);
                num[3] <= ncycles;
                dv_n <= 64'(ntok) * 64'(CLK_HZ);
                dv_d <= ncycles == 0 ? 32'd1 : ncycles;
                dv_start <= 1'b1;
                st <= S_DIV1W;
            end
            S_DIV1W:
                if (!dv_start && !dv_busy) begin
                    num[1] <= dv_q[31:0];
                    st <= S_DIV2;
                end
            S_DIV2: begin
                dv_n <= 64'(ncycles);
                dv_d <= ntok == 0 ? 32'd1 : 32'(ntok);
                dv_start <= 1'b1;
                st <= S_DIV2W;
            end
            S_DIV2W:
                if (!dv_start && !dv_busy) begin
                    num[4] <= dv_q[31:0];
                    mi <= 7'd9; mend <= 7'd98; mret <= S_EDIT;  // the speed, then "Prompt: "
                    st <= S_MSG;
                end
            S_EDIT: begin  // at "Prompt: " with an empty line
                pmode <= PM_NONE;
                esc <= 2'd0;
                ed <= 1'b1;
                len <= 6'd0;
                tz_clear <= 1'b1;
                st <= S_IDLE;
            end
            // ------------------------------------------------ keys
            S_POLL: begin
                av_chipselect <= 1'b1;
                av_address <= 1'b0;  // data register: bit 15 says a key came, bits 7:0 are the key
                av_read_n <= 1'b0;
                st <= S_POLLW;
            end
            S_POLLW:
                if (!av_waitrequest) begin
                    av_chipselect <= 1'b0;
                    av_read_n <= 1'b1;
                    key <= av_readdata[7:0];
                    st <= av_readdata[15] ? S_KEY : S_IDLE;
                end
            S_KEY:
                if (key == 8'h1b) begin  // ESC: an arrow key or the like is coming, skip it
                    esc <= 2'd1;
                    st <= S_IDLE;
                end else if (esc == 2'd1 && (key == "[" || key == "O")) begin
                    esc <= key == "[" ? 2'd2 : 2'd3;
                    st <= S_IDLE;
                end else if (esc == 2'd2) begin  // ESC [ ends with a byte from @ to ~
                    if (key >= 8'h40 && key <= 8'h7e) esc <= 2'd0;
                    st <= S_IDLE;
                end else if (esc == 2'd3) begin  // ESC O ends after one more byte
                    esc <= 2'd0;
                    st <= S_IDLE;
                end else if (key == 8'h0a || key == 8'h0d) begin  // Enter
                    esc <= 2'd0;
                    if (len == 6'd0) st <= S_IDLE;  // nothing typed yet
                    else begin
                        ed <= 1'b0;
                        key_req <= 1'b0;
                        tz_go <= 1'b1;
                        mi <= 7'd9; mend <= 7'd10; mret <= S_TZW;  // echo: a new line
                        st <= S_MSG;
                    end
                end else if (key == 8'h08 || key == 8'h7f) begin  // Backspace
                    esc <= 2'd0;
                    if (len == 6'd0) st <= S_IDLE;
                    else begin
                        len <= len - 6'd1;
                        tz_back <= 1'b1;
                        mi <= 7'd98; mend <= 7'd101; mret <= S_IDLE;  // echo: back, space, back
                        st <= S_MSG;
                    end
                end else if (key >= 8'h20 && key <= 8'h7e && len != 6'(MAXCHARS)) begin
                    esc <= 2'd0;
                    len <= len + 6'd1;
                    tz_put <= 1'b1;
                    tz_ch <= key;
                    ch <= key;  // echo it
                    ret <= S_IDLE;
                    st <= S_PUT;
                end else begin  // any other key, or the line is full: ignored
                    esc <= 2'd0;
                    st <= S_IDLE;
                end
            S_TZW:  // wait for the tokenizer, then start the story
                if (!tz_go && !tz_busy) begin
                    start <= 1'b1;
                    typed <= 1'b1;
                    st <= S_IDLE;
                end
            // ------------------------------------------------ text out
            S_MSG:
                if (mi == mend) st <= mret;
                else begin
                    ch <= mb;
                    mi <= mi + 7'd1;
                    if (mb >= 8'd1 && mb <= 8'd4) begin
                        nv <= num[mb[2:0]];
                        ndig <= 4'd0;
                        st <= S_DIGIT;
                    end else begin
                        ret <= S_MSG;
                        st <= S_PUT;
                    end
                end
            // number -> decimal digits, least significant first
            S_DIGIT: begin
                dv_n <= 64'(nv);
                dv_d <= 32'd10;
                dv_start <= 1'b1;
                st <= S_DIGITW;
            end
            S_DIGITW:
                if (!dv_start && !dv_busy) begin
                    digits[ndig] <= dv_r[3:0];
                    ndig <= ndig + 4'd1;
                    nv <= dv_q[31:0];
                    st <= dv_q == 64'd0 ? S_PUTNUM : S_DIGIT;
                end
            S_PUTNUM:
                if (ndig == 4'd0) st <= S_MSG;
                else begin
                    ch <= 8'h30 + 8'(digits[ndig-4'd1]);
                    ndig <= ndig - 4'd1;
                    ret <= S_PUTNUM;
                    st <= S_PUT;
                end
            // write ch to the UART once it has room
            S_PUT: begin
                av_chipselect <= 1'b1;
                av_address <= 1'b1;  // control register: write space in bits 31:16
                av_read_n <= 1'b0;
                st <= S_RDCTL;
            end
            S_RDCTL:
                if (!av_waitrequest) begin
                    av_read_n <= 1'b1;
                    if (av_readdata[31:16] == 16'd0) av_chipselect <= 1'b0;  // full: ask again
                    else begin
                        av_address <= 1'b0;
                        av_write_n <= 1'b0;
                        av_writedata <= {24'd0, ch};
                    end
                    st <= av_readdata[31:16] == 16'd0 ? S_PUT : S_WRDATA;
                end
            S_WRDATA:
                if (!av_waitrequest) begin
                    av_chipselect <= 1'b0;
                    av_write_n <= 1'b1;
                    st <= ret;
                end
            default: st <= S_IDLE;
        endcase
        if (rst) begin
            mi <= 7'd0; mend <= 7'd9; mret <= S_EDIT;  // print "\nPrompt: " and wait there
            st <= S_MSG;
            wp <= 9'd0;
            rp <= 9'd0;
            pending <= 1'b0;
            pmode <= PM_NONE;
            ed <= 1'b0;
            len <= 6'd0;
            esc <= 2'd0;
            auto_req <= 1'b0;
            key_req <= 1'b0;
            typed <= 1'b0;
            av_chipselect <= 1'b0;
            av_read_n <= 1'b1;
            av_write_n <= 1'b1;
        end
    end
endmodule

`default_nettype wire
