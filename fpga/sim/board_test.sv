
module test6;
  localparam int QUART = 5000, LOOPS = 5;
  parameter int SATS = 12, SEED = 1;
  logic clk = 0, RF_NSEL, RF_SCLK, RF_SDI, RF_SDO, RF_SDN;
  logic [23:0] CODE, pattern [0:63];
  logic [25:0] RD;
  logic [2:0]  MUX_A;
  logic [3:0]  MUX_EN;
  tri1 SDA, SCL;
  logic mem_power = 0, rtc_power = 0, off = 1, fast = 1;
  lazarus #(.Q(5), .STEP(40), .GAP(4), .HALF(2), .SHUT(20), .BOOT(100), .LIMIT(4000), .WAITUP(50),
            .QUART(QUART), .LOOPS(LOOPS)) dut (.CLK12M(clk), .RTC_SQW(1'b1), .RF_NIRQ(1'b1), .*);
  chip_model  #(.DEV(7'h50), .TWO(1)) fram (.scl(SCL), .sda(SDA), .power(mem_power));
  chip_model  #(.DEV(7'h68), .TWO(0)) rtc  (.scl(SCL), .sda(SDA), .power(rtc_power));
  radio_model #(.BOOT(100), .SHUT(20), .HALF(2)) radio (.clk(clk), .sdn(RF_SDN), .nsel(RF_NSEL),
              .sclk(RF_SCLK), .sdi(RF_SDI), .dead(1'b0), .sdo(RF_SDO));
  always #5 clk = ~clk;
  always @(negedge clk) begin
    if (off) begin dut.up = 0; dut.timer = 0; end                         // no power: the FPGA forgets everything
    if (radio.busy > 20) radio.busy = 20;                                 // a quicker radio, to save time
    if (fast && dut.st == dut.HEAD && dut.timer < QUART - 2) dut.timer = QUART - 2;   // skip through the message
  end

  int fails = 0, wakes = 0, cuts = 0, torn = 0, lost_clock = 0, dead_clock = 0, heard = 0, midnights = 0;
  int tbase, tday, lo, hi, tdied, twarn, want, gap, old, i, j, k, n, dd, mm;
  bit is_new, lost, dead, skip, wiped;

  // ---- rules that must hold on every single clock
  int who, chans;
  always @(negedge clk) if (!off && dut.up) begin
    if ($countones(RD) > 1 || $countones(MUX_EN) > 1) fails++;            // never two transistors at once
    if (RD != 0) begin
      who = $clog2(RD); chans = 8*$clog2(MUX_EN) + MUX_A;
      if (MUX_EN == 0 || who != chans) fails++;                           // gate switch and mux must agree
    end
  end

  // ---- the ground station: listens to the carrier only
  int quiet = 0;  int nbits = -1;  logic [23:0] word;  logic [23:0] got_word;  int words = 0;
  logic carrier, was = 0;
  assign carrier = !RF_SDN && radio.ncmd == 7;
  always @(negedge clk) begin
    if (!carrier) quiet++;
    else if (!was) begin                                                  // carrier came back: how long was it quiet?
      if (quiet > 7*QUART) nbits = 0;
      else if (nbits >= 0) begin
        word = {word[22:0], quiet > 2*QUART}; nbits++;
        if (nbits == 24) begin got_word = word; words++; nbits = -1; end
      end
      quiet = 0;
    end
    was = carrier;
  end

  function int slot_of(int b, int d); int s; s = (d >= 365) ? 63 : b + d*64/365; return s > 63 ? 63 : s; endfunction
  function int len(int m); return (m == 2) ? 28 : (m == 4 || m == 6 || m == 9 || m == 11) ? 30 : 31; endfunction
  function logic [7:0] bcd(int v); return 8'((v/10)*16 + v%10); endfunction
  task set_date(int d);                                                   // day number -> clock chip registers
    n = d; mm = 1; rtc.mem[6] = bcd(1 + d/365); n = d % 365;
    while (n >= len(mm)) begin n -= len(mm); mm++; end
    rtc.mem[5] = bcd(mm); rtc.mem[4] = bcd(n + 1);
  endtask
  task until_head;                                                        // wait until everything is saved
    k = 0;
    while (dut.st !== dut.HEAD && k < 200000) begin @(negedge clk); k++; end
    if (k >= 200000) fails++;                                             // it hung
  endtask
  task one_cycle;                                                         // message, survey, clock, save
    while (dut.st === dut.HEAD) @(negedge clk);
    until_head();
  endtask
  task cut;                                                               // power dies at this moment
    if (dut.i_busy && dut.i_wr && dut.bus.n == 3) begin
      if (dut.i_chip) rtc.mem[dut.i_addr] = $urandom; else fram.mem[dut.i_addr] = $urandom;   // half-written byte
      torn++; if (!dut.i_chip && dut.i_addr == 7) skip = 1;
    end
    off = 1; mem_power = 0; rtc_power = 0; cuts++; repeat (3) @(negedge clk);
    if (RF_SDN !== 1 || RD != 0 || MUX_EN != 0) fails++;
  endtask
  task check;                                                             // compare board and memory with the truth
    if (CODE !== pattern[want]) fails++;
    if (fram.mem[6] !== 8'(tdied) || fram.mem[7][1:0] !== 2'(twarn) || fram.mem[8] !== 8'hA5) fails++;
    if (!dead && rtc.mem[15][7] !== 0) fails++;
  endtask

  initial begin
    $readmemb("code.txt", pattern); n = SEED; n = $urandom(n);
    for (int sat = 0; sat < SATS; sat++) begin                             // separate satellites
      for (i = 0; i < 16; i++) fram.mem[i] = $urandom;                    // new parts: rubbish in memory
      for (i = 0; i < 16; i++) rtc.mem[i] = 0;
      rtc.mem[4] = 1; rtc.mem[5] = 1; rtc.mem[15] = 8'h88;                // clock chip out of the box
      is_new = 1; lost = 1; skip = 0; twarn = 0; tdied = 255; tbase = 0; tday = 0; lo = 0; hi = 0;
      for (int life = 0; life < 8; life++) begin
        dead = !is_new && !lost && ($urandom_range(0, 9) == 0);           // clock chip does not answer this time
        wiped = !is_new && ($urandom_range(0, 19) == 0);                  // radiation ruins both saved copies
        if (wiped) for (i = 0; i < 4; i++) fram.mem[i] = 8'h80;
        wakes++; if (dead) dead_clock++;
        off = 0; mem_power = 1; rtc_power = !dead;
        if ($urandom_range(0, 1) == 0) begin                              // another cut before it even finished waking
          if ($urandom_range(0, 3) == 0) repeat ($urandom_range(60, 16000)) @(negedge clk);
          else begin                                                      // aim at the moment it is saving
            while (dut.st !== dut.SAVE) @(negedge clk);
            repeat ($urandom_range(1, 3500)) @(negedge clk);
          end
          if (dut.st !== dut.HEAD && dut.st !== dut.AIR && dut.st !== dut.SURVEY) begin
            want = slot_of(tbase, tday); if (!lost && !dead && want > hi) hi = want;
            cut(); off = 0; mem_power = 1; rtc_power = !dead; wakes++;
          end
        end
        until_head(); @(negedge clk);
        // ---- what is true?
        if (is_new) begin want = 0; tdied = 255; twarn = 0; end
        else begin
          i = fram.mem[6];
          if (lost || dead) begin
            want = dut.slot;
            if (wiped) begin if (want != 0) fails++; tdied = 255; twarn = 2; end
            else begin
              if (want < lo || want > hi) fails++;                        // must carry on from the last saved slot
              if (i < lo || i > hi) fails++; tdied = i;
              if (twarn < 1) twarn = 1;
            end
          end
          else begin
            want = slot_of(tbase, tday);                                  // the clock kept going: must be exact
            if (wiped) begin if (want > 0 && i != 255 && i != lo) fails++; tdied = i; end
            else if (want > lo) begin if (!((i >= lo && i <= hi && i < want) || (want == hi && i == tdied))) fails++; tdied = i; end
          end
          if (skip) begin i = fram.mem[7][1:0]; if (i > 2 || i < 1 && (lost || dead)) fails++; twarn = i; end
        end
        check();
        if (is_new || lost) begin tbase = want; tday = 0; end
        is_new = 0; lost = 0; skip = 0; lo = want; hi = want;
        // ---- sometimes listen to the whole message like a ground station
        if (!dead && (sat % 4 == 0) && life == 3) begin
          while (dut.st === dut.HEAD) @(negedge clk);                     // wait for the next full message
          fast = 0; words = 0; until_head(); one_cycle();
          if (words != 1 || got_word !== {8'(tdied), 2'(twarn), 6'(want), 8'(255 - (tdied + twarn*64 + want))}) fails++;
          heard++; fast = 1;
        end
        // ---- days go by with power on
        if (!dead) repeat ($urandom_range(0, 2)) begin
          tday += $urandom_range(0, 5); set_date(tday); hi = slot_of(tbase, tday);
          one_cycle(); one_cycle(); @(negedge clk);
          want = slot_of(tbase, tday); if (CODE !== pattern[want]) fails++;
          lo = want; hi = want;
        end
        // ---- cut at a random moment, then a time with no power
        old = want;
        if (!dead && $urandom_range(0, 1)) begin tday += $urandom_range(0, 6); set_date(tday); hi = slot_of(tbase, tday); if (hi > old + 1) hi = old + 1; end
        repeat ($urandom_range(1, 40000)) @(negedge clk);
        cut(); lo = old;
        if (dead) begin hi = old + 1; end
        j = $urandom_range(0, 60); tday += j;
        if ($urandom_range(0, 3) == 0) begin                              // the backup ran out too
          lost = 1; lost_clock++; rtc.mem[15] = 8'h88; rtc.mem[4] = 1; rtc.mem[5] = 1; rtc.mem[6] = 0;
        end
        else set_date(tday);
      end
      off = 1; mem_power = 0; rtc_power = 0; repeat (3) @(negedge clk);
    end

    // ---- midnight on 31 January, arriving at every point of the date reading
    for (int shift = 0; shift < 7000; shift += 270) begin
      for (i = 0; i < 9; i++) fram.mem[i] = 0;
      fram.mem[0] = 5; fram.mem[1] = 250; fram.mem[5] = 255; fram.mem[6] = 255; fram.mem[7] = 8'hFC; fram.mem[8] = 8'hA5;
      rtc.mem[15] = 0; set_date(30);
      off = 0; mem_power = 1; rtc_power = 1;
      while (dut.st !== dut.CLOCK) @(negedge clk);
      repeat (shift) @(negedge clk); set_date(31);
      until_head(); @(negedge clk);
      if (CODE !== pattern[5] || fram.mem[4] !== 0 || fram.mem[7][1:0] !== 0) fails++;
      midnights++; off = 1; mem_power = 0; rtc_power = 0; repeat (3) @(negedge clk);
    end

    // ---- clock chip dies while running: the board must count time by itself
    set_date(31); off = 0; mem_power = 1; rtc_power = 1; until_head(); old = dut.slot;
    rtc_power = 0; repeat (2*LOOPS) one_cycle(); @(negedge clk);
    if (dut.slot != old + 2 || CODE !== pattern[old + 2] || fram.mem[7][1:0] !== 1) fails++;
    // ---- it comes back blank: the board must start it again and go on
    rtc.mem[15] = 8'h88; rtc.mem[4] = 1; rtc.mem[5] = 1; rtc.mem[6] = 0; rtc_power = 1;
    one_cycle(); one_cycle(); old = dut.slot; set_date(20); one_cycle(); one_cycle(); one_cycle(); one_cycle(); @(negedge clk);
    if (rtc.mem[15] !== 0 || dut.slot != old + 3) fails++;

    $display("%0d wake-ups, %0d power cuts (%0d half-written bytes), clock lost %0d times, silent %0d times", wakes, cuts, torn, lost_clock, dead_clock);
    $display("%0d messages decoded on the ground, %0d midnights, %0d failures", heard, midnights, fails);
    $finish(0);
  end
endmodule
