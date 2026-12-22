"""Osciloscopio del buck HIL: captura 1024 muestras de iL, vC y la compuerta y las grafica.

Uso:   python scope.py COM7 ripple     rizado en regimen permanente (CCM)
       python scope.py COM7 dcm        conduccion discontinua (carga ligera)
       python scope.py COM7 duty       escalon de duty 0.3 -> 0.6
       python scope.py COM7 load       escalon de carga 5 -> 2.5 ohm
Opciones (todas opcionales):  --L uH  --C uF  --R ohm  --duty d  --vin V  --tag texto
   ej.  python scope.py COM7 ripple --L 100 --C 220 --tag L100_C220
Si no pones opciones usa L=47 uH, C=100 uF, Vin=12 V (y R/duty propios de cada caso).
Requiere:  pip install pyserial matplotlib
"""
import argparse
import csv
import time

from hil import BuckHIL


def settle(hil, seconds=0.5):
    time.sleep(seconds)


def run_case(hil, name, a):
    L = (a.L if a.L else 47.0) * 1e-6
    C = (a.C if a.C else 100.0) * 1e-6
    vin = a.vin if a.vin else 12.0
    hil.configure(L=L, C=C, R=5.0, rL=0.05, vin=vin)
    hil.ctrl(reset=True)
    time.sleep(0.05)
    hil.ctrl(run=True, stream=False)
    par = f"L={L*1e6:.0f} uH, C={C*1e6:.0f} uF, Vin={vin:g} V"

    if name == "ripple":
        R = a.R if a.R else 5.0
        d = a.duty if a.duty else 0.417
        hil.set_load(R)
        hil.set_duty(d)
        settle(hil)
        return hil.capture(lambda: hil.set_duty(d), decim=2), f"Rizado en regimen permanente (R={R:g}, D={d:g}; {par})"
    if name == "dcm":
        R = a.R if a.R else 50.0
        d = a.duty if a.duty else 0.3
        hil.set_load(R)
        hil.set_duty(d)
        settle(hil)
        return hil.capture(lambda: hil.set_duty(d), decim=2), f"Conduccion discontinua (R={R:g}, D={d:g}; {par})"
    if name == "duty":
        hil.set_duty(0.3)
        settle(hil)
        return hil.capture(lambda: hil.set_duty(0.6), decim=32), f"Escalon de duty 0.3 -> 0.6 (R=5; {par})"
    if name == "load":
        hil.set_duty(0.417)
        settle(hil)
        return hil.capture(lambda: hil.set_load(2.5), decim=32), f"Escalon de carga 5 -> 2.5 ohm (D=0.417; {par})"
    raise SystemExit(f"Caso desconocido: {name}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("port", nargs="?", default="COM7")
    ap.add_argument("name", nargs="?", default="ripple")
    ap.add_argument("--L", type=float, help="inductor en uH")
    ap.add_argument("--C", type=float, help="capacitor en uF")
    ap.add_argument("--R", type=float, help="carga en ohm (ripple, dcm)")
    ap.add_argument("--duty", type=float, help="duty (ripple, dcm)")
    ap.add_argument("--vin", type=float, help="tension de entrada en V")
    ap.add_argument("--tag", default="", help="texto para el nombre de los archivos")
    a = ap.parse_args()
    port, name = a.port, a.name
    tag = f"_{a.tag}" if a.tag else ""

    hil = BuckHIL(port)
    (t, iL, vC, g), title = run_case(hil, name, a)
    hil.ctrl(run=True, stream=True)              # el convertidor sigue con los ultimos parametros
    hil.ser.close()

    csv_name = f"captura_{name}{tag}.csv"
    with open(csv_name, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["t_s", "iL_A", "vC_V", "gate"])
        w.writerows(zip(t, iL, vC, g))
    print(f"Guardado {csv_name}")
    print(f"iL: min {min(iL):.3f}  max {max(iL):.3f}  pp {max(iL) - min(iL):.3f} A")
    print(f"vC: min {min(vC):.4f}  max {max(vC):.4f}  pp {1000 * (max(vC) - min(vC)):.1f} mV")

    import matplotlib.pyplot as plt
    tu = [x * 1e6 if name in ("ripple", "dcm") else x * 1e3 for x in t]
    unit = "us" if name in ("ripple", "dcm") else "ms"
    fig, ax = plt.subplots(3, 1, sharex=True, figsize=(10, 7),
                           gridspec_kw={"height_ratios": [3, 3, 1]})
    ax[0].plot(tu, iL); ax[0].set_ylabel("iL [A]"); ax[0].grid(True)
    ax[1].plot(tu, vC); ax[1].set_ylabel("vC [V]"); ax[1].grid(True)
    ax[2].step(tu, g, where="post"); ax[2].set_ylabel("gate"); ax[2].set_xlabel(f"t [{unit}]")
    ax[2].set_yticks([0, 1]); ax[2].grid(True)
    ax[0].set_title(title)
    fig.tight_layout()
    png = f"captura_{name}{tag}.png"
    fig.savefig(png, dpi=130)
    print(f"Guardado {png}")
    plt.show()


if __name__ == "__main__":
    main()
