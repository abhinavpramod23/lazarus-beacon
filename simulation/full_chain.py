import subprocess, numpy as np

F0, TIMES = 27.1875e6, 16                 # crystal frequency; x16 gives the 435 MHz beacon

def beacon(volts):
    """Radio frequency (Hz, measured from 435 MHz) when the shared line sits at `volts`."""
    Lm = 1 / ((2*np.pi*F0)**2 * 10e-15)     # makes the crystal resonate at F0
    open("xtal.cir", "w").write(f"""* crystal pulled by the shared line
Vline line 0 {volts}
Rb line k 100k
D1 0 k VARI
.model VARI D(Cjo=30p Vj=0.7 M=0.5 Is=1e-15)
Cc k osc 15p
Cosc osc 0 10p
Rdc osc 0 100Meg
Vac in 0 AC 1
Lm in a {Lm:.12e}
Cm a b 10f
Rm b osc 30
C0 in osc 3p
.control
set numdgt=14
ac lin 2001 {F0*(1 + 50e-6):.6f} {F0*(1 + 450e-6):.6f}
let x = imag(-1/i(vac))
wrdata xtal.txt x
.endc
.end
""")
    subprocess.run(["ngspice", "-b", "xtal.cir"], capture_output=True)
    x = np.loadtxt("xtal.txt")[:, 1]
    f = np.linspace(F0*(1 + 50e-6), F0*(1 + 450e-6), 2001)
    k = np.where((x[:-1] < 0) & (x[1:] >= 0))[0][0]       # reactance crosses zero = oscillation
    return (f[k] - x[k]*(f[k+1] - f[k])/(x[k+1] - x[k]))*TIMES - 435e6



import numpy as np, time, radiation_model as L
from sklearn.neural_network import MLPClassifier

NOISE = 0.1                                                   # mV
AGE   = (64 - np.arange(64))*L.DAYS_PER_SLOT                  # days from each slot to the reading
REF   = np.zeros((2, 64))                                     # 2 references, gates always low
OLD   = L.scrambled_code(24)                                  # the starting pattern

def missions(pattern, n, rng, size=None, surprise=False):
    """n simulated years, one storm each. surprise = parts and orbit differ from the model."""
    code = np.vstack([pattern, REF])
    slot = rng.integers(64, size=n)
    rad  = np.exp(rng.uniform(np.log(5), np.log(500), n)) if size is None else np.full(n, float(size))
    if surprise:
        bg, fade, low = rng.uniform(2, 9, (n, 1)), rng.uniform(0.1, 0.6, (n, 1, 1)), rng.uniform(0.8, 1.2, (n, 1, 1))
    else:
        bg, fade, low = np.full((n, 1), L.BACKGROUND), np.full((n, 1, 1), L.FADE_2Y), np.ones((n, 1, 1))
    dose = bg*rng.uniform(0.7, 1.3, (n, 64))
    dose[np.arange(n), slot] += rad
    scale = np.where(code > 0, L.D_HIGH, L.D_LOW)
    out = np.empty((n, 26))
    for i in range(0, n, 500):
        d = dose[i:i+500, None, :]/scale
        gain = 1 + L.PART_SPREAD*rng.standard_normal((len(d), 26, 2))
        k = np.where(code > 0, L.K_HIGH*gain[..., [0]], L.K_LOW*low[i:i+500]*gain[..., [1]])
        later = np.cumsum(d[..., ::-1], -1)[..., ::-1] - d
        f = np.clip(fade[i:i+500] + L.FADE_SPREAD*rng.standard_normal((len(d), 26, 1)), 0, 0.95)
        out[i:i+500] = (k*scale*(1 - np.exp(-d))*np.exp(-later)*(1 - L.fading(AGE, f))).sum(-1)
    out += NOISE*np.sqrt(2)*rng.standard_normal(out.shape)
    return out[:, :24] - out[:, 24:].mean(1, keepdims=True), slot

