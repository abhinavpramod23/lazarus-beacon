
module diary (
  input  logic        clk, rst,              // fast working clock, reset at power-up
  input  logic        start,                 // 1 pulse after waking up
  input  logic [7:0]  wake_slot,             // slot chosen by the wake block
  input  logic        tick,                  // 1 pulse every 5.7 days
  input  logic [7:0]  a_slot, b_slot,        // what the memory holds now
  input  logic        a_good, b_good,        // 1 = that copy matched its check number
  output logic [7:0]  slot,                  // current slot
  output logic [23:0] gates,                 // high/low for the 24 transistors
  output logic        wr,                    // 1 = write one byte to memory
  output logic [1:0]  wr_addr,               // 0:A slot 1:A check 2:B slot 3:B check
  output logic [7:0]  wr_data
);
  (* rom_style = "block" *) logic [23:0] pattern [0:63];
  initial $readmemb("code.txt", pattern);    // scrambled code from Python
  always_ff @(posedge clk) gates <= pattern[slot[5:0]];   // clocked read: goes into a memory block, not logic

  // overwrite the bad copy, or the older one if both are good
  logic use_b;
  assign use_b  = a_good && (!b_good || a_slot >= b_slot);

  typedef enum logic [1:0] {IDLE, SAVE_SLOT, SAVE_CHECK} state_t;
  state_t state;
  logic   to_b;                              // which copy this save goes to

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= IDLE;
      slot  <= 8'd0;
      to_b  <= 1'b0;
    end
    else case (state)
      IDLE:
        if (start) begin
          slot  <= wake_slot;
          to_b  <= use_b;
          state <= SAVE_SLOT;
        end
        else if (tick && slot < 8'd63) begin
          slot  <= slot + 8'd1;
          to_b  <= use_b;
          state <= SAVE_SLOT;
        end
      SAVE_SLOT:  state <= SAVE_CHECK;
      SAVE_CHECK: state <= IDLE;
      default:    state <= IDLE;
    endcase
  end

  assign wr      = (state == SAVE_SLOT) || (state == SAVE_CHECK);
  assign wr_addr = {to_b, state == SAVE_CHECK};
  assign wr_data = (state == SAVE_CHECK) ? 8'd255 - slot : slot;
endmodule
