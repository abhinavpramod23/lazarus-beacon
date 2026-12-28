
module chip_model #(parameter DEV = 7'h50, parameter TWO = 1)(   // a pretend I2C chip
  input logic scl, inout wire sda, input logic power
);
  logic [7:0] mem [0:8191];
  logic drive = 0;                           // 1 = the chip pulls SDA low
  logic active = 0, reading = 0;
  int   nbit = 0, nbyte = 0;
  logic [7:0] sh;  logic [12:0] ptr = 0;
  assign sda = drive ? 1'b0 : 1'bz;
  always @(negedge sda) if (scl && power) begin active = 1; nbit = 0; nbyte = 0; reading = 0; drive = 0; end  // START
  always @(posedge sda) if (scl) begin active = 0; drive = 0; end                                              // STOP
  always @(negedge power) begin active = 0; drive = 0; end
  always @(posedge scl) if (active && power) begin
    if (nbit < 8 && !(reading && nbyte > 0)) sh = {sh[6:0], sda};
    if (nbit == 8 && reading && nbyte > 0 && sda) active = 0;     // master said "enough"
    nbit++;
    if (nbit == 8 && !reading && nbyte == (TWO ? 3 : 2)) mem[ptr] = sh;   // stored at the 8th bit
  end
  always @(negedge scl) if (active && power) begin
    drive = 0;
    if (nbit == 8) begin                                          // time to answer
      if (nbyte == 0) begin
        if (sh[7:1] != DEV) active = 0; else begin reading = sh[0]; drive = 1; end
      end
      else if (!reading) begin
        if (TWO && nbyte == 1) ptr[12:8] = sh[4:0];
        if (nbyte == (TWO ? 2 : 1)) ptr[7:0] = sh;
        if (!TWO) ptr[12:8] = 0;
        drive = 1;
      end
    end
    else begin
      if (nbit == 9) begin nbit = 0; nbyte++; end
      if (reading && nbyte > 0) drive = !mem[ptr][7 - nbit];
    end
  end
endmodule
