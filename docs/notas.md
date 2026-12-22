# Notas técnicas

## Reglas del Makefile de openXC7 (errores ya encontrados)

- Debe tener `FAMILY`, `PART`, `BOARD`, `PROJECT` y `CHIPDB` y terminar con `include ../openXC7.mk`. Sin `FAMILY` y `PART` falla la generación del chipdb ("generating chipdb for ()").
- El módulo superior debe llamarse igual que `PROJECT`, y debe haber `PROJECT.v` y `PROJECT.xdc` en la carpeta.
- nextpnr-xilinx no acepta comodines en el XDC: cada puerto lleva su `IOSTANDARD`.
- `openFPGALoader` necesita `-b basys3`; sin eso detecta la FPGA como vacía.
- No se usa Digilent Adept: el instalador está retirado.

## Diseño

- Estados `iL` y `vC` en Q5.19 (25 bits con signo). Coeficientes Q0.24 de 17 bits: `kL=dt/L`, `kR=dt·rL/L`, `kC=dt/C`, `kG=dt/(R·C)`, con `dt = 160 ns`.
- Un paso del modelo = ventana de 16 ciclos con un multiplicador compartido; la compuerta se promedia en la ventana (resolución de duty de 10 ns). En modo discontinuo `iL` se recorta a 0 si la compuerta estuvo apagada toda la ventana.
- El periodo de PWM debe ser múltiplo de 16 ciclos; con 1000 el modelo se desviaba ≈1 % en conducción discontinua.
- Timing: nextpnr reporta ≈136 MHz de frecuencia máxima con display y osciloscopio (v1: 168 MHz; objetivo 100 MHz).
- Pines: clk W5, UART RX B18 / TX A18, LD0 U16 / LD1 E19 / LD2 U19, `gate_ext` J1 (Pmod JA1), display seg = W7 W6 U8 V8 U5 V5 U7, dp V7, an = U2 U4 V4 W4, Pmod JB = A14 A16 B15 B16.

## Osciloscopio interno

Buffer circular de 1024 muestras en BRAM (33 bits: iL[24:9], vC[24:9], gate; ≈1 mV de resolución), 128 muestras de pre-disparo y 896 de post-disparo. El disparo es una escritura por UART a DUTY, VIN o KG después de armar. Volcado: `CC | 1024 × 5 bytes | XOR` (5122 bytes, ≈0.45 s).

## Validación

Modelo de referencia en Python (`python/buck_model.py`, bit-exacto con la FPGA) contra simulación en flotante a 10 ns: error de vC de 7 mV como máximo en 5 casos (CCM, DCM, carga ligera, escalón de carga, escalón de duty). Resultados en hardware en el `README.md`.

## Pendientes

- Simulación cocotb/Verilator del Verilog (no se probó con simulador; se validó con el modelo bit-exacto y en la placa).
- Modelo con pérdidas (caída del diodo, resistencia del interruptor).
- UART más rápida (921600 baudios, `CLKS_PER_BIT = 108`).
