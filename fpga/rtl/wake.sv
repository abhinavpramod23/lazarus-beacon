
module wake (
  input  logic [7:0] a_slot, b_slot,   // the two saved copies
  input  logic       a_good, b_good,   // 1 = that copy matched its check number
  input  logic       clk_ok,           // 1 = clock chip kept running
  input  logic [7:0] clk_slot,         // slot worked out from today's date
  output logic [7:0] slot,             // slot to continue from
  output logic [1:0] warn              // 0 = fine, 1 = gap unknown, 2 = slot lost
);
  always_comb begin
    slot = 8'd0;                       // default: everything lost
    warn = 2'd2;
    if (clk_ok) begin                  // clock chip works: trust it
      slot = clk_slot;
      warn = 2'd0;
    end
    else if (a_good && b_good) begin   // both copies good: use the newer one
      slot = (a_slot > b_slot) ? a_slot : b_slot;
      warn = 2'd1;
    end
    else if (a_good) begin             // only copy A is good
      slot = a_slot;
      warn = 2'd1;
    end
    else if (b_good) begin             // only copy B is good
      slot = b_slot;
      warn = 2'd1;
    end
  end
endmodule
