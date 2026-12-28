
module lazarus #(
  parameter int Q = 30, STEP = 48_000_000, GAP = 12_000,           // same settings as before
  parameter int HALF = 6, SHUT = 12_000, BOOT = 180_000, LIMIT = 1_200_000,
  parameter int WAITUP = 6_000_000,        // 0.5 s after power-up, so the other chips are awake
  parameter int QUART  = 3_000_000,        // 0.25 s: the unit of the blinked message
  parameter int LOOPS  = 888               // 555 s cycles in one slot, used only if the clock is dead
)(
  input  logic        CLK12M,
  output logic [23:0] CODE,
  output logic [25:0] RD,
  output logic [2:0]  MUX_A,
  output logic [3:0]  MUX_EN,
  inout  wire         SDA, SCL,
  input  logic        RTC_SQW, RF_NIRQ, RF_SDO,
  output logic        RF_NSEL, RF_SCLK, RF_SDI, RF_SDN
);
  logic clk;  assign clk = CLK12M;

  // ---- hold everything in reset for 0.5 s after power-up
  logic [22:0] timer = 0;                  // also times the blinking later
  logic        up = 0, rst;
  assign rst = !up;

  // ---- the five blocks
  logic        i_go, i_wr, i_chip, i_busy, i_ok, scl_low, sda_low;
  logic [12:0] i_addr;
  logic [7:0]  i_wdata, i_rdata;
  i2c #(.Q(Q)) bus (.clk, .rst, .go(i_go), .wr(i_wr), .chip(i_chip), .addr(i_addr), .wdata(i_wdata),
                    .rdata(i_rdata), .busy(i_busy), .ok(i_ok), .scl_low, .sda_low, .sda_in(SDA));
  assign SDA = sda_low ? 1'b0 : 1'bz;      // pull low or let go, never drive high
  assign SCL = scl_low ? 1'b0 : 1'bz;

  logic radio_on, on_air, radio_fail;
  spi #(.HALF(HALF), .SHUT(SHUT), .BOOT(BOOT), .LIMIT(LIMIT)) radio (.clk, .rst, .on(radio_on),
       .ready(on_air), .fail(radio_fail), .sdn(RF_SDN), .nsel(RF_NSEL), .sclk(RF_SCLK), .sdi(RF_SDI), .sdo(RF_SDO));

  logic r_go, r_busy;
  ring #(.STEP(STEP), .GAP(GAP)) reader (.clk, .rst, .go(r_go), .busy(r_busy), .rd(RD), .mux_a(MUX_A), .mux_en(MUX_EN));

  logic [7:0] as, bs;                      // what the two saved copies hold
  logic       ag, bg;                      // 1 = that copy matches its check number
  logic [7:0] clk_slot, w_slot, slot, d_data;
  logic [1:0] w_warn, d_addr;
  logic       use_clk, start, tick, d_wr;
  wake  waker (.a_slot(as), .b_slot(bs), .a_good(ag), .b_good(bg), .clk_ok(use_clk), .clk_slot, .slot(w_slot), .warn(w_warn));
  diary book  (.clk, .rst, .start, .wake_slot(w_slot), .tick, .a_slot(as), .b_slot(bs), .a_good(ag), .b_good(bg),
               .slot, .gates(CODE), .wr(d_wr), .wr_addr(d_addr), .wr_data(d_data));

  // ---- date -> slot.  The clock chip starts at 1 Jan of year 01 and "base" is the slot it started from
  logic [7:0] stat, date, month, year, base;       // stat = the clock chip's status byte
  logic       base_good, there, sane;              // there = the clock chip answered
  logic [6:0] dates [0:2047];                     // {real date, slots since 1 Jan}, one entry per month and date
  logic [6:0] entry;
  logic [8:0] total;
  localparam logic [95:0] LEN = {8'd31,8'd28,8'd31,8'd30,8'd31,8'd30,8'd31,8'd31,8'd30,8'd31,8'd30,8'd31};
  initial begin                                    // worked out by the tools, stored in memory blocks
    int m, d, before_m;
    for (m = 0; m < 2048; m++) dates[m] = 0;
    before_m = 0;
    for (m = 1; m <= 12; m++) begin
      for (d = 1; d <= 31; d++)
        if (d <= LEN[8*(12-m) +: 8])               // the chip counts in decimal digits, so split 10s and 1s
          dates[(m/10)*1024 + (m%10)*64 + (d/10)*16 + d%10] = 64 + (before_m + d - 1)*64/365;
      before_m = before_m + LEN[8*(12-m) +: 8];
    end
  end
  always_ff @(posedge clk) entry <= dates[{month[4:0], date[5:0]}];
  assign total    = 9'(base) + ((year == 8'h01) ? 9'(entry[5:0]) : 9'd63);
  assign clk_slot = (total > 9'd63) ? 8'd63 : total[7:0];
  assign sane     = there && !stat[7] && base_good && entry[6] && year != 0;

  // ---- the manager
  typedef enum logic [3:0] {MEM, CLOCK, LOOK, DECIDE, NEXT, PAUSE, SAVE, HEAD, AIR, SURVEY} state_t;
  (* fsm_encoding = "none" *) state_t st;
  logic       asked, done;                 // one I2C transfer: ask once, wait until it is over
  logic [3:0] n;
  logic [1:0] tries;
  logic       booted, mem_ok, bad, differ, lost, begun;   // begun = the diary was started before
  logic       fresh, rebase, note, pend;   // jobs waiting to be written to memory
  logic       to_b;
  logic [7:0] keep, died;                  // keep = last saved slot, died = last slot before power was lost
  logic [1:0] warn;
  logic [9:0] loops;
  logic [23:0] msg;                        // blinked message
  logic [4:0]  bitn;
  logic [3:0]  quarter;
  logic        need;                       // is write number n needed?

  logic [1:0] reg_no;  assign reg_no = n[1:0];
  logic match;                             // does this byte and the one before it add up to 255?
  assign match = (year + i_rdata == 8'd255);
  assign done = asked && !i_go && !i_busy;

  always_comb begin                        // what to ask the I2C block for
    i_wr = 0; i_chip = 0; i_addr = {9'd0, n}; i_wdata = 0; need = 0;
    if (st == CLOCK) begin
      i_chip = 1;
      case (reg_no) 0: i_addr = 13'h0F; 1: i_addr = 13'h04; 2: i_addr = 13'h05; default: i_addr = 13'h06; endcase
    end
    if (st == SAVE) begin
      i_wr = 1;
      case (n)
        0:  begin need = rebase; i_chip = 1; i_addr = 13'h06; i_wdata = 8'h01; end      // year 01
        1:  begin need = rebase; i_chip = 1; i_addr = 13'h05; i_wdata = 8'h01; end      // January
        2:  begin need = rebase; i_chip = 1; i_addr = 13'h04; i_wdata = 8'h01; end      // 1st
        3:  begin need = rebase; i_addr = 13'd4; i_wdata = base;           end
        4:  begin need = rebase; i_addr = 13'd5; i_wdata = 8'd255 - base;  end
        5:  begin need = fresh;  i_addr = 13'd2; end                                    // wipe old copy B
        6:  begin need = fresh;  i_addr = 13'd3; end
        7:  begin need = note;   i_addr = 13'd6; i_wdata = died;           end
        8:  begin need = note;   i_addr = 13'd7; i_wdata = {{3{~warn}}, warn}; end
        9:  begin need = pend;   i_addr = {11'd0, to_b, 1'b0}; i_wdata = slot;          end
        10: begin need = pend;   i_addr = {11'd0, to_b, 1'b1}; i_wdata = 8'd255 - slot; end
        11: begin need = rebase && !bad; i_chip = 1; i_addr = 13'h0F;      end          // "clock is right" - last
        default: begin need = fresh && !bad; i_addr = 13'd8; i_wdata = 8'hA5; end       // "diary has begun" - last
      endcase
    end
  end

  always_ff @(posedge clk) begin
    i_go <= 0; r_go <= 0; start <= 0; tick <= 0;
    if (d_wr && !d_addr[0]) begin          // the diary wants to save: remember it for later
      pend <= 1; to_b <= d_addr[1];
    end
    if (rst) begin
      timer <= timer + 23'd1;
      if (timer == 23'(WAITUP)) up <= 1;
      st <= MEM; n <= 0; asked <= 0; tries <= 0; booted <= 0; mem_ok <= 1; bad <= 0; differ <= 0;
      fresh <= 0; rebase <= 0; note <= 0; pend <= 0; use_clk <= 0; base_good <= 0; there <= 1;
      loops <= 0; radio_on <= 0; warn <= 0; died <= 8'hFF;
    end
    else case (st)
      MEM: begin                           // read the 9 saved bytes
        if (!asked && !i_busy) begin i_go <= 1; asked <= 1; end
        if (done) begin
          asked <= 0; n <= n + 4'd1; year <= i_rdata;   // keep it for the check
          if (!i_ok) begin n <= 0; tries <= tries + 2'd1; if (tries == 3) mem_ok <= 0; end
          case (n)
            0: as <= i_rdata;    1: ag <= match;
            2: bs <= i_rdata;    3: bg <= match;
            4: base <= i_rdata;  5: base_good <= match;
            6: died <= i_rdata;
            7: warn <= (i_rdata[7:2] == {3{~i_rdata[1:0]}}) ? i_rdata[1:0] : 2'd1;   // damaged note: say "unsure"
            default: begun <= (i_rdata == 8'hA5);
          endcase
          if ((i_ok && n == 8) || (!i_ok && tries == 3)) begin st <= CLOCK; n <= 0; tries <= 0; there <= 1; differ <= 0; end
        end
      end

      CLOCK: begin                         // read the date twice: it may change while we read it
        if (!asked && !i_busy) begin i_go <= 1; asked <= 1; end
        if (done) begin
          asked <= 0; n <= n + 4'd1;
          {stat, date, month, year} <= {date, month, year, i_rdata};   // bytes move along; after 4 each is in its place
          if (!i_ok) there <= 0;
          if (n[2] && (n[1:0] == 0 ? stat[7] != i_rdata[7] : stat != i_rdata)) differ <= 1;
          if (n == 7) begin
            n <= 0; differ <= 0;
            if ((differ || stat != i_rdata) && there && i_ok) begin
              tries <= tries + 2'd1;       // the two readings differ: read again
              if (tries == 3) begin there <= 0; tries <= 0; st <= booted ? NEXT : LOOK; end
            end
            else begin tries <= 0; st <= booted ? NEXT : LOOK; end
          end
        end
      end

      LOOK: begin                          // just woke: is this a brand new diary?
        if (!mem_ok) begin ag <= 0; bg <= 0; base_good <= 0; died <= 8'hFF; warn <= 0; end
        else if (!begun) begin fresh <= 1; ag <= 0; bg <= 0; base_good <= 0; end
        n <= n + 4'd1;                     // two clocks here, so the lines above settle
        if (n == 1) begin
          n <= 0; keep <= w_slot; lost <= w_warn[1];   // clock not used yet: the last slot that was saved
          use_clk <= sane; st <= DECIDE;
        end
      end

      DECIDE: begin
        if (fresh) begin died <= 8'hFF; warn <= 0; note <= 1; end
        else begin
          if (mem_ok && (!sane || clk_slot > keep)) begin died <= lost ? 8'hFF : keep; note <= 1; end
          if (w_warn > warn) begin warn <= w_warn; note <= 1; end
        end
        if (mem_ok && (fresh || (there && !sane))) begin rebase <= 1; base <= w_slot; base_good <= 0; end
        start <= 1; booted <= 1; st <= PAUSE;
      end

      NEXT: begin                          // normal running, once per cycle: is it time for the next slot?
        n <= n + 4'd1;                     // first clock: wait for the date table
        if (n == 1) begin
          n <= 0; st <= PAUSE;
          if (sane) begin
            loops <= 0;
            if (clk_slot > slot) tick <= 1;
          end
          else begin                       // clock not usable: count our own cycles
            if (loops == 10'(LOOPS - 1)) begin loops <= 0; tick <= 1; end
            else loops <= loops + 10'd1;
            if (warn == 0) begin warn <= 1; note <= 1; end
            if (there && mem_ok) begin rebase <= 1; base <= slot; base_good <= 0; end   // start the clock again
          end
        end
      end

      PAUSE: begin                         // give the diary block time to ask for its save
        n <= n + 4'd1; bad <= 0;
        if (n == 5) begin n <= 0; st <= mem_ok ? SAVE : HEAD; bitn <= 0; quarter <= 0; timer <= 0; end
      end

      SAVE: begin
        if (!need || done) begin
          asked <= 0; n <= n + 4'd1;
          if (need && !i_ok) bad <= 1;
          if (n == 12) begin
            n <= 0; st <= HEAD;
            if (!bad && !(need && !i_ok)) begin   // everything arrived
              if (rebase) base_good <= 1;
              if (pend) begin
                if (to_b) begin bs <= slot; bg <= 1; end
                else      begin as <= slot; ag <= 1; end
              end
              fresh <= 0; rebase <= 0; note <= 0; pend <= 0;
            end
          end
        end
        else if (!asked && !i_busy) begin i_go <= 1; asked <= 1; end
      end

      HEAD: begin                          // blink: carrier off 2 s = start, 0.25 s = 0, 0.75 s = 1
        if (bitn == 0) begin
          radio_on <= (quarter >= 8);
          msg <= {died, warn, slot[5:0], 8'd255 - (died + {warn, slot[5:0]})};
        end
        else radio_on <= (quarter >= (msg[23] ? 4'd3 : 4'd1));
        timer <= timer + 23'd1;
        if (timer == 23'(QUART - 1)) begin
          timer <= 0; quarter <= quarter + 4'd1;
          if (quarter == ((bitn == 0) ? 4'd11 : 4'd3)) begin
            quarter <= 0; bitn <= bitn + 5'd1;
            if (bitn != 0) msg <= {msg[22:0], 1'b0};
            if (bitn == 24) st <= AIR;
          end
        end
      end

      AIR: if (on_air || radio_fail) begin r_go <= 1; st <= SURVEY; end

      SURVEY: if (!r_go && !r_busy) begin n <= 0; there <= 1; st <= CLOCK; end   // survey over: start again

      default: st <= MEM;
    endcase
  end
endmodule