class Physics:
    """Tries every slot and storm size, for every background, fading and low-gate damage it is given."""
    def __init__(self, pattern, bgs=(3.3,), fades=(0.3,), lows=(1,), sizes=25):
        code = np.vstack([pattern, REF])
        rads = np.exp(np.linspace(np.log(5), np.log(500), sizes))
        F = np.array([[L.shifts(np.full(64, b) + r*(np.arange(64) == s), code, 1, g, f)
                       for b in bgs for f in fades for g in lows for r in rads] for s in range(64)])
        self.tries = F.shape[1]
        F = F.reshape(-1, 26)
        S = F[:, :24] - F[:, 24:].mean(1, keepdims=True)
        var = (0.075*F)**2 + 2*NOISE**2                       # expected error, squared
        shared = var[:, 24:].mean(1)/2                        # reference error hits all 24 together
        self.w = 1/var[:, :24]
        self.Sw, self.c = S*self.w, 1/(1/shared + self.w.sum(1))
        self.a, self.b = (S*self.Sw).sum(1), self.Sw.sum(1)
        self.k = -0.5*(np.log(var[:, :24]).sum(1) + np.log1p(shared*self.w.sum(1)))
    def __call__(self, V):
        """Score of each slot: 0 = most likely, more negative = less likely."""
        out = []
        for i in range(0, len(V), 500):
            v = V[i:i+500]
            miss = (v**2)@self.w.T - 2*v@self.Sw.T + self.a - self.c*(v@self.w.T - self.b)**2
            z = (self.k - 0.5*miss).reshape(len(v), 64, self.tries)
            top = z.max(2, keepdims=True)
            z = top[..., 0] + np.log(np.exp(z - top).sum(2))
            out.append(z - z.max(1, keepdims=True))
        return np.concatenate(out)

def percent(P, true):
    side = np.pad(P, ((0, 0), (1, 1)))
    return 100*np.mean(np.abs((P + side[:, :-2] + side[:, 2:]).argmax(1) - true) <= 1)
def chance(z): return np.exp(z)/np.exp(z).sum(1, keepdims=True)
def features(V, z):
    c = V - V.mean(1, keepdims=True); s = c.std(1, keepdims=True)
    return np.c_[c/s, np.log(s), np.clip(z, -20, 0)/5]        # readings + what physics thinks


# ---------------- evolve a better gate pattern for the physics decoder to read
KEEP = 1 - L.fading(AGE, L.FADE_2Y)
FAR  = np.abs(np.subtract.outer(np.arange(64), np.arange(64))) > 1
def confusion(c, rad=15):
    """How easily a 15 rad storm in one slot is mistaken for another slot. Lower is better."""
    rate = np.where(c > 0, L.K_HIGH, L.K_LOW)*KEEP
    w = 1/((0.075*(rate.sum(1)*L.BACKGROUND + rad*rate.mean(1)))**2 + 2*NOISE**2)
    shared = ((0.075*L.K_LOW*KEEP.sum()*L.BACKGROUND)**2 + 2*NOISE**2)/2
    m = rate*rad
    g, b = (m*w[:, None]).T@m, w@m
    g = g - np.outer(b, b)/(1/shared + w.sum())
    q = np.diag(g)
    return np.exp(-(q[:, None] + q - 2*g)/8)[FAR].sum()/64
def evolve(steps=40000, seed=1):
    rng = np.random.default_rng(seed)
    now, s = OLD.copy(), confusion(OLD)
    best, best_s, heat = now, s, 0.01*s
    for k in range(steps):
        new = now.copy()
        i, j = rng.integers(24), rng.integers(64)
        new[i, j] = 1 - new[i, j]                             # mutate: flip one gate in one slot
        t = confusion(new)
        if t < s or rng.random() < np.exp((s - t)/(heat*(1 - k/steps)**2 + 1e-9)):
            now, s = new, t                                   # keep it if better (or, early on, nearly as good)
            if s < best_s: best, best_s = now, s
    return best, best_s
t0 = time.time()
NEW, score = evolve()
print(f"Pattern evolved in {time.time() - t0:.0f} s: confusion {confusion(OLD):.1f} -> {score:.1f}, "
      f"gates high {100*OLD.mean():.0f}% -> {100*NEW.mean():.0f}% of the time")
with open("code.txt", "w") as f:                              # new pattern for the FPGA
    for s in range(64):
        f.write("".join(str(int(NEW[i, s])) for i in reversed(range(24))) + "\n")


WIDE = dict(bgs=(2.5, 4, 6, 8), fades=(0.17, 0.3, 0.42, 0.54), lows=(0.87, 1, 1.13), sizes=14)


# --- voltage -> frequency curve from the ngspice circuit
volt    = np.arange(1.30, 1.761, 0.02)
V_to_Hz = np.poly1d(np.polyfit(volt - 1.55, [beacon(v) for v in volt], 6))
FINE    = np.arange(1.30, 1.76, 0.0005)
Hz_to_V = lambda hz: np.interp(hz, V_to_Hz(FINE - 1.55), FINE)
RING    = np.array([24, *range(12), 25, *range(12, 24)])      # 24 and 25 are the references

# --- temperature over one orbit: 60 min of sunlight, 35 min of shadow
temp, T = np.zeros(5700), 0.0
for lap in range(5):
    for s in range(5700):
        T += ((30 if s < 3600 else -20) - T)/1200
        temp[s] = T

