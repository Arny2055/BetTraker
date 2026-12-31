# Poisson de tablas (DIST.POISSON)
Issue #131. Modelo de consulta independiente, sin sustituir Fuerzas ni otros modelos productivos.
En Partidos → liga → Poisson tablas, se selecciona un partido NS futuro del día consultado o dos equipos en una simulación expresamente hipotética. Seleccionar Temp., Últ. 5, 10 o 15 comparte las ventanas de las tablas. La consulta y caché existentes son reutilizadas, con la misma invalidación ante FT/corrección; no se consulta al proveedor ni se escribe en la base.

## Especificación
Sean GF y GC los totales anotados/recibidos y PJ el número de partidos de la condición seleccionada. Los promedios exactos de liga son μL = GF totales/PJ totales de la tabla local y μV = GF totales/PJ totales de la tabla visitante. No se utiliza el promedio ya redondeado de presentación ni la población deduplicada del modelo Fuerzas. Para ventanas móviles, las respectivas tablas pueden contener conjuntos de fixtures distintos, por diseño.

- Tasa anotada L = GF L/PJ L; tasa recibida L = GC L/PJ L. Análogamente para V.
- Ataque L = tasa anotada L/μL; defensa L = tasa recibida L/μV. Ataque V = tasa anotada V/μV; defensa V = tasa recibida V/μL.
- λL = ataque L × defensa V × μL; λV = ataque V × defensa L × μV.
- En temporada se aplica el cálculo puro. En ventanas 5/10/15 se ofrecen dos tratamientos: puro y suavizado (por defecto, propuesta de dos partidos equivalentes con goles a la media correspondiente: (goles+2μ)/(PJ+2)). Es una elección metodológica, no un ajuste demostrado óptimo. Un cero real en el cálculo puro conserva λ=0; no se inventan goles.
- Se exige al menos 4 PJ por condición en temporada y exactamente N para una ventana N. No se convierte una ventana incompleta en otra. Medias nulas o datos inválidos impiden el cálculo.
- Probabilidad del marcador (i,j) = exp(-λL) λL^i/i! × exp(-λV) λV^j/j!, calculada por recurrencia estable. La matriz 0–8 no se renormaliza; informa la masa omitida. El 1X2 suma la distribución extendida hasta error de cola numérico inferior a 1e-12 y corrige únicamente ese error residual. Totales usan Poisson(λL+λV); BTTS usa (1−exp(−λL))(1−exp(−λV)). Cuota justa = 1/p cuando p>0; sin cuotas de casa.
- Se rechaza λ total superior a 100 por límite numérico explícito. Las probabilidades no se calculan con totales de fecha inválida, datos obsoletos ni partidos en curso/finalizados. El resultado es un cálculo actual, no una reconstrucción histórica.
- Se requiere evaluación cronológica y comparación prospectiva antes de ofrecer señales. Este PR no integra el nuevo cálculo en scanner/bots, backtesting o capturas históricas: se necesitan SQL equivalente, pruebas de paridad sobre cortes estrictos e incorporación coordinada de claves de modelo. No representa una mejora de rentabilidad demostrada.

## Regresiones
tests/table-poisson.cjs compara fórmulas con cálculo directo por factorial, valida probabilidades y cobertura, suavizado, ceros reales, muestra y corte; tests/league-venue-tables.cjs prueba selección/navegación, matrices y anchuras 320/390/1280, corte y reutilización de la consulta. No utiliza datos reales.
Reversión: revertir este PR de interfaz y tests/documentación; no hay migración ni cambios de datos.
