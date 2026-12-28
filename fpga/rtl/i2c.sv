
module i2c #(parameter int Q = 30)(          // a quarter of one bit: 30 clocks = 2.5 us -> 100 kHz
  input  logic        clk, rst,
  input  logic        go,                    // 1 pulse starts one transfer
  input  logic        wr,                    // 1 = write a byte, 0 = read a byte
  input  logic        chip,                  // 0 = memory FM24CL64B, 1 = clock DS3231
  input  logic [12:0] addr,                  // which byte inside the chip
  input  logic [7:0]  wdata,
  output logic [7:0]  rdata,
  output logic        busy,                  // 1 while working
  output logic        ok,                    // after a transfer: 1 = the chip answered every byte
  output logic        scl_low, sda_low,      // 1 = pull the wire to ground, 0 = let it go
  input  logic        sda_in                 // what is really on the SDA wire
);
  typedef enum logic [2:0] {FREE, IDLE, START, BYTE, STOP} state_t;
  state_t st;
  logic [6:0]  t;                            // clocks inside a quarter
  logic [1:0]  q;                            // quarter: 0,1 = SCL low   2,3 = SCL high
  logic [3:0]  n, nxt, m;                    // which byte of the message
  logic [3:0]  bitn;                         // which bit, 8 = the chip's answer (ACK)
  logic [8:0]  tx, rx;                       // 8 bits + answer
  logic [1:0]  sync;
  logic        clean, w, c;                  // clean = we are only tidying the bus
  logic [12:0] a;
  logic [7:0]  d, b, a_high, a_low;
  logic [6:0]  dev;

  // message:  0 chip name  1 address high (memory only)  2 address low  3 data
  // a read goes 0 1 2, then START again, 4 chip name, 5 data from the chip
  assign dev = c ? 7'h68 : 7'h50;
  assign a_high = {3'b0, a[12:8]};
  assign a_low  = a[7:0];
  assign nxt = (n == 0 && c) ? 4'd2 : n + 4'd1;     // the clock chip has no address high
  assign m   = (st == START) ? n : nxt;
  always_comb
    case (m)
      4'd0:    b = {dev, 1'b0};              // last bit 0 = write
      4'd1:    b = a_high;
      4'd2:    b = a_low;
      4'd3:    b = d;
      4'd4:    b = {dev, 1'b1};              // last bit 1 = read
      default: b = 8'hFF;                    // let the wire go: the chip talks
    endcase

  assign busy = (st != IDLE);

  always_ff @(posedge clk) begin
    sync <= {sync[0], sda_in};
    if (rst) begin
      st <= FREE; t <= 0; q <= 0; n <= 0; clean <= 1; ok <= 0;
    end
    else if (st == IDLE) begin
      if (go) begin
        w <= wr; c <= chip; a <= addr; d <= wdata;
        ok <= 1; n <= 0; t <= 0; q <= 0; st <= START;
      end
    end
    else if (t != 7'(Q - 1)) t <= t + 7'd1;
    else begin
      t <= 0;
      q <= q + 2'd1;
      if (q == 2) rx <= {rx[7:0], sync[1]};  // read the wire while SCL is high
      if (q == 3)
        case (st)
          FREE:                              // after power-up: is a chip holding SDA low?
            if (rx[0] || n == 9) begin n <= 0; st <= START; end
            else n <= n + 4'd1;              // yes: give it one more clock
          START:
            if (clean) st <= STOP;
            else begin tx <= {b, 1'b1}; bitn <= 0; st <= BYTE; end
          BYTE:
            if (bitn != 8) begin tx <= {tx[7:0], 1'b1}; bitn <= bitn + 4'd1; end
            else if (n == 5) begin rdata <= rx[8:1]; st <= STOP; end
            else if (rx[0])  begin ok <= 0; st <= STOP; end          // no answer: give up
            else if (n == 3) st <= STOP;
            else if (n == 2 && !w) begin n <= 4'd4; st <= START; end // read: START again
            else begin n <= nxt; tx <= {b, 1'b1}; bitn <= 0; end
          default: begin st <= IDLE; clean <= 0; end                 // STOP is over
        endcase
    end
  end

  always_ff @(posedge clk) begin             // the two wires, from flip-flops so they never glitch
    scl_low <= 0;
    if (rst) sda_low <= 0;
    else case (st)
      FREE:    begin scl_low <= (n != 0) && (q < 2); sda_low <= 0; end
      START:   begin scl_low <= (n == 4) && (q < 2); sda_low <= (q == 3); end
      BYTE:    begin scl_low <= (q < 2); if (q != 0) sda_low <= !tx[8]; end
      STOP:    begin scl_low <= (q < 2); if (q != 0) sda_low <= (q != 3); end
      default: sda_low <= 0;
    endcase
    if (rst) scl_low <= 0;
  end
endmodule
