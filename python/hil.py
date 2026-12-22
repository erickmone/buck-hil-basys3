"""Control y telemetria del buck HIL en la Basys 3 (solo requiere pyserial)."""
import struct
import sys
import time

import serial

PORT = "COM7"            # <- cambia al puerto que te muestre el Administrador de dispositivos
BAUD = 115200

FCLK = 100e6
NCLK = 16                # ciclos por paso del modelo
DT = NCLK / FCLK         # 160 ns
F = 19                   # bits fraccionarios de iL y vC (Q5.19)
CF = 24                  # bits fraccionarios de los coeficientes (Q0.24)
CMAX = (1 << 17) - 1
PWM_PERIOD = 1008        # ciclos de reloj (multiplo de 16) -> 99.2 kHz

REG = dict(CTRL=0, DUTY=1, VIN=2, KL=3, KR=4, KC=5, KG=6, STREAM=7, PERIOD=8, DECIM=9, CAP=10)

CAP_N = 1024             # muestras del osciloscopio
CAP_PRE = 128            # muestras antes del disparo


def coef(value, name):
    q = round(value * (1 << CF))
    if not 0 <= q <= CMAX:
        raise ValueError(f"{name}={value:.3e} fuera de rango (L y C deben ser >= ~21 uH / 21 uF)")
    return q


class BuckHIL:
    def __init__(self, port=PORT, baud=BAUD):
        self.ser = serial.Serial(port, baud, timeout=0.05)
        time.sleep(0.1)
        self.ser.write(bytes(6))              # vacia un comando a medias (si lo hubiera)
        time.sleep(0.05)
        self.ser.reset_input_buffer()
        self.L = self.C = self.R = self.rL = None

    # --- bajo nivel ---
    def write(self, addr, value):
        self.ser.write(bytes([0xA5, addr]) + struct.pack(">I", value & 0xFFFFFFFF))

    def ctrl(self, run=False, stream=False, ext=False, reset=False):
        self.write(REG["CTRL"], int(run) | int(stream) << 1 | int(ext) << 2 | int(reset) << 3)

    # --- parametros del convertidor ---
    def configure(self, L, C, R, rL, vin, stream_ms=2.0):
        self.L, self.C, self.R, self.rL = L, C, R, rL
        self.write(REG["VIN"], round(vin * (1 << F)))
        self.write(REG["KL"], coef(DT / L, "kL"))
        self.write(REG["KR"], coef(DT * rL / L, "kR"))
        self.write(REG["KC"], coef(DT / C, "kC"))
        self.write(REG["PERIOD"], PWM_PERIOD)
        self.write(REG["STREAM"], round(stream_ms * 100))      # unidades de 10 us
        self.set_load(R)

    def set_load(self, R):
        self.R = R
        self.write(REG["KG"], coef(DT / (R * self.C), "kG"))

    def set_duty(self, d):
        d = min(max(d, 0.0), 1.0)
        self.write(REG["DUTY"], round(d * PWM_PERIOD))

    # --- telemetria ---
    def read_samples(self, seconds):
        """Lee el flujo de telemetria durante 'seconds'. Devuelve (iL, vC) en A y V."""
        buf, iL, vC = bytearray(), [], []
        t_end = time.time() + seconds
        while time.time() < t_end:
            buf += self.ser.read(self.ser.in_waiting or 1)
            while len(buf) >= 10:
                if buf[0] != 0xAA:
                    del buf[0]
                    continue
                chk = 0
                for b in buf[1:9]:
                    chk ^= b
                if chk != buf[9]:
                    del buf[0]
                    continue
                i_raw, v_raw = struct.unpack(">ii", bytes(buf[1:9]))
                iL.append(i_raw / (1 << F))
                vC.append(v_raw / (1 << F))
                del buf[:10]
        return iL, vC

    # --- osciloscopio ---
    def capture(self, action, decim=4, timeout=3.0):
        """Arma el buffer, ejecuta action() (que debe escribir DUTY, VIN o KG: eso dispara)
        y devuelve (t, iL, vC, gate). t en segundos, con 0 en el disparo.
        decim = ventanas de 160 ns entre muestras (1024 muestras en total)."""
        self.ctrl(run=True, stream=False)         # sin telemetria mientras se captura
        time.sleep(0.05)
        self.ser.reset_input_buffer()
        self.write(REG["DECIM"], decim)
        self.write(REG["CAP"], 0b111)             # armar + esperar evento + volcar al terminar
        time.sleep(0.02)                          # llena el pre-disparo
        action()
        need = 1 + CAP_N * 5 + 1
        buf = bytearray()
        t_end = time.time() + timeout
        while len(buf) < need and time.time() < t_end:
            buf += self.ser.read(need - len(buf))
        if len(buf) < need:
            raise RuntimeError(f"Volcado incompleto: {len(buf)}/{need} bytes (el disparo no ocurrio?)")
        return parse_capture(bytes(buf), decim)

    def mean(self, seconds):
        iL, vC = self.read_samples(seconds)
        if not vC:
            raise RuntimeError("No llegaron datos de telemetria (revisa puerto, bitstream y stream)")
        return sum(iL) / len(iL), sum(vC) / len(vC), len(vC)

    def stop(self):
        self.set_duty(0.0)
        self.ctrl(run=False, stream=False)
        self.ser.close()


