# Reprogramación de partidos — BETAGS PRO

Política propia de evaluación (no representa las reglas de liquidación de todas las casas).
- La fecha de entrada de cada señal es la del registro original de `scanner.odds_checks`, coincidente por partido, instante, casa, selección y precio. No se modifica la cuota, modelo, regla ni profit originales.
- Se registran fechas y estados observados en cambios reales futuros en la tabla privada `scanner.fixture_schedule_events` (no se inventan fechas anteriores).
- Un desplazamiento absoluto de 24 horas o más respecto a la fecha de entrada excluye la señal permanentemente. `PST/TBD/SUSP/INT` sin ese desplazamiento se apartan temporalmente hasta confirmación. Desplazamientos menores conservan la señal si el encuentro vuelve a estar disponible.
- Profit, ROI, CLV y el filtro Premium no tienen en cuenta señales apartadas. Se muestra la fecha original y la actual en el historial. CLV previo no se sustituye: el UI exige cierre de la fecha actual y de la misma casa. Las cancelaciones ordinarias se liquidan a cero con la lógica existente.
- Una nueva fecha puede generar otra señal bajo las reglas originales vigentes y con captura actual válida; hay como máximo una señal no excluida por bot/partido/selección. Las alertas y sus liquidaciones se vinculan a la fecha exacta; Telegram usa su representación de anulación para la exclusión permanente (no se reenvían señales pasadas).
- Backtesting y comparadores solo leen observaciones con captura de la fecha del partido finalizado. El modelo de ligas sigue usando partidos finalizados, una vez por ID.
- Si la API mantiene un partido como NS tras su hora, no se presume reprogramación ni resultado. Se conserva pendiente hasta una actualización oficial.
- Pruebas: `node tests/rescheduled-signals.cjs` y `tests/rescheduled-signals.sql` (prueba de integración reversible contra una señal pendiente; no ejecutar en paralelo con tareas de edición).
- No se cambian presupuestos, bots, permisos ni modelos. 
