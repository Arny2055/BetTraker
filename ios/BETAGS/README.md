# BETAGS para iPhone — Live Activities

Proyecto complementario nativo, iOS 17+. No altera la web, el radar ni las tareas de
producción de BETAGS. Lee los favoritos del usuario autenticado mediante el RPC
existente `sc_watch_list` y los resultados actuales de `sc_games`. No llama a API-Football
ni guarda un segundo histórico. La sesión es deliberadamente en memoria (no se
almacena la contraseña ni el refresh token en disco). La cuenta web no cambia.

## Fase 1: prueba local sin APNs

Requisitos: Mac con Xcode 15+ compatible con la versión del iPhone, XcodeGen,
cuenta Apple gratuita y iPhone con iOS 17+. No se ha compilado ni probado aún
en un dispositivo Apple.

1. Desde este directorio, ejecutar `xcodegen generate` y abrir `BETAGS.xcodeproj`.
2. En Signing & Capabilities, seleccionar tu Personal Team para BETAGS y
   BETAGSActivity. Si el identificador está ocupado, usar identificadores
   propios y que el de la extensión empiece por el de la app.
3. Elegir el iPhone conectado, activar Developer Mode si iOS lo solicita y ejecutar.
4. Entrar con la cuenta habitual de BETAGS. Marcar un partido en la web,
   actualizar la lista y tocar **Mostrar en pantalla bloqueada** en un partido en vivo.
5. Bloquear el iPhone. Verificar equipos, marcador, minuto y estado. El modo
   de prueba solo actualiza cuando la app está en primer plano, consulta
   Supabase cada 45 segundos y marca contenido antiguo (sin actualizar).
   No simula el reloj ni supone goles cuando faltan datos.

La clave pública de Supabase es una clave de cliente, no un secreto
de servidor. No incluir service role, llaves APNs o API-Football en Xcode.

## Fase 2: actualización con el iPhone bloqueado

Aún NO desplegada ni habilitada. Requiere membresía de Apple Developer Program,
App ID propio, Push Notifications, perfil firmado, acceso a APNs, y prueba en
un iPhone real:

- Cambiar el identificador de aplicación al registrado por Apple; activar
  Push Notifications en Signing & Capabilities. La extensión usa su identificador hijo.
- Mantener `BETAGS_REMOTE_UPDATES = NO` hasta pasar pruebas. Una vez configurado
  y verificado el servidor de pruebas, establecerlo en YES y regenerar el proyecto.
- Revisar y ejecutar `Server/install.sql` primero en un proyecto de pruebas
  compatible. Crea el registro separado con RLS, RPC de usuario verificado y
  validación de favorito, RPC de despacho exclusivos de service_role.
  No está en la carpeta de migraciones automáticas por diseño.
- Desplegar `Server/index.ts` y `Server/payload.mjs` como función nueva y separada
  (por ejemplo `betags-ios-activities`), con verificación de JWT del gateway desactivada
  SOLO porque el handler exige un secreto de despacho independiente de alta entropía.
  Configurar secretos vía la administración de Supabase, nunca en GitHub ni chat:
  APNS_TEAM_ID, APNS_KEY_ID, APNS_PRIVATE_KEY (P8), APNS_BUNDLE_ID,
  APNS_ENVIRONMENT (sandbox o production), BETAGS_IOS_DISPATCH_SECRET.
  SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY son variables de servidor.
  APNS_ENABLE se mantiene en false hasta una prueba controlada.
- Confirmar conectividad HTTP/2 a APNs desde el runtime; probar sandbox antes
  de producción. No asumir que un HTTP 200 implica visualización en el iPhone.
- Tras validar, programar una llamada POST autenticada cada minuto con pg_cron
  + pg_net usando un secreto de Vault que coincida con BETAGS_IOS_DISPATCH_SECRET.
  No crear cron ni guardar credenciales hasta completar esta fase.
- El despacho lee los marcadores que el escáner ya guardó y aplica leases,
  deduplicación, reintentos y tope por cuenta; no consulta al proveedor de fútbol.
  El sistema operativo puede espaciar las actualizaciones.
- El token individual se retira al finalizar, cancelar, dejar de seguir o cuando
  APNs lo declara inválido; el registro caduca a las ocho horas. El app cierra la
  actividad al salir. No hay arranque remoto automático ni suscripción desde web:
  cada partido en vivo se inicia explícitamente desde el iPhone.

## Verificación antes de producción

- `node --test Tests/payload.test.mjs` (sin dependencias).
- Build y firma en Xcode con app + extensión embebida.
- Prueba con dos cuentas: sin favoritos ajenos, sin autorización anónima,
  límites por cuenta y bajas de tokens. Confirmar que las funciones de despacho
  no sean ejecutables por authenticated/anon. Probar rotación de token, ausencia
  de goles, HT, FT, aplazamiento, baja de favorito, sesión caducada, dispositivo
  bloqueado, rechazo APNs y reintentos.
- Prueba de reloj/estado real: Apple puede aplicar su presupuesto de actualización;
  con señal o datos antiguos, mostrar "Sin actualizar" en vez de inventar el minuto.
- Actividad de prueba no sustituye las notificaciones web de favoritos,
  que siguen disponibles en la PWA instalada en la pantalla de inicio.

## Estado

Código preparado y pruebas de payload ejecutables. La compilación iOS,
la instalación, las credenciales y las pruebas remotas están pendientes.
No se ha realizado cambio alguno en la base de datos de producción ni en el
escáner de fútbol.
