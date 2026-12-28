
module ring #(
  parameter int STEP = 48_000_000,           // 4 s at 12 MHz: time spent on each reading
  parameter int GAP  = 12_000,               // 1 ms with everything off between readings
  parameter int LAPS = 5                     // laps in one survey
)(
  input  logic        clk, rst,
  input  logic        go,                    // 1 pulse starts a survey
  output logic        busy,                  // 1 while a survey runs
  output logic [25:0] rd,                    // RD_00..RD_23, RD_R0, RD_R1: gate switches
  output logic [2:0]  mux_a,                 // MUX_A2..MUX_A0
  output logic [3:0]  mux_en                 // MUX_EN3..MUX_EN0: which mux chip is on
);
  localparam int LAST = 26*LAPS + 1;         // laps, then one more reference, then temperature
  logic [25:0] timer;                        // counts clock cycles inside a step
  logic [7:0]  step;                         // counts steps in the whole survey
  logic [4:0]  place;                        // position inside a lap, 0 to 25
  logic [4:0]  who;                          // what is being read: 0-25 transistor, 26 thermometer
  logic        on;

  always_comb begin                          // position in the lap -> transistor number
    if      (step == 8'(LAST)) who = 5'd26;           // thermometer
    else if (place == 0)       who = 5'd24;           // reference R0
    else if (place <= 12)      who = place - 5'd1;    // transistors 0 to 11
    else if (place == 13)      who = 5'd25;           // reference R1
    else                       who = place - 5'd2;    // transistors 12 to 23
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      busy <= 0; timer <= 0; step <= 0; place <= 0;
    end
    else if (!busy) begin
      if (go) begin busy <= 1; timer <= 0; step <= 0; place <= 0; end
    end
    else if (timer == 26'(STEP - 1)) begin   // this step is over
      timer <= 0;
      step  <= step + 8'd1;
      place <= (place == 5'd25) ? 5'd0 : place + 5'd1;
      if (step == 8'(LAST)) busy <= 0;       // the survey is over
    end
    else timer <= timer + 26'd1;
  end

  assign on     = busy && (timer >= 26'(GAP));            // off during the gap
  assign mux_a  = on ? who[2:0] : 3'd0;                   // channel inside the chip
  assign mux_en = on ? (4'd1 << who[4:3]) : 4'd0;         // which chip
  assign rd     = (on && who < 26) ? (26'd1 << who) : 26'd0;
endmodule
