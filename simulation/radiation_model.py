"""
LAZARUS BEACON - PHASE 1: system model of the Radiation Diary
Needs: numpy, matplotlib.   Run: python radiation_model.py

Idea: 12 pMOS transistors (CD4007). A clock drives each gate high or low in every
time slot. Gate high = high damage, gate low = low damage. A storm therefore leaves
a pattern across the 12 transistors that tells us WHEN it happened.
"""
import numpy as np

# ------------------------------------------------------------------ 1. SETTINGS
SLOTS = 64            # time slots in one year (64 = 6 clock bits)
DAYS_PER_SLOT = 365 / SLOTS

# Fitted to measured CD4007 pMOS data (Boorboor et al. 2017, Table I)
K_HIGH, D_HIGH = 0.1167, 7200.0    # mV per rad, and rad scale at which it saturates (gate high)
K_LOW,  D_LOW  = 0.0378, 25000.0   # same with the gate low

BACKGROUND = 3.3      # rad per slot (about 210 rad/year from trapped particles)
BG_SPREAD = 0.30      # background changes by +-30 % from slot to slot (my assumption)
PART_SPREAD = 0.02    # 2 % difference between transistors (measured: 1-2 %)
READ_NOISE = 0.39     # mV per reading over the radio, average of 20 passes (from the circuit simulation)
FADE_2Y = 0.30        # 30 % of the trapped charge is lost after 660 days (measured: 22-36 %)
FADE_SPREAD = 0.05    # fading differs between parts by about 5 percentage points


# ------------------------------------------------------------------ 2. CLOCK CODES
def clock_code():
    """6 transistors follow the 6 bits of the slot number, 6 follow the opposite bits."""
    slot = np.arange(SLOTS)
    bits = np.array([(slot >> b) & 1 for b in range(6)])
    return np.vstack([bits, 1 - bits]).astype(float)          # shape 12 x 64


def scrambled_code(n=12, seed=3):
    """Random 0/1 pattern. Of 40 tries, keep the one whose slots differ most from each other."""
    r = np.random.default_rng(seed)
    best, best_gap = None, -1
    for _ in range(40):
        c = (r.random((n, SLOTS)) > 0.5).astype(float)
        gap = min(np.abs(c[:, [i]] - c[:, i + 1:]).sum(0).min() for i in range(SLOTS - 1))
        if gap > best_gap:
            best, best_gap = c, gap
    return best


# ------------------------------------------------------------------ 3. PHYSICS
def fading(age_days, f2y):
    """Fraction of charge lost after age_days. Fast at first, then slow (logarithmic)."""
    return f2y * np.log1p(age_days) / np.log1p(660.0)


def shifts(dose, code, gain_hi=1.0, gain_lo=1.0, f2y=FADE_2Y, d_low=D_LOW):
    """Threshold shift (mV) of every transistor at the end of the year.

    dose : rad in each slot (64 numbers)
    Each slot adds charge. Later radiation erases a little of it, and time fades it.
    """
    k = np.where(code > 0, K_HIGH * gain_hi, K_LOW * gain_lo)      # damage rate in each slot
    scale = np.where(code > 0, D_HIGH, d_low)                      # erasing strength in each slot
    added = k * scale * (1 - np.exp(-dose / scale))                # mV written in each slot
    later = np.cumsum((dose / scale)[:, ::-1], axis=1)[:, ::-1] - dose / scale
    kept = np.exp(-later)                                          # survives later radiation
    age = (SLOTS - np.arange(SLOTS)) * DAYS_PER_SLOT
    return (added * kept * (1 - fading(age, f2y))).sum(axis=1)


def fly(code, storms, rng, part=PART_SPREAD, noise=READ_NOISE, bg=BACKGROUND,
        bg_spread=BG_SPREAD, fade=FADE_2Y, fade_spread=FADE_SPREAD, d_low=D_LOW, rate=1.0):
    """One simulated mission. storms = {slot: rad}. Returns 12 noisy shifts."""
    n = len(code)
    dose = bg * rng.uniform(1 - bg_spread, 1 + bg_spread, SLOTS)
    for slot, rad in storms.items():
        dose[slot] += rad
    f = np.clip(fade + fade_spread * rng.standard_normal((n, 1)), 0, 0.95)
    v = shifts(dose, code, rate * (1 + part * rng.standard_normal((n, 1))),
               1 + part * rng.standard_normal((n, 1)), f, d_low)
    # a shift is (reading after) minus (reading before), so noise counts twice: sqrt(2)
    return v + noise * np.sqrt(2) * rng.standard_normal(n)


# ------------------------------------------------------------------ 4. DECODERS
def decode_by_hand(v):
    """Clock code only. For each bit: did the 'bit' transistor shift more than its opposite?"""
    bits = (v[:6] > v[6:]).astype(int)
    return int((bits * 2 ** np.arange(6)).sum())


