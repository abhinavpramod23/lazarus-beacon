# Lazarus Beacon

A satellite black box with no recorder in it. 24 ordinary CD4007 transistors remember when a solar storm hit, and a plain radio tone carries that memory down to the ground. It still works if the satellite dies and wakes up later.

This is a design and simulation project. I haven't built the board.

![Lazarus Beacon board](docs/images/board_top.png)

## How it works

Radiation permanently shifts a transistor's threshold voltage, and the shift is about three times bigger if the gate was high at the time. That one fact is the whole project.

I split a year into 64 slots of 5.7 days. In each slot the FPGA puts a different high/low pattern on the 24 gates, so a storm stamps the pattern of its own slot into the silicon. Nothing has to be written to memory for this. The damage stays there with the power off.

To read it back, the board connects one transistor at a time to a shared line, and that line pulls the radio's 30 MHz crystal through a varactor. A few millivolts of damage becomes a small frequency change on the 435 MHz carrier. The ground station only needs to measure a tone.

A decoder then works backwards from the 24 shifts to the slot. It also answers the question I find most interesting: did a storm hit when the satellite lost power? I call that part the autopsy.

## Results

Everything below is simulated.

### Dating a storm

This is how often a single storm is dated to within one slot, with the full circuit in the loop: reading noise, orbit temperature swings, crystal drift and random frequency jumps. Each number comes from 300 simulated years.

| Storm size | 10 rad | 15 rad | 20 rad | 30 rad | 50 rad | 100 rad |
|---|---|---|---|---|---|---|
| Conditions match the model | 60% | 85% | 95% | 100% | 100% | 100% |
| Background, fading and parts vary | 29% | 49% | 63% | 83% | 97% | 100% |

Small storms are hard. Below about 20 rad the second row isn't great.

### The autopsy

I tested it on 19,200 simulated dead satellites. A storm hit at power loss in 6,400 of them; the rest had no storm, or only storms at some other time.

| Verdict | Right | Wrong |
|---|---|---|
| CERTAIN | 1,350 | 1 |
| LIKELY | 387 | 10 |

The catch is how often it says nothing. With varying conditions, it gives this answer when there really was a storm at power loss:

| Storm size | 15 rad | 30 rad | 60 rad | 100 rad |
|---|---|---|---|---|
| CERTAIN | 1.0% | 10.5% | 30.0% | 44.2% |
| LIKELY | 3.5% | 6.2% | 8.8% | 6.5% |
| No claim | 95.5% | 83.2% | 61.3% | 49.2% |

I set it up that way on purpose. Telling someone "a storm was there" when it wasn't seemed worse to me than "can't tell".

CERTAIN comes only from the physics decoder, when it is at least 90% sure. LIKELY comes from a small neural network that looks at the same readings. The network on its own finds more storms, but once the background radiation went outside its training range it got a lot more of them wrong, so it doesn't get the final word.

One thing that didn't work: I tried evolving a new gate pattern just for the autopsy, three times, twice from a random start. None of them beat the pattern I already had.

### FPGA

| Check | Result |
|---|---|
| Size on the iCE40HX1K | about 1,169 of 1,280 logic cells |
| Speed | over 60 MHz, and the board runs at 12 MHz |
| Full-board test | 138 power cuts and 26 midnight rollovers, 0 failures |

My first version needed 1,633 cells and didn't fit. Moving the gate pattern, the date table and the radio start-up script into block RAM did most of the work of shrinking it. I also planted eight bugs in the design to check the test itself, and it caught all eight.

## Hardware

![Schematic](docs/images/schematic.png)

The full schematic is in [docs/schematic.pdf](docs/schematic.pdf). I laid the board out in Altium Designer on 4 layers, and it passes the design rule check with 0 violations.

| Block | Main parts |
|---|---|
| Radiation diary | 9x CD4007UB (24 diary transistors, 2 references) |
| Gate switches | 13x TMUX1136 |
| Drain selection | 4x TMUX1108 |
| Read-out | OPA2333, REF3012, 10 uA current sink, thermistor |
| Beacon | Si4063, SMV1236 varactor, 30 MHz crystal |
| Memory and clock | FM24CL64B FRAM, DS3231M |
| Controller | iCE40HX1K-TQ144, W25Q32 flash |

RF matching: L1 220 nH, L2 15 nH, C37 22 pF, L3 12 nH, C38 15 pF, C39 100 pF. If a value ever differs between files, go by the schematic.

| Angled view | Routing |
|---|---|
| ![Angled view](docs/images/board_angle.png) | ![Routing](docs/images/board_layout.png) |

The renders show bare pads because my footprints don't have 3D models.

## FPGA files

| File | What it does |
|---|---|
| `lazarus.sv` | Top level. Wakes up, reads memory and clock, saves, sends the message, reads the transistors, repeats |
| `wake.sv` | Picks the slot to carry on from after a power loss |
| `diary.sv` | Drives the 24 gates and keeps two saved copies of the slot |
| `ring.sv` | Reads the transistors one by one |
| `i2c.sv` | Talks to the FRAM and clock, and frees the bus if a chip is stuck |
| `spi.sv` | Starts and stops the radio |

Before each round of readings, the carrier blinks out 24 bits: the last slot before power was lost, a warning level, the current slot and a check byte.

The gate pattern is in `code.txt`. I got it from simulated evolution, and it ended up keeping gates high 25% of the time, down from 51%.

## Running it

The full-board test needs [Icarus Verilog](https://github.com/steveicarus/iverilog). It takes 1 to 3 minutes and prints nothing until the end.

```
sh fpga/run_test.sh
```

To build the FPGA image:

```
pip install yowasp-yosys yowasp-nextpnr-ice40
sh fpga/build.sh
```

For the simulations (`full_chain.py` also needs [ngspice](https://ngspice.sourceforge.io)):

```
pip install -r simulation/requirements.txt
cd simulation
python radiation_model.py    # how a storm marks the transistors
python full_chain.py         # damage, circuit, radio and decoder together
python autopsy.py            # was there a storm at power loss?
```

## Limits

- No board has been made or irradiated. The damage rates are fitted to published CD4007 pMOS measurements (Boorboor et al., 2017), and some of the spreads, like the 30% background variation, are my own assumptions.
- The autopsy says a storm and the power loss happened together. It can't say one caused the other.
- Only the part of a storm that lands before the power goes gets a timestamp.
- Dates are good to about one slot, so 5.7 days.
- I assumed unpowered transistors behave as if their gates are stuck in one state. The gates have no pull-down resistors, so a real board might not be that tidy.
- While powered, each transistor spends about 4% of its time being read, and the decoder ignores that.
- The memory, clock and radio in the FPGA test are simple models based on their datasheets, so they aren't a substitute for the real chips.
- `full_chain.py` uses a simplified crystal and varactor. The RF matching is calculated, and I haven't checked harmonics.
- You'd need a radio licence to actually transmit on 435 MHz.

## Author

Abhinav Pramod, B.Tech ECE, VIT Chennai

Code is under the MIT licence, see [LICENSE](LICENSE).
