import sys, types; sys.modules["serial"] = types.SimpleNamespace(Serial=None)
import struct, time
import hil

class FakeSerial:
    def __init__(self, *a, **k):
        self.written = bytearray(); self.rx = bytearray(); self.in_waiting = 0
    def write(self, b): self.written += b
    def reset_input_buffer(self): pass
    def read(self, n):
        out = bytes(self.rx[:n]); del self.rx[:n]; self.in_waiting = len(self.rx); return out
    def close(self): pass
    def feed(self, data): self.rx += data; self.in_waiting = len(self.rx)

def packet(iL, vC):
    d = struct.pack(">ii", round(iL * (1 << 19)), round(vC * (1 << 19)))
    chk = 0
    for b in d: chk ^= b
    return bytes([0xAA]) + d + bytes([chk])

hil.serial.Serial = FakeSerial
h = hil.BuckHIL("COMX")
h.ser.written.clear()
h.configure(L=47e-6, C=100e-6, R=5.0, rL=0.05, vin=12.0, stream_ms=2.0)
frames = [bytes(h.ser.written[i:i+6]) for i in range(0, len(h.ser.written), 6)]
assert all(f[0] == 0xA5 for f in frames) and len(h.ser.written) % 6 == 0
regs = {f[1]: struct.unpack(">I", f[2:])[0] for f in frames}
print("registros escritos:", regs)
assert regs[2] == 6291456 and regs[3] == 57114 and regs[4] == 2856 and regs[5] == 26844 and regs[6] == 5369
assert regs[7] == 200 and regs[8] == 1008

# telemetria con basura delante, un paquete corrupto y valores negativos
h.ser.feed(bytes([0x12, 0xAA, 0x01]) + packet(0.99, 4.95) + b"\xAA" + bytes([1]*8) + bytes([0x55]) + packet(-0.05, 4.95) + packet(1.0, 5.0))
iL, vC = h.read_samples(0.2)
print("iL:", [round(x, 4) for x in iL], " vC:", [round(x, 4) for x in vC])
assert len(iL) == 3 and abs(iL[0]-0.99) < 1e-5 and abs(iL[1]+0.05) < 1e-5

# duty y ctrl
h.ser.written.clear(); h.set_duty(0.417); h.ctrl(run=True, stream=True)
print("duty/ctrl:", h.ser.written.hex(" "))
assert h.ser.written[:6] == bytes([0xA5, 1]) + struct.pack(">I", 420)
assert h.ser.written[6:] == bytes([0xA5, 0]) + struct.pack(">I", 3)
# rango de coeficientes
try:
    hil.coef(hil.DT / 10e-6, "kL"); print("ERROR: debio fallar")
except ValueError as e: print("L=10uH rechazado correctamente:", str(e)[:50])
print("TODO OK")
