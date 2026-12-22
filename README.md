# Buck HIL en Basys 3 con herramientas abiertas

*Hardware-in-the-loop* de un convertidor reductor (buck) CD-CD en una **Digilent Basys 3**
(Artix-7 XC7A35T-1CPG236C, reloj de 100 MHz), construido solo con herramientas abiertas
(**openXC7**: Yosys + nextpnr-xilinx + Project X-Ray) y sin Vivado. Pensado para probar después
un controlador externo (microcontrolador) conectado a la FPGA.

![estado](https://img.shields.io/badge/estado-validado%20en%20hardware-green)

## Qué hace

- Modelo en tiempo real de `iL` y `vC` (Euler semi-implícito, punto fijo Q5.19), un paso de **160 ns**
  (16 ciclos de reloj, un solo multiplicador compartido), PWM de 99.2 kHz.
- Compuerta del interruptor desde un PWM interno (duty por UART) o desde un pin externo
  (`gate_ext`, Pmod JA pin 1) para un microcontrolador.
- Control y telemetría por UART (115200 8N1) desde Python.
- Osciloscopio interno: 1024 muestras de `iL`, `vC` y compuerta (BRAM), disparado por un escalón.
- Display de 7 segmentos con el promedio de `vC`.
- Salidas para **osciloscopio real** en el Pmod JB (compuerta, `iL`, rizo de `vC` y sincronía).
- Scripts de comparación con PLECS y con capturas de un osciloscopio Tektronix (MATLAB).

Parámetros por defecto: Vin = 12 V, L = 47 µH, C = 100 µF, R = 5 Ω, rL = 50 mΩ.

## Estructura

```
hdl/       buck_hil.v, buck_hil.xdc, Makefile        (diseño actual, v3)
python/    hil.py, hold.py, scope.py, buck_model.py  (control, captura y modelo bit-exacto)
           test_host.py                              (pruebas del host con puerto serie falso)
matlab/    comparar_hil.m                            (PLECS vs HIL vs osciloscopio)
docs/      guia_inicio.tex, pruebas.md, notas.md     (guía en LaTeX, pruebas T1-T11, notas)
```

## Requisitos

- Windows con WSL2 (Ubuntu 24.04), VS Code, `usbipd-win`.
- [openXC7](https://github.com/openXC7/toolchain-installer) en `/opt/openxc7` y `openFPGALoader`.
- Python 3 con `pyserial` y `matplotlib` en Windows.
- MATLAB (solo base, sin toolboxes) para `comparar_hil.m`. PLECS es opcional.

## Compilar

El `Makefile` incluye `../openXC7.mk`, así que la carpeta del diseño debe quedar junto a ese archivo,
dentro de `demo-projects` de openXC7:

```bash
source /opt/openxc7/export.sh
cp -r hdl ~/fpga/demo-projects/buck-hil-basys-3
cd ~/fpga/demo-projects/buck-hil-basys-3
make clean && make          # genera buck_hil.bit
```

El módulo superior debe llamarse igual que `PROJECT` (`buck_hil`) y el `.xdc` no admite comodines
(`seg[*]`): cada puerto lleva su propia línea `IOSTANDARD`.

## Programar la FPGA

1. PowerShell (administrador): `usbipd list` para ver el BUSID; la primera vez `usbipd bind --busid <ID>`.
2. PowerShell (administrador): `usbipd attach --wsl --busid <ID>`.
3. Ubuntu: `sudo openFPGALoader -b basys3 buck_hil.bit`  (el `-b basys3` es obligatorio).
4. PowerShell (administrador): `usbipd detach --busid <ID>`.

La FPGA pierde la configuración al apagarse. Detalle paso a paso en `docs/guia_inicio.tex`.

## Uso

En PowerShell normal, dentro de `python/` (el puerto COM sale del Administrador de dispositivos):

```powershell
pip install pyserial matplotlib
python hil.py COM7                       # barrido de duty + escalón de carga (termina apagando el convertidor)
python hold.py COM7 0.417 5              # deja el convertidor corriendo y cambia parámetros en vivo
python scope.py COM7 ripple --vin 12 --L 47 --C 220 --R 5 --duty 0.6 --tag mi_prueba
```

Casos de `scope.py`: `ripple`, `dcm`, `duty`, `load`. Opciones: `--L` (µH), `--C` (µF), `--R` (Ω),
`--duty`, `--vin` (V), `--tag`. Solo un programa puede abrir el COM a la vez.

## Protocolo UART (115200 8N1)

- Comando (PC → FPGA, 6 bytes): `A5 | addr | d3 d2 d1 d0`.
- Telemetría (FPGA → PC, 10 bytes): `AA | iL(4B) | vC(4B) | XOR`. Enteros con signo Q5.19 (valor = entero / 2^19).
- Volcado del osciloscopio: `CC | 1024 × 5 bytes (iL16, vC16, gate) | XOR`; el disparo cae en el índice 128.

| addr | Registro | Contenido |
|---|---|---|
| 0 | CTRL | bit0 run, bit1 stream, bit2 compuerta externa, bit3 reset de estados |
| 1 | DUTY | ciclos de reloj en alto (0..PWM_PERIOD) |
| 2 | VIN | Q5.19 con signo |
| 3 | KL | dt/L, Q0.24 (máx. 131071) |
| 4 | KR | dt·rL/L, Q0.24 |
| 5 | KC | dt/C, Q0.24 |
| 6 | KG | dt/(R·C), Q0.24 |
| 7 | STREAM_PERIOD | unidades de 10 µs |
| 8 | PWM_PERIOD | ciclos de reloj, múltiplo de 16 (por defecto 1008) |
| 9 | CAP_DECIM | ventanas de 160 ns entre muestras del osciloscopio |
| 10 | CAP_CTRL | bit0 armar, bit1 esperar evento, bit2 volcar al terminar |

## Salidas para osciloscopio real (Pmod JB, 3.3 V)

| Pin Pmod | Pin FPGA | Señal | Escala |
|---|---|---|---|
| JB1 | A14 | compuerta | 0 / 3.3 V |
| JB2 | A16 | `iL`, sigma-delta de 1 bit | 1.65 V/A, recorta en 2 A |
| JB3 | B15 | rizo de `vC`, sigma-delta | 1.65 V + ≈106 V/V · (vC − promedio), recorta en ±15.6 mV |
| JB4 | B16 | sincronía: pulso de 160 ns al inicio del periodo PWM | — |

Pin 5 del Pmod = GND. Las señales JB2 y JB3 son trenes de pulsos: se miden con *Mean*, con un filtro RC
o con el filtro digital de `matlab/comparar_hil.m`.

## Límites de diseño

- Periodo de PWM múltiplo de 16 ciclos.
- Vin ≤ 15.9 V, vC < 16 V (Q5.19); L y C mayores que ≈21 µH y ≈21 µF (coeficientes de 17 bits).
- Interruptor y diodo ideales; rL fija en 50 mΩ en los scripts.
- La captura interna tiene 1 mV de resolución en vC.

## Validación

Valores medidos en hardware (R = 5 Ω, L = 47 µH, C = 100 µF, rL = 50 mΩ):

| duty | iL medida | iL esperada | vC medida | vC esperada |
|---|---|---|---|---|
| 0.20 | 0.475 A | 0.476 A | 2.381 V | 2.381 V |
| 0.30 | 0.714 A | 0.712 A | 3.560 V | 3.560 V |
| 0.40 | 0.948 A | 0.950 A | 4.750 V | 4.750 V |
| 0.50 | 1.189 A | 1.188 A | 5.941 V | 5.941 V |
| 0.60 | 1.425 A | 1.426 A | 7.131 V | 7.131 V |

Comparación PLECS / HIL / osciloscopio (L 47 µH, C 220 µF, R 5 Ω, D 0.6, Vin 12 V), calculada con
las capturas reales alineadas por el flanco de subida de la compuerta:

| Fuente | iL prom [A] | iL pp [A] | vC pp [mV] |
|---|---|---|---|
| PLECS | 1.426 | 0.617 | 3.54 |
| HIL (`scope.py`) | 1.426 | 0.594 | 3.91 |
| Osciloscopio (filtrado a 700 kHz) | 1.437 | 0.525 | 3.53 |

El pico a pico de `iL` medido en el osciloscopio sale menor por el filtro (redondea las esquinas del triángulo).
Las pruebas T1–T11 con valores esperados están en `docs/pruebas.md`.

## Siguientes pasos

- Pmod R2R de 8 bits para sacar señales analógicas sin sigma-delta.
- Conectar un microcontrolador a `gate_ext` (J1) y activar el bit 2 de CTRL.
- Simulación del Verilog (cocotb/Verilator) y modelo con pérdidas (caída del diodo, Ron del interruptor).
- UART más rápida (921600 baudios) para volcar el osciloscopio en menos tiempo.
- Control en lazo cerrado.