class Decoder:
    """Tries every slot (or pair of slots) and keeps the best fit.

    It does not know the storm size, the true background or the real parts:
    storm size and background level are fitted, the rest uses average values.
    """
    def __init__(self, code, part=PART_SPREAD, noise=READ_NOISE, bg=BACKGROUND):
        self.part, self.noise = part, noise
        quiet = np.full(SLOTS, bg)
        self.base = shifts(quiet, code)                                   # year without storms
        self.mark = np.array([(shifts(quiet + 30 * (np.arange(SLOTS) == s), code)
                               - self.base) / 30 for s in range(SLOTS)]).T  # mV per rad of storm
        self.i, self.j = np.triu_indices(SLOTS, 1)

    def __call__(self, v, storms=1):
        # expected error of each shift: reading noise + part differences + uneven fading
        uneven = FADE_SPREAD / (1 - FADE_2Y)
        sigma = np.sqrt(2 * self.noise**2 + (self.part * v)**2 + (uneven * v)**2)
        b = self.base / sigma
        b = b / np.linalg.norm(b)
        y = v / sigma
        y = y - b * (b @ y)                                # remove the background level
        X = self.mark / sigma[:, None]
        X = X - np.outer(b, b @ X)
        p, q = X.T @ y, (X**2).sum(0)
        if storms == 1:
            score = np.clip(p, 0, None)**2 / q
            s = int(np.argmax(score))
            return [s], p[s] / q[s], score[s]              # slot, storm size (rad), evidence
        g = (X.T @ X)[self.i, self.j]
        det = q[self.i] * q[self.j] - g**2 + 1e-12
        a = (p[self.i] * q[self.j] - p[self.j] * g) / det
        c = (p[self.j] * q[self.i] - p[self.i] * g) / det
        score = np.where((a > 0) & (c > 0), a * p[self.i] + c * p[self.j], 0)
        m = int(np.argmax(score))
        return [int(self.i[m]), int(self.j[m])], (a[m], c[m]), score[m]


# ------------------------------------------------------------------ 5. TESTS
def success(code, rad, n_storms=1, trials=400, seed=1, dec=None, **kw):
    """Percent of missions where every storm is dated within 1 slot (about 6 days)."""
    rng = np.random.default_rng(seed)
    dec = dec or Decoder(code, kw.get("part", PART_SPREAD), kw.get("noise", READ_NOISE),
                         kw.get("bg", BACKGROUND))
    good = 0
    for _ in range(trials):
        true = np.sort(rng.choice(SLOTS, n_storms, replace=False))
        v = fly(code, {int(s): rad * rng.uniform(0.7, 1.3) for s in true}, rng, **kw)
        found = np.array(dec(v, n_storms)[0])
        good += np.abs(found - true).max() <= 1
    return 100 * good / trials


SIZES = [5, 7, 10, 15, 20, 25, 30, 40, 50, 70, 100, 150, 200, 300]


def smallest_storm(code, n_storms=1, target=95, **kw):
    """Smallest tested storm (rad) that is dated correctly at least 95 % of the time."""
    for rad in SIZES:
        if success(code, rad, n_storms, **kw) >= target:
            return rad
    return None


def main():
    clock, scram = clock_code(), scrambled_code()

    print("CHECK 1: does the model reproduce the lab data? (2870 rad, no fading)")
    one = np.zeros(SLOTS); one[-1] = 2870
    print("  gate high: model %.0f mV, measured 277 mV" % shifts(one, np.ones((1, SLOTS)), f2y=0)[0])
    print("  gate low : model %.0f mV, measured 103 mV" % shifts(one, np.zeros((1, SLOTS)), f2y=0)[0])

    print("\nCHECK 2: one 50 rad storm in slot 37, decoded by hand")
    rng = np.random.default_rng(0)
    v = fly(clock, {37: 50}, rng)
    for b in range(6):
        print("  bit %d: %.2f mV vs opposite %.2f mV -> %d" % (b, v[b], v[b + 6], v[b] > v[b + 6]))
    slot, size, _ = Decoder(clock)(v)
    print("  by hand: slot %d | fitted: slot %d, about %.0f rad" % (decode_by_hand(v), slot[0], size))

    designs = [("12, clock code", clock, "#1f6fb2"), ("12, scrambled", scram, "#c8781e"),
               ("24, scrambled", scrambled_code(24), "#2b8a57")]
    sizes = (10, 20, 30, 50, 100, 200, 400)
    curves = {}
    for n in (1, 2):
        print("\nRESULT: %d storm(s), percent dated within 1 slot" % n)
        print("  transistors      " + "".join("%6d rad" % x for x in sizes))
        for name, code, _ in designs:
            curves[n, name] = [success(code, x, n) for x in sizes]
            print("  %-16s " % name + "".join("%9.0f%%" % y for y in curves[n, name]))

    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    fig, ax = plt.subplots(1, 3, figsize=(13, 3.9))
    ax[0].bar(range(12), v, color=["#1f6fb2"] * 6 + ["#9db8cc"] * 6)
    ax[0].set(xlabel="transistor (0-5: clock bits, 6-11: opposite bits)", ylabel="shift (mV)",
              title="Pattern left by a 50 rad storm in slot 37")
    for n in (1, 2):
        for name, _, col in designs:
            ax[n].plot(sizes, curves[n, name], marker="o", color=col, label=name)
        ax[n].set(xscale="log", xlabel="storm size (rad)", ylabel="dated within 1 slot (%)",
                  title="%d storm%s" % (n, "s" if n > 1 else ""), ylim=(0, 105))
        ax[n].set_xticks(sizes, [str(x) for x in sizes]); ax[n].minorticks_off()
    ax[1].legend(title="transistors", fontsize=8, frameon=False)
    fig.tight_layout(); fig.savefig("lazarus_phase1.png", dpi=130); plt.close(fig)
    print("\nSaved lazarus_phase1.png")


if __name__ == "__main__":
    main()