def damage(pattern, rng, size, surprise):
    """True damage (mV) of all 26 transistors after a year with one storm, and the storm's slot."""
    code, slot = np.vstack([pattern, REF]), int(rng.integers(64))
    bg, fade, low = (rng.uniform(2, 9), rng.uniform(0.1, 0.6), rng.uniform(0.8, 1.2)) if surprise else (L.BACKGROUND, L.FADE_2Y, 1)
    dose = bg*rng.uniform(0.7, 1.3, 64)
    dose[slot] += size
    part = 1 + L.PART_SPREAD*rng.standard_normal((2, 26, 1))
    f = np.clip(fade + L.FADE_SPREAD*rng.standard_normal((26, 1)), 0, 0.95)
    return L.shifts(dose, code, part[0], low*part[1], f), slot

def survey(mv, fresh, tempco, known, rng, hotter=0):
    """20 passes x 5 laps by radio. Returns the middle value of each transistor, in mV."""
    start = (rng.integers(0, 5700, 20)[:, None] + np.arange(5)*104).ravel()
    t   = start[:, None] + 4*np.arange(27)                    # 26 steps of 4 s + the next lap's reference
    who = np.append(RING, RING[0])
    now = temp[t % 5700] + hotter
    line = fresh[who] - 0.9954*mv[who]/1000 + tempco[who]*(now - 25)/1000
    hz = V_to_Hz(line - 1.55) - 0.3*435*(now - 25)            # crystal drift: 0.3 ppm per C
    hz = hz + 0.5*rng.standard_normal(hz.shape)               # jitter: 0.5 Hz, about 3x what I measured on real beacon recordings
    # sudden 30 Hz jump in 1 lap of 5, like CUTE-1
    hz = hz + 30*(rng.random((100, 1)) < 0.2)*(np.arange(27) >= rng.integers(1, 27, (100, 1)))
    k = np.arange(27)
    a, b, c = hz[:, [0]], hz[:, [13]], hz[:, [26]]
    ref = np.where(k < 13, a + (b - a)*k/13, b + (c - b)*(k - 13)/13)
    got = 1000*Hz_to_V(hz - ref + V_to_Hz(0.012))
    if known is not None:                                     # thermometer correction
        read = now.mean(1, keepdims=True) + rng.standard_normal((100, 1))      # on-board thermometer, +-1 C
        extra = known[who] - known[24:].mean()                # how this transistor differs from the references
        got = got - extra*(read - 25)
    mid = np.median(got, axis=0)
    out = np.zeros(26); out[RING] = mid[:26]
    return out[:24]

def run(pattern, decoder, size, surprise, n=300, **how):
    rng, V, true, miss = np.random.default_rng(5), [], [], []
    for _ in range(n):
        mv, slot = damage(pattern, rng, size, surprise)
        ideal = mv[:24] - mv[24:].mean()
        if how.get("perfect"):
            V.append(ideal + NOISE*rng.standard_normal(24))
        else:
            fresh  = 1.562 + 0.010*rng.standard_normal(26)    # parts start about 10 mV apart
            tempco = 2.0*(1 + 0.02*rng.standard_normal(26))   # mV per C, 2 % apart
            known  = tempco*(1 + 0.002*rng.standard_normal(26)) if how.get("fix") else None    # measured before launch, +-0.2 %
            got = (survey(np.zeros(26), fresh, tempco, known, rng)
                   - survey(mv, fresh, tempco, known, rng, how.get("hotter", 0)))
            miss.append(got - got.mean() - ideal + ideal.mean())
            V.append(got)
        true.append(slot)
    return percent(chance(decoder(np.array(V))), np.array(true)), np.std(miss) if miss else 0

SIZES = (10, 15, 20, 30, 50, 100)
wide_old, wide_new = Physics(OLD, **WIDE), Physics(NEW, **WIDE)
def row(name, pattern, decoder, surprise, **how):
    got = [run(pattern, decoder, s, surprise, **how) for s in SIZES]
    print(f"  {name:36}" + "".join(f"{p:6.0f}%" for p, _ in got) + (f"   {got[2][1]:.2f} mV" if got[2][1] else ""))
for title, surprise in (("A. Everything behaves as assumed", False), ("B. Conditions differ from the model", True)):
    print("\n" + title + "\n" + " "*38 + "".join(f"{s:4d}rad" for s in SIZES) + "   circuit error")
    row("old pattern, full circuit", OLD, wide_old, surprise)
    row("EVOLVED, full circuit", NEW, wide_new, surprise)
    row("  second survey 20 C hotter", NEW, wide_new, surprise, hotter=20)
    row("  20 C hotter + thermometer", NEW, wide_new, surprise, hotter=20, fix=True)
    row("EVOLVED, circuit + thermometer", NEW, wide_new, surprise, fix=True)
    row("EVOLVED, perfect electronics", NEW, wide_new, surprise, perfect=True)