def parse_capture(buf, decim):
    """Decodifica CC | 1024 x (iL16, vC16, gate) | XOR."""
    if buf[0] != 0xCC:
        raise RuntimeError("El volcado no empieza con 0xCC")
    data = buf[1:-1]
    chk = 0
    for b in data:
        chk ^= b
    if chk != buf[-1]:
        raise RuntimeError("Checksum del volcado incorrecto")
    scale = 1 << (F - 9)                           # los 16 bits son los bits 24..9 del Q5.19
    t, iL, vC, g = [], [], [], []
    for k in range(CAP_N):
        i_raw, v_raw, gate = struct.unpack(">hhB", data[5 * k:5 * k + 5])
        t.append((k - CAP_PRE) * decim * DT)
        iL.append(i_raw / scale)
        vC.append(v_raw / scale)
        g.append(gate & 1)
    return t, iL, vC, g


# Valores esperados (modelo validado, R=5 ohm, Vin=12 V, L=47uH, C=100uF, rL=50 mohm)
ESPERADO = {0.2: (0.476, 2.381), 0.3: (0.712, 3.560), 0.4: (0.950, 4.750),
            0.5: (1.188, 5.941), 0.6: (1.426, 7.131)}


def main():
    port = sys.argv[1] if len(sys.argv) > 1 else PORT
    hil = BuckHIL(port)
    hil.configure(L=47e-6, C=100e-6, R=5.0, rL=0.05, vin=12.0, stream_ms=2.0)
    hil.ctrl(reset=True)
    time.sleep(0.05)
    hil.ctrl(run=True, stream=True)

    print("duty   iL medio [A]  vC medio [V]   esperado iL / vC   muestras")
    for d, (ie, ve) in ESPERADO.items():
        hil.set_duty(d)
        hil.read_samples(0.25)                    # deja que el sistema se asiente
        i, v, n = hil.mean(0.30)
        print(f"{d:4.2f}   {i:8.3f}      {v:8.3f}       {ie:5.3f} / {ve:5.3f}       {n}")

    print("\nEscalon de carga con duty=0.417: R=5 -> 2.5 ohm  (esperado ~4.95 V -> ~4.90 V)")
    hil.set_load(5.0)
    hil.set_duty(0.417)
    hil.read_samples(0.25)
    i, v, _ = hil.mean(0.30)
    print(f"  R=5.0 : iL={i:.3f} A  vC={v:.3f} V")
    hil.set_load(2.5)
    hil.read_samples(0.25)
    i, v, _ = hil.mean(0.30)
    print(f"  R=2.5 : iL={i:.3f} A  vC={v:.3f} V")
    hil.stop()


if __name__ == "__main__":
    main()
