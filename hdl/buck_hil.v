`default_nettype none

// ============================================================================
//  Buck HIL en Basys 3  (Artix-7 XC7A35T, reloj 100 MHz)
//  - Modelo en tiempo real del convertidor reductor: estados iL y vC
//  - Un paso del modelo = 16 ciclos de reloj (dt = 160 ns), un solo multiplicador
//  - La compuerta (gate) viene de un PWM interno (duty por UART) o de un pin
//    externo (gate_ext, Pmod JA pin 1) para cuando se conecte un microcontrolador
//  - Comandos por UART 115200 8N1:  A5 | addr | d3 d2 d1 d0   (escribe un registro)
//  - Telemetria por UART:           AA | iL(4B) | vC(4B) | XOR(8 bytes de datos)
//    iL, vC: enteros con signo, Q5.19  ->  valor = entero / 2^19
//  - Salidas a osciloscopio (Pmod JB, 3.3 V): JB1 gate, JB2 iL (0..2 A), JB3 vC AC,
//    JB4 sync. JB2 y JB3 son trenes de pulsos (sigma-delta) que se filtran con RC.
//  - Display de 7 segmentos: promedio de vC (V)
//  - Osciloscopio: buffer de 1024 muestras (iL, vC, gate), disparo por escritura
//    de DUTY/VIN/KG, volcado por UART:  CC | 1024 x 5 bytes | XOR
// ============================================================================

module uart_rx #(parameter CLKS_PER_BIT = 868) (
    input  wire       clk,
    input  wire       rx,
    output reg        valid = 1'b0,
    output reg  [7:0] data  = 8'd0
);
    reg [1:0] sync = 2'b11;
    always @(posedge clk) sync <= {sync[0], rx};
    wire rx_in = sync[1];

    localparam S_IDLE = 0, S_START = 1, S_DATA = 2, S_STOP = 3;
    reg [1:0]  state = S_IDLE;
    reg [15:0] cnt   = 16'd0;
    reg [2:0]  bitn  = 3'd0;
    reg [7:0]  shift = 8'd0;

    always @(posedge clk) begin
        valid <= 1'b0;
        case (state)
            S_IDLE:
                if (!rx_in) begin cnt <= 16'd0; state <= S_START; end
            S_START:
                if (cnt == CLKS_PER_BIT/2 - 1) begin
                    cnt <= 16'd0;
                    if (!rx_in) begin bitn <= 3'd0; state <= S_DATA; end
                    else state <= S_IDLE;
                end else cnt <= cnt + 16'd1;
            S_DATA:
                if (cnt == CLKS_PER_BIT - 1) begin
                    cnt   <= 16'd0;
                    shift <= {rx_in, shift[7:1]};
                    if (bitn == 3'd7) state <= S_STOP;
                    else bitn <= bitn + 3'd1;
                end else cnt <= cnt + 16'd1;
            S_STOP:
                if (cnt == CLKS_PER_BIT - 1) begin
                    cnt   <= 16'd0;
                    data  <= shift;
                    valid <= 1'b1;
                    state <= S_IDLE;
                end else cnt <= cnt + 16'd1;
        endcase
    end
endmodule

module uart_tx #(parameter CLKS_PER_BIT = 868) (
    input  wire       clk,
    input  wire       start,
    input  wire [7:0] data,
    output wire       tx,
    output wire       busy
);
    reg [9:0]  shift  = 10'h3FF;
    reg [3:0]  bitn   = 4'd0;
    reg [15:0] cnt    = 16'd0;
    reg        active = 1'b0;
    assign busy = active;
    assign tx   = active ? shift[0] : 1'b1;

    always @(posedge clk) begin
        if (!active) begin
            if (start) begin
                shift  <= {1'b1, data, 1'b0};
                active <= 1'b1;
                cnt    <= 16'd0;
                bitn   <= 4'd0;
            end
        end else if (cnt == CLKS_PER_BIT - 1) begin
            cnt   <= 16'd0;
            shift <= {1'b1, shift[9:1]};
            if (bitn == 4'd9) active <= 1'b0;
            else bitn <= bitn + 4'd1;
        end else cnt <= cnt + 16'd1;
    end
endmodule

module buck_hil (
    input  wire       clk,
    input  wire       rx,
    output wire       tx,
    input  wire       gate_ext,
    output wire [2:0] led,
    output wire [3:0] jb,        // Pmod JB para osciloscopio: gate, iL, vC (AC), sync
    output reg  [6:0] seg,       // display 7 segmentos, activo en bajo (CA..CG)
    output reg        dp,        // punto decimal, activo en bajo
    output reg  [3:0] an         // seleccion de digito, activo en bajo
);
    localparam W = 25;                 // ancho de los estados (Q5.19)

    // ------------------------------------------------------------------
    //  UART
    // ------------------------------------------------------------------
    wire       rx_valid;
    wire [7:0] rx_data;
    uart_rx #(.CLKS_PER_BIT(868)) u_rx (.clk(clk), .rx(rx), .valid(rx_valid), .data(rx_data));

    // Dos emisores comparten la UART: telemetria (t) y volcado del osciloscopio (d)
    reg        ts_t = 1'b0, ts_d = 1'b0;
    reg  [7:0] bt   = 8'd0, bd   = 8'd0;
    wire       tx_start = ts_t | ts_d;
    wire [7:0] tx_byte  = ts_d ? bd : bt;
    wire       tx_busy;
    uart_tx #(.CLKS_PER_BIT(868)) u_tx (.clk(clk), .start(tx_start), .data(tx_byte),
                                        .tx(tx), .busy(tx_busy));

    // ------------------------------------------------------------------
    //  Decodificador de comandos:  A5 | addr | d3 d2 d1 d0
    // ------------------------------------------------------------------
    reg [2:0]  p_idx   = 3'd0;
    reg [7:0]  p_addr  = 8'd0;
    reg [23:0] p_data  = 24'd0;
    reg        wr_en   = 1'b0;
    reg [7:0]  wr_addr = 8'd0;
    reg [31:0] wr_data = 32'd0;

    always @(posedge clk) begin
        wr_en <= 1'b0;
        if (rx_valid) begin
            case (p_idx)
                3'd0: if (rx_data == 8'hA5) p_idx <= 3'd1;
                3'd1: begin p_addr <= rx_data; p_idx <= 3'd2; end
                3'd2: begin p_data[23:16] <= rx_data; p_idx <= 3'd3; end
                3'd3: begin p_data[15:8]  <= rx_data; p_idx <= 3'd4; end
                3'd4: begin p_data[7:0]   <= rx_data; p_idx <= 3'd5; end
                default: begin                      // ultimo byte (d0)
                    wr_addr <= p_addr;
                    wr_data <= {p_data, rx_data};
                    wr_en   <= 1'b1;
                    p_idx   <= 3'd0;
                end
            endcase
        end
    end

    // ------------------------------------------------------------------
    //  Registros
    //   0 CTRL   bit0 run, bit1 stream, bit2 compuerta externa, bit3 reset estados
    //   1 DUTY   ciclos de reloj en alto (0..PWM_PERIOD)
    //   2 VIN    Q5.19 con signo
    //   3 KL = dt/L         Q0.24 (max 131071)
    //   4 KR = dt*rL/L      Q0.24
    //   5 KC = dt/C         Q0.24
    //   6 KG = dt/(R*C)     Q0.24
    //   7 STREAM_PERIOD     en unidades de 10 us (min recomendado 100 = 1 ms)
    //   8 PWM_PERIOD        en ciclos de reloj (multiplo de 16)
    // ------------------------------------------------------------------
    reg run       = 1'b0;
    reg stream_en = 1'b0;
    reg ext_sel   = 1'b0;
    reg rst_state = 1'b0;
    reg [15:0] duty       = 16'd0;
    reg signed [W-1:0] vin_r = 25'sd6291456;        // 12.0 V
    reg [16:0] kL = 17'd57114;                       // L=47uH
    reg [16:0] kR = 17'd2856;                        // rL=50mohm
    reg [16:0] kC = 17'd26844;                       // C=100uF
    reg [16:0] kG = 17'd5369;                        // R=5 ohm
    reg [15:0] stream_period = 16'd200;              // 2 ms
    reg [15:0] pwm_period    = 16'd1008;             // 99.2 kHz
    //   9 CAP_DECIM   ventanas (160 ns) entre muestras del osciloscopio (>=1)
    //  10 CAP_CTRL    bit0 armar, bit1 esperar evento (escritura a DUTY/VIN/KG),
    //                 bit2 volcar por UART al terminar
    reg [15:0] cap_decim = 16'd4;
    reg        arm_p = 1'b0, wait_r = 1'b0, dumpw_p = 1'b0;

    always @(posedge clk) begin
        arm_p <= 1'b0;
        if (wr_en) begin
            case (wr_addr)
                8'd0: begin
                    run       <= wr_data[0];
                    stream_en <= wr_data[1];
                    ext_sel   <= wr_data[2];
                    rst_state <= wr_data[3];
                end
                8'd1: duty          <= wr_data[15:0];
                8'd2: vin_r         <= wr_data[W-1:0];
                8'd3: kL            <= wr_data[16:0];
                8'd4: kR            <= wr_data[16:0];
                8'd5: kC            <= wr_data[16:0];
                8'd6: kG            <= wr_data[16:0];
                8'd7: stream_period <= wr_data[15:0];
                8'd8: pwm_period    <= wr_data[15:0];
                8'd9: cap_decim     <= wr_data[15:0];
                8'd10: begin
                    arm_p   <= wr_data[0];
                    wait_r  <= wr_data[1];
                    dumpw_p <= wr_data[2];
                end
                default: ;
            endcase
        end
    end

    // ------------------------------------------------------------------
    //  Compuerta: PWM interno o pin externo
    // ------------------------------------------------------------------
    reg [15:0] pwm_cnt = 16'd0;
    always @(posedge clk) begin
        if (pwm_cnt >= pwm_period - 16'd1) pwm_cnt <= 16'd0;
        else pwm_cnt <= pwm_cnt + 16'd1;
    end
    wire gate_int = (pwm_cnt < duty);

    reg [1:0] ext_sync = 2'b00;
    always @(posedge clk) ext_sync <= {ext_sync[0], gate_ext};

    wire gate = ext_sel ? ext_sync[1] : gate_int;

    // ------------------------------------------------------------------
    //  Multiplicador compartido (25 x 18 con signo) y redondeo
    // ------------------------------------------------------------------
    reg  signed [W-1:0]  opA   = 25'sd0;
    reg  signed [17:0]   opB   = 18'sd0;
    reg  signed [W+17:0] prodr = 43'sd0;
    wire signed [W+17:0] prod  = opA * opB;
    always @(posedge clk) prodr <= prod;

    function signed [W-1:0] rsh;                     // (p + 2^23) >>> 24
        input signed [W+17:0] p;
        reg   signed [W+17:0] t;
        begin
            t   = p + 43'sd8388608;
            rsh = t >>> 24;
        end
    endfunction

    // ------------------------------------------------------------------
    //  Modelo del buck: una ventana de 16 ciclos por paso
    // ------------------------------------------------------------------
    reg signed [W-1:0] iL = 25'sd0;
    reg signed [W-1:0] vC = 25'sd0;
    reg signed [W-1:0] vin_eff  = 25'sd0;
    reg                gate_any = 1'b0;
    reg signed [W+3:0] vin_sum  = 29'sd0;
    reg                any_acc  = 1'b0;
    reg [3:0]          s        = 4'd0;

    reg signed [W-1:0] dL  = 25'sd0;
    reg signed [W-1:0] dR  = 25'sd0;
    reg signed [W-1:0] dG  = 25'sd0;
    reg signed [W-1:0] dC  = 25'sd0;
    reg signed [W-1:0] iLs = 25'sd0;

    wire signed [W+3:0] vin_ext = vin_r;             // extension de signo
    wire signed [W+3:0] vin_tot = vin_sum + (gate ? vin_ext : 29'sd0);

    always @(posedge clk) begin
        s <= s + 4'd1;                               // 15 -> 0 por desborde

        // --- promedio de la compuerta durante la ventana ---
        if (s == 4'd15) begin
            vin_eff  <= vin_tot >>> 4;
            gate_any <= any_acc | gate;
            vin_sum  <= 29'sd0;
            any_acc  <= 1'b0;
        end else if (gate) begin
            vin_sum <= vin_sum + vin_ext;
            any_acc <= 1'b1;
        end

        // --- calculo de un paso (datos de la ventana anterior) ---
        case (s)
            4'd0:  begin opA <= vin_eff - vC; opB <= {1'b0, kL}; end
            4'd3:  begin dL <= rsh(prodr);    opA <= iL;         opB <= {1'b0, kR}; end
            4'd6:  begin dR <= rsh(prodr);    opA <= vC;         opB <= {1'b0, kG}; end
            4'd9:  begin dG <= rsh(prodr);    iLs <= iL + dL - dR; end
            4'd10: if (run) iL <= ((!gate_any) && iLs[W-1]) ? 25'sd0 : iLs;
            4'd11: begin opA <= iL;           opB <= {1'b0, kC}; end
            4'd14: dC <= rsh(prodr);
            4'd15: if (run) vC <= vC + dC - dG;
            default: ;
        endcase

        if (rst_state) begin
            iL <= 25'sd0;
            vC <= 25'sd0;
        end
    end

    // ------------------------------------------------------------------
    //  Telemetria:  AA | iL(4) | vC(4) | XOR
    // ------------------------------------------------------------------
    reg [9:0]  t10_cnt = 10'd0;
    reg [15:0] str_cnt = 16'd0;
    reg        str_req = 1'b0;

    reg        sending = 1'b0;
    reg [3:0]  pidx    = 4'd0;
    reg [31:0] iL_s    = 32'd0;
    reg [31:0] vC_s    = 32'd0;

    wire [7:0] chk = iL_s[31:24] ^ iL_s[23:16] ^ iL_s[15:8] ^ iL_s[7:0]
                   ^ vC_s[31:24] ^ vC_s[23:16] ^ vC_s[15:8] ^ vC_s[7:0];

    reg [7:0] pkt_byte;
    always @(*) begin
        case (pidx)
            4'd0:    pkt_byte = 8'hAA;
            4'd1:    pkt_byte = iL_s[31:24];
            4'd2:    pkt_byte = iL_s[23:16];
            4'd3:    pkt_byte = iL_s[15:8];
            4'd4:    pkt_byte = iL_s[7:0];
            4'd5:    pkt_byte = vC_s[31:24];
            4'd6:    pkt_byte = vC_s[23:16];
            4'd7:    pkt_byte = vC_s[15:8];
            4'd8:    pkt_byte = vC_s[7:0];
            default: pkt_byte = chk;
        endcase
    end

    reg dump_pending = 1'b0;     // definido en el bloque del volcado
    reg dumping      = 1'b0;

    always @(posedge clk) begin
        ts_t <= 1'b0;

        // temporizador: un tick cada 10 us (1000 ciclos)
        if (t10_cnt == 10'd999) begin
            t10_cnt <= 10'd0;
            if (str_cnt >= stream_period - 16'd1) begin
                str_cnt <= 16'd0;
                if (stream_en) str_req <= 1'b1;
            end else str_cnt <= str_cnt + 16'd1;
        end else t10_cnt <= t10_cnt + 10'd1;

        if (!sending) begin
            // captura coherente: justo al inicio de una ventana del modelo
            if (str_req && s == 4'd0 && !dump_pending && !dumping) begin
                iL_s    <= {{(32-W){iL[W-1]}}, iL};
                vC_s    <= {{(32-W){vC[W-1]}}, vC};
                str_req <= 1'b0;
                sending <= 1'b1;
                pidx    <= 4'd0;
            end
        end else if (!tx_busy && !tx_start) begin
            if (pidx == 4'd10) sending <= 1'b0;
            else begin
                bt   <= pkt_byte;
                ts_t <= 1'b1;
                pidx <= pidx + 4'd1;
            end
        end
    end

    // ------------------------------------------------------------------
    //  Osciloscopio: buffer circular de 1024 muestras (BRAM), 33 bits:
    //    {iL[24:9], vC[24:9], gate}   -> 16 bits = bits 24..9 del Q5.19
    //  Pre-disparo: 128 muestras; post-disparo: 896 muestras.
    // ------------------------------------------------------------------
    localparam C_IDLE = 2'd0, C_ARMED = 2'd1, C_POST = 2'd2, C_DONE = 2'd3;
    localparam [9:0] POSTN = 10'd895;                 // muestras post-disparo = POSTN+1

    reg [1:0]  cap_st    = C_IDLE;
    reg        trig_flag = 1'b0;
    reg [15:0] dec_cnt   = 16'd0;
    reg [9:0]  post_cnt  = 10'd0;
    reg        cap_we    = 1'b0;
    reg [32:0] cap_word  = 33'd0;
    reg [9:0]  wr_ptr    = 10'd0;

    // evento de disparo: escritura de DUTY, VIN o KG por UART
    wire ev = wr_en && (wr_addr == 8'd1 || wr_addr == 8'd2 || wr_addr == 8'd6);

    always @(posedge clk) begin
        cap_we <= 1'b0;
        if (arm_p) begin
            cap_st    <= C_ARMED;
            trig_flag <= 1'b0;
        end else begin
            if (ev && cap_st == C_ARMED) trig_flag <= 1'b1;
            if (s == 4'd0) begin
                if (cap_decim <= 16'd1 || dec_cnt >= cap_decim - 16'd1) begin
                    dec_cnt <= 16'd0;
                    if (cap_st == C_ARMED || cap_st == C_POST) begin
                        cap_we   <= 1'b1;
                        cap_word <= {iL[W-1:W-16], vC[W-1:W-16], gate};
                        if (cap_st == C_ARMED) begin
                            if (trig_flag || !wait_r) begin
                                cap_st   <= C_POST;
                                post_cnt <= 10'd0;
                            end
                        end else begin
                            post_cnt <= post_cnt + 10'd1;
                            if (post_cnt == POSTN) cap_st <= C_DONE;
                        end
                    end
                end else dec_cnt <= dec_cnt + 16'd1;
            end
        end
    end

    reg [32:0] mem [0:1023];
    reg [32:0] rd_data = 33'd0;
    reg [9:0]  rd_addr = 10'd0;
    always @(posedge clk) begin
        if (cap_we) begin
            mem[wr_ptr] <= cap_word;
            wr_ptr      <= wr_ptr + 10'd1;
        end
        rd_data <= mem[rd_addr];
    end

    // ------------------------------------------------------------------
    //  Volcado por UART:  CC | 1024 x (iL16, vC16, gate) = 5 bytes | XOR
    //  (empieza en la muestra mas antigua; el disparo cae en el indice 128)
    // ------------------------------------------------------------------
    localparam D_IDLE = 3'd0, D_HDR = 3'd1, D_WAIT = 3'd2, D_LATCH = 3'd3,
               D_SEND = 3'd4, D_CHK = 3'd5;
    reg [2:0]  dstate   = D_IDLE;
    reg [10:0] rd_count = 11'd0;
    reg [2:0]  bidx     = 3'd0;
    reg [7:0]  dchk     = 8'd0;
    reg [32:0] rd_word  = 33'd0;

    reg [7:0] dbyte;
    always @(*) begin
        case (bidx)
            3'd0:    dbyte = rd_word[32:25];
            3'd1:    dbyte = rd_word[24:17];
            3'd2:    dbyte = rd_word[16:9];
            3'd3:    dbyte = rd_word[8:1];
            default: dbyte = {7'd0, rd_word[0]};
        endcase
    end

    wire tx_free = !tx_busy && !tx_start;

    always @(posedge clk) begin
        ts_d <= 1'b0;
        if (arm_p && dumpw_p) dump_pending <= 1'b1;
        case (dstate)
            D_IDLE:
                if (dump_pending && cap_st == C_DONE && !cap_we && !sending) begin
                    dump_pending <= 1'b0;
                    dumping      <= 1'b1;
                    rd_addr      <= wr_ptr;          // muestra mas antigua
                    rd_count     <= 11'd0;
                    dchk         <= 8'd0;
                    bidx         <= 3'd0;
                    dstate       <= D_HDR;
                end
            D_HDR:
                if (tx_free) begin
                    bd     <= 8'hCC;
                    ts_d   <= 1'b1;
                    dstate <= D_WAIT;
                end
            D_WAIT:  dstate <= D_LATCH;              // la BRAM tarda un ciclo en responder
            D_LATCH: begin
                rd_word <= rd_data;
                bidx    <= 3'd0;
                dstate  <= D_SEND;
            end
            D_SEND:
                if (tx_free) begin
                    bd   <= dbyte;
                    ts_d <= 1'b1;
                    dchk <= dchk ^ dbyte;
                    if (bidx == 3'd4) begin
                        if (rd_count == 11'd1023) dstate <= D_CHK;
                        else begin
                            rd_count <= rd_count + 11'd1;
                            rd_addr  <= rd_addr + 10'd1;
                            dstate   <= D_WAIT;
                        end
                    end else bidx <= bidx + 3'd1;
                end
            D_CHK:
                if (tx_free) begin
                    bd      <= dchk;
                    ts_d    <= 1'b1;
                    dumping <= 1'b0;
                    dstate  <= D_IDLE;
                end
            default: dstate <= D_IDLE;
        endcase
    end

    // ------------------------------------------------------------------
    //  Display: promedio de vC (filtro exponencial, tau ~ 10 ms)
    //    vC < 10 V  -> "d.ddd"   (mV)
    //    vC >= 10 V -> "dd.dd"   (cV)
    // ------------------------------------------------------------------
    reg signed [37:0] avg_ext = 38'sd0;               // vC con 12 bits fraccionarios extra
    wire signed [37:0] vC_ext = {{13{vC[W-1]}}, vC} <<< 12;
    wire signed [37:0] avg_diff = vC_ext - avg_ext;

    always @(posedge clk)
        if (s == 4'd0) avg_ext <= avg_ext + (avg_diff >>> 16);

    wire [23:0] u = avg_ext[37] ? 24'd0 : avg_ext[35:12];   // voltios en Q5.19, sin signo

    reg [33:0] mv_full = 34'd0, cv_full = 34'd0;
    reg [13:0] mv_r = 14'd0, cv_r = 14'd0;
    always @(posedge clk) begin
        mv_full <= ({10'd0, u} << 10) - ({10'd0, u} << 4) - ({10'd0, u} << 3);   // u*1000
        cv_full <= ({10'd0, u} << 6) + ({10'd0, u} << 5) + ({10'd0, u} << 2);    // u*100
        mv_r    <= (mv_full + 34'd262144) >> 19;
        cv_r    <= (cv_full + 34'd262144) >> 19;
    end

    // binario -> BCD (double dabble) cada ~10 ms
    function [3:0] adj;
        input [3:0] n;
        adj = (n >= 4'd5) ? n + 4'd3 : n;
    endfunction

    reg [19:0] disp_cnt = 20'd0;
    reg [13:0] dd_bin   = 14'd0;
    reg [15:0] dd_bcd   = 16'd0;
    reg [3:0]  dd_n     = 4'd0;
    reg        dd_busy  = 1'b0;
    reg        dd_big   = 1'b0;
    reg [15:0] digits   = 16'd0;
    reg        big_r    = 1'b0;

    wire [15:0] dd_adj  = {adj(dd_bcd[15:12]), adj(dd_bcd[11:8]), adj(dd_bcd[7:4]), adj(dd_bcd[3:0])};
    wire [29:0] dd_next = {dd_adj, dd_bin} << 1;

    always @(posedge clk) begin
        disp_cnt <= disp_cnt + 20'd1;
        if (disp_cnt == 20'd0) begin
            dd_big  <= (mv_r >= 14'd10000);
            dd_bin  <= (mv_r >= 14'd10000) ? cv_r : mv_r;
            dd_bcd  <= 16'd0;
            dd_n    <= 4'd0;
            dd_busy <= 1'b1;
        end else if (dd_busy) begin
            dd_n <= dd_n + 4'd1;
            if (dd_n == 4'd13) begin
                digits  <= dd_next[29:14];
                big_r   <= dd_big;
                dd_busy <= 1'b0;
            end else begin
                dd_bcd <= dd_next[29:14];
                dd_bin <= dd_next[13:0];
            end
        end
    end

    // multiplexado de 4 digitos (~760 Hz por digito)
    wire [1:0] didx = disp_cnt[16:15];
    reg  [3:0] nib;
    always @(*) begin
        case (didx)
            2'd0:    nib = digits[3:0];
            2'd1:    nib = digits[7:4];
            2'd2:    nib = digits[11:8];
            default: nib = digits[15:12];
        endcase
    end

    always @(*) begin
        case (nib)                                   // {g,f,e,d,c,b,a}, activo en bajo
            4'd0:    seg = 7'b1000000;
            4'd1:    seg = 7'b1111001;
            4'd2:    seg = 7'b0100100;
            4'd3:    seg = 7'b0110000;
            4'd4:    seg = 7'b0011001;
            4'd5:    seg = 7'b0010010;
            4'd6:    seg = 7'b0000010;
            4'd7:    seg = 7'b1111000;
            4'd8:    seg = 7'b0000000;
            4'd9:    seg = 7'b0010000;
            default: seg = 7'b1111111;
        endcase
        an = ~(4'b0001 << didx);
        dp = ~(big_r ? (didx == 2'd2) : (didx == 2'd3));
    end

    // ------------------------------------------------------------------
    //  Salidas para osciloscopio real (Pmod JB)
    //    jb[0] = gate
    //    jb[1] = iL      sigma-delta de 1 bit + filtro RC externo: 0 A -> 0 V, 2 A -> 3.3 V
    //    jb[2] = vC AC   sigma-delta de 1 bit + filtro RC: 1.65 V + 106 V/V * (vC - promedio)
    //    jb[3] = sync    pulso de 160 ns al inicio de cada periodo del PWM interno
    // ------------------------------------------------------------------
    reg [15:0] sc_il = 16'd0;
    reg [15:0] sc_vc = 16'd32768;
    wire signed [37:0] vc_sh   = avg_diff >>> 10;
    wire signed [38:0] vc_code = 39'sd32768 + vc_sh;

    always @(posedge clk) begin
        if (iL[W-1])            sc_il <= 16'd0;
        else if (|iL[W-2:20])   sc_il <= 16'hFFFF;
        else                    sc_il <= iL[19:4];

        if (vc_code[38])        sc_vc <= 16'd0;
        else if (|vc_code[37:16]) sc_vc <= 16'hFFFF;
        else                    sc_vc <= vc_code[15:0];
    end

    reg [16:0] sd_i = 17'd0, sd_v = 17'd0;
    always @(posedge clk) begin
        sd_i <= {1'b0, sd_i[15:0]} + {1'b0, sc_il};
        sd_v <= {1'b0, sd_v[15:0]} + {1'b0, sc_vc};
    end
    assign jb = {(pwm_cnt < 16'd16), sd_v[16], sd_i[16], gate};

    assign led = {stream_en, run, gate};
endmodule
