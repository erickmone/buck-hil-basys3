"""Modelo bit-exacto (punto fijo) del buck HIL y referencia en flotante.

Convenciones (deben coincidir con buck_hil.v):
  - Reloj 100 MHz, ventana de modelo = 16 ciclos -> dt = 160 ns
  - Estados iL, vC: enteros con signo de 25 bits, Q5.19 (19 bits fraccionarios)
  - Coeficientes kL,kR,kC,kG: enteros sin signo de 17 bits de magnitud, Q0.24
  - Producto: (coef * estado + 2^23) >> 24  (redondeo al más cercano)
"""
import numpy as np

FCLK = 100e6
NCLK = 16                      # ciclos de reloj por paso del modelo
DT = NCLK / FCLK               # 160 ns
F = 19                         # bits fraccionarios de los estados
CF = 24                        # bits fraccionarios de los coeficientes
W = 25                         # ancho de los estados
CMAX = (1 << 17) - 1           # coeficiente máximo (18 bits con signo)
SMAX, SMIN = (1 << (W - 1)) - 1, -(1 << (W - 1))


def to_state(x):
    return int(round(x * (1 << F)))


def from_state(n):
    return n / (1 << F)


def coefficients(L, C, R, rL):
    """Devuelve los coeficientes enteros (kL, kR, kC, kG) y avisa si se saturan."""
    vals = {"kL": DT / L, "kR": DT * rL / L, "kC": DT / C, "kG": DT / (R * C)}
    out = {}
    for name, v in vals.items():
        q = int(round(v * (1 << CF)))
        if q > CMAX:
            raise ValueError(f"{name}={v:.3e} no cabe (máx {CMAX / (1 << CF):.3e}); "
                             "L o C demasiado pequeños para dt=160 ns")
        out[name] = q
    return out


def rnd_shift(p):
    return (p + (1 << (CF - 1))) >> CF


def sat(x):
    return max(SMIN, min(SMAX, x))


def simulate_fpga(coefs_by_window, vin, duty_by_window, nwin, period=1000):
    """coefs_by_window(k) -> dict de coeficientes, duty_by_window(k) -> duty en ciclos.
    Devuelve arrays (iL, vC) en unidades físicas, una muestra por ventana."""
    vin_raw = to_state(vin)
    iL = vC = 0
    vin_eff = 0
    gate_any = False
    iLs, vCs = np.zeros(nwin), np.zeros(nwin)
    for k in range(nwin):
        c = coefs_by_window(k)
        duty = duty_by_window(k)
        # --- cálculo con los datos de la ventana anterior ---
        dL = rnd_shift(c["kL"] * (vin_eff - vC))
        dR = rnd_shift(c["kR"] * iL)
        dG = rnd_shift(c["kG"] * vC)
        t = iL + dL - dR
        if (not gate_any) and t < 0:
            t = 0
        iL = sat(t)
        dC = rnd_shift(c["kC"] * iL)
        vC = sat(vC + dC - dG)
        iLs[k], vCs[k] = from_state(iL), from_state(vC)
        # --- acumulación de la compuerta en esta ventana ---
        n_hi = 0
        for j in range(NCLK):
            if ((k * NCLK + j) % period) < duty:
                n_hi += 1
        vin_eff = (n_hi * vin_raw) >> 4
        gate_any = n_hi > 0
    return iLs, vCs


def simulate_ref(L, C, R_by_t, rL, vin, duty_by_t, t_end, period=1000, sub=1):
    """Referencia en flotante: mismo esquema semi-implícito pero a 10 ns (1 ciclo)."""
    dt = 1.0 / FCLK / sub
    n = int(round(t_end * FCLK * sub))
    iL = vC = 0.0
    step = NCLK * sub
    nwin = n // step
    iLs, vCs = np.zeros(nwin), np.zeros(nwin)
    for i in range(n):
        t = i * dt
        gate = ((i // sub) % period) < duty_by_t(t)
        R = R_by_t(t)
        v = (vin if gate else 0.0) - vC - rL * iL
        iL_new = iL + dt / L * v
        if (not gate) and iL_new < 0:
            iL_new = 0.0
        iL = iL_new
        vC = vC + dt / C * (iL - vC / R)
        if (i + 1) % step == 0:
            iLs[(i + 1) // step - 1] = iL
            vCs[(i + 1) // step - 1] = vC
    return iLs, vCs
