from pathlib import Path
import numpy as np, time
from sklearn.neural_network import MLPClassifier

HERE = Path(__file__).resolve().parent.parent / "fpga"          # the gate pattern lives with the FPGA design
SL, AGE = np.arange(64), (64 - np.arange(64))*365/64            # slot numbers, age of each slot in days
K_HI, D_HI, K_LO, D_LO = 0.1167, 7200.0, 0.0378, 25000.0        # measured CD4007 values from phase 1
BG, FADE, NOISE = 3.3, 0.30, 0.1                                # rad per slot, charge lost, mV per reading
FADED = np.log1p(AGE)/np.log1p(660.0)
CODE = np.array([[int(b) for b in line.strip()] for line in open(HERE / "code.txt")], float).T     # 24 transistors x 64 slots
CODE = np.vstack([CODE, np.zeros((2, 64))])                     # plus the two references

def fly(n, rng, size=None, kind=None, world="varied"):
    """Simulate n dead satellites. kind: 0 no storm, 1 storm earlier, 2 storm at power loss,
       3 storm after power loss, 4 one storm earlier and another at power loss, 5 two storms earlier"""
    t = rng.integers(8, 60, n); r = np.arange(n)                # t = last slot with power
    kind = rng.choice(6, n, p=[1/6, 1/4, 1/4, 1/6, 1/12, 1/12]) if kind is None else np.full(n, kind)
    rad = np.exp(rng.uniform(np.log(5), np.log(300), n)) if size is None else np.full(n, float(size))
    lo, hi = {"known": (BG, BG), "varied": (2, 9), "unseen": (9, 14), "bad parts": (2, 9)}[world]
    bg = rng.uniform(lo, hi, n)
    fade, low = (np.full(n, FADE), np.ones(n)) if world == "known" else (rng.uniform(.1, .6, n), rng.uniform(.8, 1.2, n))
    part, noise = (.04, .2) if world in ("unseen", "bad parts") else (.02, NOISE)
    off = rng.integers(0, 2, n)                                 # how unpowered gates behave: not known, so mixed
    dose = bg[:, None]*rng.uniform(.7, 1.3, (n, 64))
    a = kind == 5; dose[r[a], (rng.random(a.sum())*(t[a]-3)).astype(int)] += rad[a]
    a = (kind == 1) | (kind >= 4); dose[r[a], (rng.random(a.sum())*(t[a]-3)).astype(int)] += rad[a]
    u = rng.uniform(0, 1, n)                                    # share of the storm that lands before the power goes
    a = (kind == 2) | (kind == 4); dose[r[a], t[a]] += rad[a]*u[a]; dose[r[a], t[a]+1] += rad[a]*(1-u[a])
    a = kind == 3; dose[r[a], (t[a]+1+rng.random(a.sum())*(63-t[a])).astype(int)] += rad[a]
    out = np.empty((n, 26))
    for i in range(0, n, 1000):
        q = slice(i, i+1000); m = len(t[q])
        C = np.where(SL <= t[q, None, None], CODE, off[q, None, None])       # pattern until t, then frozen
        sc = np.where(C > 0, D_HI, D_LO); d = dose[q][:, None]/sc
        g = 1 + part*rng.standard_normal((m, 26, 2))
        K = np.where(C > 0, K_HI*g[..., [0]], K_LO*low[q, None, None]*g[..., [1]])
        later = np.cumsum(d[..., ::-1], -1)[..., ::-1] - d
        f = np.clip(fade[q, None, None] + 0.05*rng.standard_normal((m, 26, 1)), 0, .95)
        out[q] = (K*sc*(1-np.exp(-d))*np.exp(-later)*(1 - f*FADED)).sum(-1)
    return out + noise*np.sqrt(2)*rng.standard_normal((n, 26)), t, np.array([0, 1, 2, 0, 2, 1])[kind]

def prepare():
    """expected shifts for every last slot t, background, fading and frozen gate state"""
    T = {}
    for t in range(64):
        T[t] = []
        for off in (0, 1):
            c = np.where(SL <= t, CODE, off); sc = np.where(c > 0, D_HI, D_LO)
            for b in (2.5, 4, 6, 8):
                for f in (.17, .36, .54):
                    k = np.where(c > 0, K_HI, K_LO)*(1 - f*FADED); d = b/sc
                    later = np.cumsum(d[:, ::-1], 1)[:, ::-1] - d
                    B = (k*sc*(1-np.exp(-d))*np.exp(-later)).sum(1); M = (k*np.exp(-later)).T[:t+1]
                    T[t].append((B[:24]-B[24:].mean(), M[:, :24]-M[:, 24:].mean(1, keepdims=True)))
    return T
TABLE = prepare()

