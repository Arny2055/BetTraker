# BETAGS PRO V23 Estable

Aplicación estática privada sobre GitHub Pages y Supabase. Alcance operativo inicial: Premier League (39), Bundesliga (78), LaLiga (140), Ligue 1 (61), Serie A (135). Las demás ligas permanecen en catálogo, no activadas.

## Arquitectura
- index.html: estructura, política CSP, formulario de acceso y recursos versionados.
- assets/v23-stable/config.js: catálogo de módulos, navegación, alcance de jornada e iconos.
- assets/v23-stable/api.js: validación de configuración pública y transporte HTTP.
- assets/v23-stable/app.js: sesión, control de consultas, vistas y acciones existentes.
- assets/v23-stable/app.css: sistema visual adaptable.
- Supabase: contratos RPC existentes con controles de lector y de propiedad, motor estadístico, bitácora, archivo, director y límites de API. No se modifica el motor en esta entrega.

## Operación
Inicio → Jornada → Bitácora → Economía. Laboratorio separado; los modelos experimentales no sustituyen automáticamente producción. Continuidad y auditoría informa vigencias y calidad de capturas. La jornada filtra las cinco ligas; el JSON conserva la respuesta original. Los indicadores de Inicio son totales del sistema, no sólo de la jornada.

## Seguridad y límites
No se incluyen claves ni contraseñas en el repositorio. Sólo se acepta clave pública de Supabase. No se amplían permisos ni límites. La CSP reduce orígenes permitidos, no reemplaza controles de backend. Pruebas SQL de acceso previas usan roles reales y JWT simulado. Sin apuesta automática ni activación de IA/Telegram por este cambio.

## Verificación y reversión
Conservar el commit anterior a la fusión. Validar JavaScript, navegación de 25 módulos, filtro de cinco ligas, acceso y carga de recursos. La verificación en navegador autenticado debe confirmar sesión, jornada y continuidad. Revertir la fusión en GitHub si aparece una regresión; no requiere revertir datos de Supabase. Los contratos operativos caducan el 17 de enero de 2027 salvo nueva autorización.
