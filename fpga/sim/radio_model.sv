
module radio_model #(parameter int BOOT = 100, SHUT = 20, HALF = 2)(   // a pretend Si4063
  input  logic clk, sdn, nsel, sclk, sdi, dead,
  output logic sdo
);
  logic [7:0] got [0:63];                    // every command byte received, in order
  int ngot = 0, ncmd = 0, broken = 0;
  int up = 0, shut = 0, busy = 0;            // clocks awake, clocks shut down, clocks still working
  int nbit = 0, nbyte = 0, high = 0, low = 0, idle = 0, still = 0;
  logic [7:0] sh, answer = 0;
  logic asked = 0, was_nsel = 1, was_sclk = 0, was_sdi = 0, was_sdn = 1;
  initial sdo = 0;
  always @(negedge clk) begin
    if (sdn) begin                           // shut down: forget everything
      shut++; up = 0; busy = 0; ngot = 0; ncmd = 0; nbit = 0; nbyte = 0; sdo = 0; asked = 0;
    end
    else begin
      if (was_sdn && shut < SHUT) broken++;  // shutdown pulse too short
      shut = 0; up++;
      if (busy > 0) busy--;
      still = (sdi === was_sdi) ? still + 1 : 0;
      if (!nsel) begin
        if (was_nsel) begin                  // selected
          if (up < BOOT) broken++;           // talked before it woke
          if (idle < HALF) broken++;
          nbit = 0; nbyte = 0; asked = 0; low = 0;
        end
        if (sclk && !was_sclk) begin         // rising edge: the chip reads SDI
          if (low < HALF || still < 1) broken++;
          sh = {sh[6:0], sdi}; nbit++; high = 0;
          if (nbit == 8) begin
            if (nbyte == 0 && sh == 8'h44) asked = 1;
            else if (!asked) begin
              if (nbyte == 0 && busy > 0) broken++;          // new command while still working
              got[ngot] = sh; ngot++;
            end
            nbit = 0; nbyte++;
            if (asked && nbyte == 1) answer = (busy == 0 && !dead) ? 8'hFF : 8'h00;
          end
        end
        if (!sclk && was_sclk) begin         // falling edge: the chip changes SDO
          if (high < HALF) broken++;
          low = 0;
          if (asked && nbyte == 1) sdo = answer[7 - nbit];
        end
        if (sclk) high++; else low++;
      end
      else if (!was_nsel) begin              // released
        if (nbit != 0 || sclk) broken++;
        if (!asked && nbyte > 0) begin       // a whole command arrived: get busy
          ncmd++;
          busy = (got[0] == 8'h02 && ncmd == 1) ? $urandom_range(50, 1500) : $urandom_range(0, 300);
        end
        sdo = 0; idle = 0;
      end
      else idle++;
    end
    was_nsel = nsel; was_sclk = sclk; was_sdi = sdi; was_sdn = sdn;
  end
endmodule
