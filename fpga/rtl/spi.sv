
module spi #(
  parameter int HALF  = 6,          // clocks in half an SPI bit: 6 = 0.5 us -> 1 MHz
  parameter int SHUT  = 12_000,     // 1 ms with the radio shut down
  parameter int BOOT  = 180_000,    // 15 ms for the radio to wake
  parameter int LIMIT = 1_200_000,  // 100 ms: longest we wait for the radio to answer
  parameter logic [6:0] TUNE  = 7'h71,   // crystal capacitor bank, about 10 pF
  parameter logic [6:0] POWER = 7'h7F    // transmit power, 7F = full
)(
  input  logic clk, rst,
  input  logic on,                  // 1 = I want a carrier, 0 = radio off
  output logic ready,               // 1 = carrier is on air
  output logic fail,                // 1 = radio did not answer
  output logic sdn, nsel, sclk, sdi,
  input  logic sdo
);
  typedef enum logic [2:0] {OFF, WAKE, GAP, LO, HI, ENDS, AIR, DEAD} state_t;
  state_t st;
  logic [20:0] cnt, waited;
  logic [5:0]  idx;                 // which byte of the script
  logic [2:0]  k;                   // which bit
  logic [7:0]  tx, rx;
  logic [1:0]  sync;
  logic        asking, reading;     // asking = "are you done?", reading = its answer byte
  logic        more;                // more bytes of this command follow

  logic [8:0] rom;                  // {last byte of a command, byte}
  always_ff @(posedge clk)
    case (idx)
      // POWER_UP: normal boot, plain crystal, 30 000 000 Hz
       0: rom <= 9'h002;  1: rom <= 9'h001;  2: rom <= 9'h000;  3: rom <= 9'h001;
       4: rom <= 9'h0C9;  5: rom <= 9'h0C3;  6: rom <= 9'h180;
      // SET_PROPERTY crystal capacitor bank
       7: rom <= 9'h011;  8: rom <= 9'h000;  9: rom <= 9'h001; 10: rom <= 9'h000; 11: rom <= {2'b10, TUNE};
      // SET_PROPERTY modulation = plain carrier (CW)
      12: rom <= 9'h011; 13: rom <= 9'h020; 14: rom <= 9'h001; 15: rom <= 9'h000; 16: rom <= 9'h100;
      // SET_PROPERTY band: divide by 8 (420-525 MHz)
      17: rom <= 9'h011; 18: rom <= 9'h020; 19: rom <= 9'h001; 20: rom <= 9'h051; 21: rom <= 9'h10A;
      // SET_PROPERTY frequency: (57 + 0x080000 / 2^19) * 7.5 MHz = 435 MHz
      22: rom <= 9'h011; 23: rom <= 9'h040; 24: rom <= 9'h004; 25: rom <= 9'h000;
      26: rom <= 9'h039; 27: rom <= 9'h008; 28: rom <= 9'h000; 29: rom <= 9'h100;
      // SET_PROPERTY power
      30: rom <= 9'h011; 31: rom <= 9'h022; 32: rom <= 9'h001; 33: rom <= 9'h001; 34: rom <= {2'b10, POWER};
      // CHANGE_STATE: transmit
      35: rom <= 9'h034;
      default: rom <= 9'h107;
    endcase
  localparam logic [5:0] FINAL = 6'd36;

  assign sdn   = (st == OFF) || (st == DEAD);
  assign ready = (st == AIR);
  assign fail  = (st == DEAD);
  assign sdi   = tx[7];

  always_ff @(posedge clk) begin
    sync <= {sync[0], sdo};
    if (rst || !on) begin                       // off at once, from any point
      st <= OFF; cnt <= 0; nsel <= 1; sclk <= 0; tx <= 0;
    end
    else begin
      cnt <= cnt + 21'd1;
      if (st == GAP || st == LO || st == HI || st == ENDS) waited <= waited + 21'd1;
      case (st)
        OFF:  if (cnt == 21'(SHUT - 1)) begin st <= WAKE; cnt <= 0; end
        WAKE: if (cnt == 21'(BOOT - 1)) begin
                st <= GAP; cnt <= 0; idx <= 0; asking <= 0; waited <= 0;
              end
        GAP:  if (cnt == 21'(2*HALF - 1)) begin  // nSEL high for a moment, then start
                nsel <= 0; cnt <= 0; k <= 7; reading <= 0; st <= LO;
                tx <= asking ? 8'h44 : rom[7:0];  // 44 = READ_CMD_BUFF
              end
        LO:   if (cnt == 21'(HALF - 1)) begin sclk <= 1; cnt <= 0; st <= HI; end
        HI:   if (cnt == 21'(HALF - 1)) begin
                sclk <= 0; cnt <= 0;
                rx <= {rx[6:0], sync[1]};
                if (k != 0) begin k <= k - 3'd1; tx <= {tx[6:0], 1'b0}; st <= LO; end
                else if (asking && !reading) begin reading <= 1; k <= 7; tx <= 0; st <= LO; end
                else if (!asking && !rom[8]) begin idx <= idx + 6'd1; more <= 1; st <= ENDS; end   // more bytes follow
                else begin more <= 0; st <= ENDS; end
              end
        ENDS: if (cnt == 21'(HALF - 1)) begin
                cnt <= 0;
                if (!asking && more) begin k <= 7; tx <= rom[7:0]; st <= LO; end
                else if (!asking) begin nsel <= 1; asking <= 1; waited <= 0; st <= GAP; end
                else begin
                  nsel <= 1; st <= GAP;
                  if (rx == 8'hFF) begin          // radio says: done
                    if (idx == FINAL) st <= AIR;
                    else begin idx <= idx + 6'd1; asking <= 0; end
                  end
                  else if (waited >= 21'(LIMIT)) st <= DEAD;
                end
              end
        default: cnt <= 0;                        // AIR and DEAD: stay until on = 0
      endcase
    end
  end

endmodule
