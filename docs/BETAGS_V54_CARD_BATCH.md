# BETAGS V54 · Tarjetas de Dashboard y Partidos
- Las tarjetas se pintan primero con V43 y se completan en una única RPC por página (12). Consulta de datos almacenados; 0 llamadas externas. GEO registrado o previa marcada; 7 selecciones con mejor cuota por selección, casa, EV, confianza cuando registrada, captura y vigencia. Los datos ausentes permanecen ausentes; cuotas archivadas no son operativas.
- RPC solo para lectores autenticados no suspendidos; máximo 12 identidades sin duplicados, ventana de siete días y resultados conciliados. No altera alertas, modelos o bots. SQL probado con 12 fixtures reales, comparación con RPC existente de origen, máximo de cuota, ACL, límite y rechazo sin sesión.
- Navegador: actualización diferida, cancelación al cambiar filtro, cache temporal dentro de una sola vista. Pruebas Node de cálculo/renderizado y sintaxis; falta prueba real en móvil autenticado.

- Verificación después de instalar: una consulta de 12 fixtures cercanos con capturas existentes devolvió 12 conciliados, 12 con modelo, 12 con cuotas, 84 mejores cuotas y 12 con registros de confianza (no implica que todos los scores sean evaluables). Prueba Node V54 PASS.
