# Poisson de tablas — integración operativa (#133)

Modelo independiente `table_poisson_v1`. No reemplaza Poisson de fuerzas ni modifica el consenso.
- Temporada: fuerzas ataque/defensa de las tablas local y visitante, sin suavizado; mínimo 4 partidos por condición.
- Últimos 5, 10 o 15: exactamente N partidos elegibles por condición, incluidos partidos de temporadas anteriores de la misma liga cuando corresponda. Suavizado de dos partidos equivalentes hacia la media de la liga de esa ventana. Las medias son ponderadas por partidos de la tabla, no por el número de equipos.
- `lambda_home = attack_home * defense_away * mu_home`; equivalente para el visitante. Distribuciones Poisson independientes; la suma de masa se verifica con tolerancia numérica, sin truncar artificialmente a 8 para mercados agregados.
- 1X2, O/U 2.5 y BTTS: mercados operativos existentes. O/U 1.5 y 3.5 se calculan, pero no se habilitan en bots hasta ampliar de forma separada la ingestión, liquidación y esquema de estos mercados.
- Se reutilizan reglas de cuotas, probabilidad, EV, frecuencia, liga, silencio y horarios de bots. Cada ventana conserva su clave de historial independiente. El backtest sólo puede usar observaciones propias anteriores al inicio, no datos actuales reconstruidos para partidos pasados; no se garantiza que exista muestra al activar. Los filtros rentables necesitan acumular historial suficiente.
- El Profit de liga/mercado en Telegram para este modelo se limita a la ventana congelada en la señal; cambiar el bot no mezcla su historial de ventanas. Los demás modelos conservan la semántica previa.
- El laboratorio comparativo Copilot mantiene su universo previo; este modelo no se incorpora automáticamente a Consensus ni a las comparativas actuales.
- No se crean nuevos cron ni peticiones al proveedor. El scanner materializa una lectura del conjunto canónico por liga y calcula conjuntamente las ventanas solicitadas. El snapshot de cuotas reutiliza una única lectura por fixture para las ventanas configuradas; Posibles calcula solo la ventana solicitada. No se comparte caché entre transacciones ni se escriben datos auxiliares.

## Despliegue (pendiente, no ejecutado por este PR)

1. CI completa, revisión independiente con paridad de tablas (#132), revisión de capacidad/latencia del scanner y autorización del propietario.
2. Aplicar `docs/proposals/table-poisson-bots.sql` en una transacción. Las sustituciones comprueban marcadores exactos y abortan ante versiones inesperadas; no se modifican configuraciones existentes.
3. Verificar lectura de capacidad (`table_poisson_ready`), pruebas de paridad y una operación natural del scanner, sin generar alertas de prueba en producción.
4. Publicar interfaz y desplegar por separado el formato de Telegram. La opción de bot no aparece antes de la capacidad del backend.
5. Supervisar latencia y captura pre-partido. No prometer rentabilidad a partir de datos simulados.

La reversión es transaccional y se bloquea mientras existan bots configurados con el modelo: no borra ni convierte sus configuraciones, ni borra historial. Los datos originales de otros modelos permanecen intactos. Las pruebas SQL utilizan exclusivamente una base efímera.
