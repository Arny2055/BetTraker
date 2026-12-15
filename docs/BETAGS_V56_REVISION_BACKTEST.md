# V56 · Backtesting por revisión
- Selección de reglas exactas por revisión, incluidas las anteriores y bots eliminados. No resucita bots, no cambia sus reglas, no activa alertas. Limita a 500 revisiones archivadas recientes (la respuesta informa el total).
- Catálogo y RPC solo para propietario autenticado no suspendido. Reglas incompatibles se preservan pero no se simulan. El evaluador es exactamente el existente V46/V47/V48, incluyendo reglas estadísticas V49/V50; no se reconstruyen reglas nuevas para revisiones anteriores.
- Prueba SQL preflight: catálogo coincide con historial, simulación de revisión eliminada se compara con evaluador original, ID inexistente, sesión ausente, permisos anon. Migración aditiva.
- Pruebas de sintaxis/contrato UI automatizadas en GitHub Actions; sesión autenticada de navegador pendiente.

- Diagnósticos posprocesados exclusivamente a partir de las filas simuladas: log loss, rachas ordenadas, rendimiento sobre stake, Wilson exploratorio 95%, bootstrap diario 1,000 muestras si al menos 30 selecciones y 10 días, grupos por liga/modelo. CLV explícitamente no disponible sin cierre certificado; no se inventa. Rachas simultáneas usan ID como desempate. Validación por pruebas unitarias de ejemplo sintético, sin presentar resultados sintéticos como datos deportivos.
- Verificación del catálogo de producción: 47 revisiones en total, 6 bots no eliminados, 41 revisiones archivadas, de ellas 14 de bots eliminados.