I, J = np.triu_indices(64, 2)                                   # every pair of slots at least 2 apart
def physics(V26, t):
    """log chance of: no storm before the loss, storm(s) earlier only, storm at the loss. Tries one and two storms"""
    ref = V26[:, 24:].mean(1); V = V26[:, :24] - ref[:, None]; n = len(V); Z = np.empty((n, 3))
    var = (.075*np.clip(V26[:, :24], .05, None))**2 + 2*NOISE**2; w = 1/var
    sh = ((.075*ref)**2 + 2*NOISE**2)/2; c = 1/(1/sh + w.sum(1))
    k0 = -.5*(np.log(var).sum(1) + np.log1p(sh*w.sum(1))); size = lambda a: np.log(np.clip(a, 5, None)*np.log(100))
    for tt in np.unique(t):
        i = np.where(t == tt)[0]; wi, ci = w[i], c[i]
        ok = J <= tt; a_, b_ = I[ok], J[ok]
        e0 = np.full(len(i), -np.inf); e1 = np.full((len(i), tt+1), -np.inf); e2 = np.full((len(i), len(a_)), -np.inf)
        for B, m in TABLE[tt]:
            r = V[i]-B; rw = r*wi; rs = rw.sum(1)
            base = k0[i] - .5*((r*rw).sum(1) - ci*rs**2); e0 = np.logaddexp(e0, base)
            mw = wi@m.T; p = rw@m.T - (ci*rs)[:, None]*mw
            q = np.clip(wi@(m*m).T - ci[:, None]*mw**2, 1e-9, None); a = p/q                # best size of one storm, rad
            e1 = np.logaddexp(e1, np.where(a > 3, base[:, None] + .5*p*a + .5*np.log(2*np.pi/q) - size(a), -np.inf))
            g = wi@(m[a_]*m[b_]).T - ci[:, None]*mw[:, a_]*mw[:, b_]
            pa, pb, qa, qb = p[:, a_], p[:, b_], q[:, a_], q[:, b_]; det = np.clip(qa*qb - g*g, 1e-9, None)
            sa, sb = (pa*qb - pb*g)/det, (pb*qa - pa*g)/det                                 # best sizes of two storms
            e2 = np.logaddexp(e2, np.where((sa > 3) & (sb > 3), base[:, None] + .5*(sa*pa + sb*pb) + np.log(2*np.pi)
                                           - .5*np.log(det) - size(sa) - size(sb), -np.inf))
        lse = np.logaddexp.reduce; last = b_ >= tt-1
        one, two = np.log(.75), np.log(.25)                     # one storm is taken as 3 times as likely as two
        Z[i, 0] = e0
        Z[i, 1] = np.logaddexp(lse(e1[:, :tt-1], 1) - np.log(tt-1) + one, lse(e2[:, ~last], 1) - np.log((~last).sum()) + two)
        Z[i, 2] = np.logaddexp(lse(e1[:, tt-1:], 1) - np.log(2) + one, lse(e2[:, last], 1) - np.log(last.sum()) + two)
    return Z - np.logaddexp.reduce(Z, 1)[:, None]

def clues(V26, t, z):
    """what the network sees: shifts, shifts relative to the pattern of the last two slots, and the physics answer"""
    V = V26[:, :24] - V26[:, 24:].mean(1, keepdims=True); s = V.std(1, keepdims=True); U = (V - V.mean(1, keepdims=True))/s
    c0, c1 = CODE[:24, t].T - .25, CODE[:24, t-1].T - .25
    return np.c_[U, U*c0, U*c1, (U*c0).mean(1)*5, (U*c1).mean(1)*5, np.log(s), np.log(np.clip(V26[:, 24:].mean(1), .1, None)), t/32-1, np.clip(z, -12, 0)/4]

# ---- train three small networks as a second opinion
t0 = time.time(); rng = np.random.default_rng(0)
V, t, y = fly(20000, rng); X = clues(V, t, physics(V, t)); print("training satellites ready,", round(time.time()-t0), "s", flush=True)
nets = [MLPClassifier((128, 64), early_stopping=True, n_iter_no_change=6, max_iter=60, batch_size=512, alpha=1e-2,
                      random_state=s).fit(X, y) for s in range(3)]

def autopsy(V26, t):
    """2 = CERTAIN (physics at least 90% sure), 1 = LIKELY (only the network is), 0 = no claim"""
    z = physics(V26, t); net = np.mean([m.predict_proba(clues(V26, t, z)) for m in nets], 0)
    return np.where(np.exp(z[:, 2]) >= .9, 2, np.where(net[:, 2] >= .9, 1, 0))

# ---- test on new satellites: did a storm coincide with the power loss?
print("\nconditions  storm | storm at loss: CERTAIN  LIKELY  no claim | no storm at loss: wrongly CERTAIN  wrongly LIKELY")
total = {}
for world in ("known", "varied", "bad parts", "unseen"):
    rng = np.random.default_rng(100)
    for size in (15, 30, 60, 100):
        yes = np.concatenate([autopsy(*fly(200, rng, size, k, world)[:2]) for k in (2, 4)])          # storm at loss
        no  = np.concatenate([autopsy(*fly(200, rng, size, k, world)[:2]) for k in (0, 1, 3, 5)])    # everything else
        print("%-10s %3d rad |                %5.1f%%  %5.1f%%    %5.1f%% |                      %3d of 800      %3d of 800" % (world, size,
              100*(yes == 2).mean(), 100*(yes == 1).mean(), 100*(yes == 0).mean(), (no == 2).sum(), (no == 1).sum()), flush=True)
        total[world] = total.get(world, 0) + np.array([(yes == 2).sum(), (no == 2).sum(), (yes == 1).sum(), (no == 1).sum()])
S = sum(total.values())
print("\nCERTAIN verdicts: %d right, %d wrong     LIKELY verdicts: %d right, %d wrong" % tuple(S)); print(round(time.time()-t0), "s")