"""Deja el buck HIL corriendo (para medir con el osciloscopio) y permite cambiar parametros en vivo.

Uso:   python hold.py COM7 [duty] [R]        ej.  python hold.py COM7 0.417 5
Comandos (escribe y pulsa Enter):
   d 0.5      duty (0 a 1)
   r 2.5      carga R en ohm
   v 12       tension de entrada en V
   l 100      inductor en uH
   c 220      capacitor en uF
   q          salir DEJANDO el convertidor corriendo
   stop       apagar el convertidor y salir
El convertidor sigue en la FPGA aunque cierres este programa; solo se detiene con 'stop'
o al apagar la placa.
"""
import sys

import hil
from hil import BuckHIL, DT, REG, F, coef


def main():
    port = sys.argv[1] if len(sys.argv) > 1 else hil.PORT
    duty = float(sys.argv[2]) if len(sys.argv) > 2 else 0.417
    R = float(sys.argv[3]) if len(sys.argv) > 3 else 5.0

    h = BuckHIL(port)
    h.configure(L=47e-6, C=100e-6, R=R, rL=0.05, vin=12.0)
    h.ctrl(reset=True)
    import time
    time.sleep(0.05)
    h.ctrl(run=True, stream=False)
    h.set_duty(duty)
    print(f"Corriendo: duty={duty}, R={R} ohm, L=47 uH, C=100 uF, Vin=12 V")
    print("Comandos: d <duty> | r <ohm> | v <V> | l <uH> | c <uF> | q | stop")

    vin = 12.0
    while True:
        try:
            line = input("> ").strip().lower().split()
        except (EOFError, KeyboardInterrupt):
            line = ["q"]
        if not line:
            continue
        cmd = line[0]
        try:
            if cmd == "q":
                break
            if cmd == "stop":
                h.set_duty(0.0)
                h.ctrl(run=False, stream=False)
                break
            val = float(line[1])
            if cmd == "d":
                h.set_duty(val)
            elif cmd == "r":
                h.set_load(val)
            elif cmd == "v":
                vin = val
                h.write(REG["VIN"], round(vin * (1 << F)))
            elif cmd == "l":
                h.L = val * 1e-6
                h.write(REG["KL"], coef(DT / h.L, "kL"))
                h.write(REG["KR"], coef(DT * h.rL / h.L, "kR"))
            elif cmd == "c":
                h.C = val * 1e-6
                h.write(REG["KC"], coef(DT / h.C, "kC"))
                h.set_load(h.R)                  # kG depende de R y C
            else:
                print("Comando desconocido")
                continue
            print(f"  ok  (R={h.R} ohm, L={h.L*1e6:.0f} uH, C={h.C*1e6:.0f} uF, Vin={vin} V)")
        except (ValueError, IndexError) as e:
            print(f"  error: {e}")
    h.ser.close()


if __name__ == "__main__":
    main()
