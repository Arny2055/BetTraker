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

## Implementación candidata (PR #70, todavía sin publicar)

`mobile-live-quotes.sql` prepara una función de lectura con wrapper invocador público restringido a cuentas autenticadas y función privilegiada en esquema dedicado no expuesto. Comprueba también cuenta verificada; no concede acceso al feed ni crea trabajos. Una consulta toma solamente el último intento de captura completado (incluidos fallos), de página íntegra, con antigüedad máxima de 120 s y hasta 500 partidos vigentes. Exige identificadores de partido/equipos, fecha de inicio y marca temporal de fuente válidos. La cobertura parcial, suspensión, mercado duplicado o cotización inválida no recuperan cifras antiguas. La UI consulta en lote cada 30 s como máximo mientras se ve En vivo y la pantalla está activa; nunca recurre a cuotas previas bajo esa etiqueta. No se añade ninguna llamada al proveedor. En otros modos se conserva la presentación previa.

La SQL es un artefacto candidato revisable y reversible, no una migración aplicada: el entorno no dispone del CLI de Supabase para emitir la migración versionada. Antes de publicar, comprobar versión PostgreSQL, autorización/ACL y carga, ejecutar pruebas en PostgreSQL aislado, generar migración y solicitar autorización de despliegue. Orden de publicación: función de lectura, comprobación autorizada con cuenta de prueba, frontend. Reversión: revertir frontend y retirar exclusivamente las dos funciones y el esquema dedicado (sin tocar las capturas). No activar gran ocasión ni VAR en curso hasta disponer de eventos explícitos.

## Seguimiento #69 — acceso invitado, PRE y decisiones VAR

- La lista de invitados usa los partidos y precios ya públicos; no usa la vista de modelos restringidos. No se modifican grants ni RLS existentes. Se filtran temporadas activas, y un fallo de precios no oculta marcadores. Las predicciones requieren sesión.
- En directo, se muestra LIVE únicamente si el precio está vigente; si no, se conserva por selección la última cuota PRE conocida con captura anterior al inicio. PRE no es una cuota actual ni se mezcla con LIVE. En caso de suspensión se indica SUSP. y se conserva PRE como referencia. El detalle conserva las últimas PRE aun si hay LIVE. Se relee el caché de precios al detectar inicio o reprogramación, sin llamadas al proveedor.
- Se observaron decisiones VAR explícitas en el feed existente; `mobile-live-var.sql` prepara su lectura normalizada, independiente de la disponibilidad de cuotas. Solo decisiones de gol/penal confirmados/anulados, partido y equipo inequívocos, últimos cinco minutos de juego, con expiración. No se deduce VAR en curso ni se transforma una Gran ocasión acumulada en un evento instantáneo. Sin fuente instantánea verificada, no hay etiqueta Gran ocasión. Reversión: `mobile-live-var-rollback.sql` restituye el wrapper de cuotas original sin tocar datos.
- Las pruebas SQL usan exclusivamente PostgreSQL desechable; el contrato anterior de lectura y su reversión se vuelven a ejecutar. La ampliación se autoriza y despliega separadamente; no modifica bots, cron ni llamadas al proveedor.
