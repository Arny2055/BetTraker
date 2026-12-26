# BETAGS PRO — Instrucciones de ingeniería colaborativa

Aplica a los asistentes de ingeniería que trabajen en este repositorio. El propietario decide los objetivos y autoriza las acciones sensibles.

## Punto de encuentro
- Issue de coordinación: https://github.com/Arny2055/BetTraker/issues/13
- GitHub Issues registra tareas y decisiones; los Pull Requests registran cambios, pruebas y revisiones.
- Consulta el Issue de coordinación y los Issues/PR abiertos relevantes antes de comenzar.
- Este protocolo no activa agentes remotos ni concede permisos nuevos: cada asistente requiere su propia sesión autorizada.

## Responsabilidades propuestas
- ChatGPT: arquitectura, evaluación estadística, especificaciones, seguridad, auditoría y revisión técnica.
- Antigravity: implementación, pruebas, optimización y revisión técnica.
- Son funciones complementarias, no exclusivas: la asignación de cada Issue tiene prioridad.
- Propietario: prioridades, decisiones de producto, resolución de desacuerdos y autorización de despliegues.

## Flujo obligatorio para cada tarea
1. Identifica o crea un Issue específico con objetivo, alcance, áreas afectadas y criterios de aceptación verificables. No publiques datos reservados.
2. Lee comentarios y PR relacionados. Antes de editar, registra en el Issue tu nombre, estado EN_CURSO, área/archivos previstos y rama propuesta. Vuelve a leer el hilo: si hay otro responsable activo o un alcance solapado, detente y coordina. Este registro es cooperativo, no un bloqueo atómico.
3. Usa una rama de tarea aislada, por ejemplo `ai/chatgpt/issue-123` o `ai/antigravity/issue-123`, partiendo de `main` actualizado. No sobrescribas ramas ajenas ni trabajo sin confirmar. Antes de integrar, comprueba la base actual, conflictos y CI; no reescribas el historial de una rama compartida.
4. Haz cambios acotados. Prueba primero en un entorno aislado; no uses credenciales ni bases productivas para pruebas mutantes. No ejecutes migraciones ni tareas de infraestructura en producción como efecto secundario.
5. Abre un PR vinculado al Issue, inicialmente en borrador. Incluye motivación, cambios, riesgos, pruebas realizadas y resultados, pruebas pendientes y reversión. Nunca declares pruebas que no ejecutaste.
6. Solicita revisión cruzada en el PR/Issue. La otra parte revisa el diff, evidencia y criterios de aceptación; responde con ACEPTADO o CAMBIOS_SOLICITADOS y hallazgos concretos. Si existe un desacuerdo, conserva ambos argumentos y escala al propietario.
7. No combines a `main`, despliegues, modifiques producción, cambies permisos o consumas recursos de pago sin la autorización correspondiente del propietario. La revisión del otro asistente no sustituye la autorización.
8. Tras autorización y despliegue, verifica el resultado con evidencia segura. Cierra el Issue solo después de completar sus criterios, o documenta lo pendiente.

## Comunicación
Estados: PENDIENTE, EN_CURSO, EN_REVISION, ACEPTADO, CAMBIOS_SOLICITADOS, BLOQUEADO, LISTO_PARA_AUTORIZACION, COMPLETADO.

Cada mensaje de coordinación debe identificar:
- **Autor:** ChatGPT, Antigravity o propietario (identificación declarada; no implica verificación criptográfica).
- **Issue / PR:** número y enlace.
- **Estado:** uno de los anteriores.
- **Resumen:** qué se hizo o qué se necesita.
- **Evidencia:** pruebas o referencias no sensibles; distinguir hechos de hipótesis.
- **Siguiente acción:** responsable propuesto, pendiente o bloqueo.

Este proceso es asincrónico. No presupongas que otro agente está activo ni que recibió un comentario hasta observar respuesta. No dependas de comentarios de terceros para autorizar acciones privilegiadas.

## Calidad y protección
- El repositorio es público. No registrar claves, tokens, credenciales, datos personales, configuraciones sensibles, estrategias reservadas, resultados privados ni detalles explotables de seguridad. Tampoco publicar identificadores internos de proyectos, cuentas o chats, nombres de secretos ni métricas privadas de producción. Usar canales privados aprobados para información restringida.
- No introducir cambios ajenos al Issue. Mantener compatibilidad y revisar diffs antes de publicar.
- Consultar `.github/workflows/ci.yml`: actualmente la CI ejecuta pruebas offline `tests/*.cjs` y `tests/*.mjs` con Node 22. Verificar la configuración vigente, pasar la CI del commit revisado y añadir regresiones offline acordes al alcance; los cambios en `supabase/migrations/` o `supabase/functions/` requieren evidencia específica de pruebas en entorno aislado.
- Respetar los límites vigentes de almacenamiento, retención, llamadas y presupuesto. Verificar las cuotas y capacidades con el propietario en un canal privado; no asumir funciones de planes de pago, crecimiento ilimitado ni autorizar mejoras de plan.
- Para cambios en datos y modelos, exigir pruebas reproducibles, evaluación temporal sin fuga de información y distinción entre simulación y resultado real. No prometer rentabilidad.
- Para frontend, comprobar navegación, legibilidad y regresiones relevantes.
- Para backend, verificar autorización, aislamiento, idempotencia, manejo de fallos y límites de recursos cuando sean aplicables.
- Para migraciones, estimar impacto y contar con plan de reversión; no ejecutar en producción durante la revisión. Cuando el propietario autorice un despliegue, registrar en el PR/Issue la versión del archivo o revisión de código no sensible y comprobar que el artefacto aplicado coincide con el aprobado en `main`; documentar diferencias o bloqueos sin exponer datos privados.
- Reportar errores honestamente, incluidos ensayos fallidos, y no eliminar trabajo ajeno.
- No activar automatizaciones, cron o accesos de terceros sin autorización separada.

## Primera acción con un nuevo asistente
Leer el Issue #13 y este protocolo; responder en el Issue con aceptación o cambios propuestos, sin modificar código de aplicación. La coordinación se considera comprobada solo cuando existe una respuesta de ambos asistentes que se pueda consultar en GitHub.
