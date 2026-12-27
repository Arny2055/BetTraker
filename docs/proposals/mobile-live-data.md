# Marcador en directo: procedencia y controles (#69)

La primera fase modifica exclusivamente la presentación y el filtro En vivo. Las tres cifras actuales son cuotas **prepartido**, no cuotas en directo.

## Fase siguiente (propuesta, no desplegada)

- Aprovechar las capturas compartidas ya existentes del proveedor; no solicitar una llamada por partido, usuario o apertura de pantalla.
- Identificar el mercado completo 1X2 de juego por el catálogo **live**, nunca por el identificador prepartido ni por mercados de los primeros 10/20 minutos.
- Exigir fecha de la fuente y captura, asociación inequívoca al partido vigente y frescura explícita. No recuperar una cuota anterior si la captura más reciente indica suspensión, cierre, ausencia de mercado o valores incompletos. Mostrar “Suspendidas”, “Sin cobertura” o “Sin actualizar” según evidencia. Nunca mostrar cuotas prepartido como live.
- Exponer solamente el resultado normalizado, no el payload de investigación, mediante interfaz acotada, autenticada y de solo lectura. Limitar tamaño de lote, tiempo de consulta y frecuencia de actualización por pantalla. Medir cobertura/coste con datos agregados privados antes de ampliar.
- VAR: mostrar el tipo concreto que el proveedor comunica (p.ej. gol anulado o confirmado). No deducir “VAR en revisión” de una pausa de juego ni mantener una etiqueta antigua. Una revisión en curso requiere un evento explícito y vigente.
- **Gran ocasión**: diferenciar el evento instantáneo de un contador estadístico acumulado de grandes ocasiones. Solo el primero permite un aviso en el marcador; no inferir que se está produciendo una jugada por cambios del contador. Si la fuente no publica un evento identificable, la etiqueta se omite.
- Incluir pruebas sintéticas de suspensión, ausencia de cobertura, expiración, reprogramación, valores duplicados, VAR confirmado/anulado y ausencia de evento instantáneo; verificar autorización y presupuesto antes de cualquier despliegue.

Documentación del proveedor: https://www.api-football.com/documentation-v3 ; https://www.api-football.com/news/post/var-events .
