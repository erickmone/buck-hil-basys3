# Pruebas de verificación del buck HIL

Valores esperados calculados con el modelo bit-exacto (`python/buck_model.py`, periodo PWM 1008 ciclos = 99.2 kHz, rL = 50 mΩ). Los valores de rizo (pp) tienen una tolerancia de ±1 mV en vC y ±0.02 A en iL; en la prueba base el hardware dio 0.620 A y 8.8 mV, contra 0.620 A y 8.0 mV del modelo.

| Prueba | Vin [V] | L [µH] | C [µF] | R [Ω] | D | Display (vC) | iL prom [A] | iL pp [A] | vC pp [mV] | Mean de JB2 [V] |
|---|---|---|---|---|---|---|---|---|---|---|
| T1 base | 12 | 47 | 100 | 5 | 0.417 | 4.950 | 0.990 | 0.62 | 8.0 | 1.63 |
| T2 Vin baja | 9 | 47 | 100 | 5 | 0.5 | 4.455 | 0.891 | 0.48 | 6.2 | 1.47 |
| T3 L grande | 12 | 100 | 100 | 5 | 0.417 | 4.951 | 0.990 | 0.29 | 3.8 | 1.63 |
| T4 L chica | 12 | 22 | 100 | 5 | 0.417 | 4.950 | 0.990 | 1.33 | 16.9 | 1.63 |
| T5 C grande | 12 | 47 | 220 | 5 | 0.417 | 4.950 | 0.990 | 0.62 | 3.6 | 1.63 |
| T6 C chica | 12 | 47 | 47 | 5 | 0.417 | 4.950 | 0.990 | 0.62 | 16.8 | 1.63 |
| T7 carga alta | 12 | 47 | 100 | 2.5 | 0.417 | 4.902 | 1.961 | 0.62 | 8.0 | ≈3.14 (recorte a 2 A) |
| T8 DCM | 12 | 47 | 100 | 50 | 0.3 | 5.926 | 0.118 | 0.39 (de 0 a 0.39) | 5.8 | 0.19 |
| T9 duty alto | 12 | 47 | 100 | 5 | 0.8 | 9.500 | 1.900 | 0.41 | 5.2 | ≈3.11 (recorte a 2 A) |
| T10 Vin alta | 15 | 47 | 100 | 5 | 0.4 | 5.938 | 1.188 | 0.77 | 9.8 | 1.96 |
| T11 Vin muy baja | 5 | 47 | 100 | 5 | 0.8 | 3.958 | 0.792 | 0.17 | 2.3 | 1.31 |

Relaciones útiles: el rizo de iL es proporcional a 1/L (T3 la mitad, T4 más del doble); el rizo de vC es proporcional a 1/C y al rizo de iL (T5 la mitad, T6 el doble); en conducción continua R no cambia el rizo de iL (T7).

Límites: Vin ≤ 15.9 V (Q5.19), vC < 16 V, L ≥ ≈21 µH, C ≥ ≈21 µF. JB2 recorta a 2 A.

Comandos (PowerShell normal, en la carpeta `python/`):

- T1: `python scope.py COM7 ripple --tag T1`
- T2: `python scope.py COM7 ripple --vin 9 --duty 0.5 --tag T2`
- T3: `python scope.py COM7 ripple --L 100 --tag T3`
- T4: `python scope.py COM7 ripple --L 22 --tag T4`
- T5: `python scope.py COM7 ripple --C 220 --tag T5`
- T6: `python scope.py COM7 ripple --C 47 --tag T6`
- T7: `python scope.py COM7 ripple --R 2.5 --tag T7`
- T8: `python scope.py COM7 dcm --tag T8`
- T9: `python scope.py COM7 ripple --duty 0.8 --tag T9`
- T10: `python scope.py COM7 ripple --vin 15 --duty 0.4 --tag T10`
- T11: `python scope.py COM7 ripple --vin 5 --duty 0.8 --tag T11`
