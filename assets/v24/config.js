'use strict';
const mods=[
['Operación','home','Centro de trabajo',null,'Resumen operativo y accesos a las tareas del día.','none'],
['Operación','performance','Performance Lab','betags_v1_read_performance_lab','Comparación prospectiva GEO y ADAPTIVE.','range'],
['Operación','risk','Riesgo probabilístico','betags_v1_read_predictive_risk','Evolución del error de GEO y ADAPTIVE sobre pares conciliados.','range'],
['Operación','day','Jornada','betags_v1_read_day','Calendario de las ligas operativas y disponibilidad de datos.','day'],
['Operación','tracker','Pronósticos','betags_v1_read_tracker','Pronósticos originales, probabilidades, resultados y capturas vinculadas.','offset'],
['Operación','continuity','Continuidad y auditoría','betags_v23_read_continuity','Vigencias, capacidad de ligas e integridad del sistema.','none'],
 ['Operación','v22leagues','Catálogo de ligas','betags_v22f1_read','Catálogo dinámico, temporadas y preparación de datos.','none'],
['Experimentos','v22models','Modelos y Champion–Challenger','betags_v22f2_read_models','Registro congelado, backtesting semanal y evidencia prospectiva.','none'],
['Operación','ops','Estado operativo','betags_v1_read_operations','Estado informado por Supabase.','none'],
['Economía','personal','Bitácora personal','betags_v23_read_scoped_ledger','Apuestas registradas en el bankroll principal.','ledger'],
['Automatización','telegram','Alertas Telegram','betags_v23_read_scoped_ledger','Seguimiento simulado de alertas confirmadas.','ledger'],
['Automatización','telegramPersonal','Mi Telegram · V25','betags_v25_read_personal_telegram','Estado de la vinculación privada y cola de alertas.','none'],
['Automatización','adminUsers','Administración · V25','betags_v25_admin_users','Autorización provisional de cuentas verificadas.','none'],
['Economía','economicblock','Bankroll y riesgo económico','betags_v1_read_economic_block','Libro complementario · V11–V13 · cierres simulados y pagos declarados.','economic'],
['Economía','economic','Rendimiento económico','betags_v1_read_economic_performance','Historial económico existente por bankroll. Solo lectura; pagos y moneda no conciliados.','economic'],
['Economía','register','Registrar operación','betags_v1_read_economic_documents','Registro manual de operaciones ya realizadas o simuladas; no envía apuestas.','economic'],
['Economía','settlement','Vista previa de liquidación','betags_v1_read_settlement_preview','Resultados deportivos vinculados. No cambia estados ni confirma pagos.','economic'],
['Economía','documents','Documentar historial','betags_v1_read_economic_documents','Moneda, naturaleza y pagos declarados de apuestas existentes.','economic'],
['Experimentos','league','Cuatro modelos','betags_v1_read_league_shadow','Cohorte común prospectiva desde activación.','none'],
['Experimentos','shadow','Isotónica en sombra','betags_v1_read_cal_shadow','Registro prospectivo de la calibración congelada.','none'],
['Automatización','bots','BETAGS Bot Studio','betags_v16_read_bots','Reglas privadas versionadas · activación y pausa de simulaciones.','none'],
['Automatización','prospective','Bots · actividad automática','betags_v17c_read','Actividad automática, Telegram y evaluación manual.','none'],
['Automatización','notifyaudit','Historial y canal Telegram','betags_v17_read_notification_audit','Reglas activas y entregas confirmadas de Telegram.','none'],
['Mercado','oddsmonitor','Monitor de cuotas V15','betags_v1_read_odds_monitor_v15','Calidad temporal, cobertura y estado del sincronizador. Solo lectura.','none'],
['Mercado','market','Market Benchmark','betags_v1_read_market_benchmark','Solo capturas originales vinculadas.','market'],
['Mercado','later','Market Later','betags_v1_read_market_later','Capturas posteriores válidas; no son cuotas de cierre.','market'],
['Histórico','mc','Monte Carlo histórico','betags_v1_read_mc_historical','Remuestreo pareado de semanas del test retrospectivo auditado.','none'],
['Histórico','dc','Dixon-Coles','betags_v1_read_dc_lab','Comparación retrospectiva; no certifica disponibilidad histórica.','league'],
['Histórico','cal','Calibration Lab','betags_v1_read_calibration_lab','Evaluación retrospectiva recalculada al consultar; no es el test congelado.','none']
].map(([group,id,title,rpc,desc,filter])=>({group,id,title,rpc,desc,filter}));
mods.push({group:'Mercado',id:'scanner',title:'Escáner prepartido',rpc:null,desc:'Coincidencias de bots activos con cuotas archivadas y filtros de lectura.',filter:'none'});
const sections=[
 {id:'day',name:'Inicio',hint:'Jornada y pronósticos',modules:['day','home','tracker']},
 {id:'scanner',name:'Escáner',hint:'Coincidencias y cuotas',modules:['scanner','oddsmonitor','market','later']},
 {id:'bots',name:'Bots',hint:'Reglas y Telegram',modules:['bots','prospective','telegram','telegramPersonal','adminUsers','notifyaudit']},
 {id:'v22models',name:'Análisis',hint:'Backtesting y laboratorio',modules:['v22models','performance','risk','league','shadow','mc','dc','cal','ops','continuity','v22leagues']},
 {id:'personal',name:'Bitácora',hint:'Registro y bankroll',modules:['personal','economicblock','economic','register','settlement','documents']}
];
const BASE_LEAGUES=Object.freeze({39:'Premier League',78:'Bundesliga',140:'LaLiga',61:'Ligue 1',135:'Serie A'});let PRODUCTION_LEAGUES={...BASE_LEAGUES};
function isProductionFixture(r){const id=r?.league_id??r?.league?.id;return id!=null&&Object.hasOwn(PRODUCTION_LEAGUES,String(id));}

const paths={home:'M3 10l9-7 9 7v10h-6v-7H9v7H3z',day:'M4 5h16v16H4z M4 10h16 M8 3v4 M16 3v4',performance:'M9 3h6 M10 3v6l-6 10h16L14 9V3 M7 15h10',tracker:'M5 3h14v18H5z M8 7h8 M8 11h8 M8 15h6',personal:'M5 3h14v18H5z M8 7h8 M8 11h8 M8 15h6',telegram:'M3 11L21 3l-5 18-5-7-8-3z M11 14l10-11',bots:'M5 8h14v12H5z M12 8V4 M9 4h6 M9 12v2 M15 12v2 M9 17h6',economicblock:'M3 6h18v14H3z M3 6l12-3v3 M16 12h5'};

paths.scanner='M3 8V3h5 M16 3h5v5 M21 16v5h-5 M8 21H3v-5 M7 12h10';paths.v22models='M4 20V4 M4 20h16 M8 15l4-5 4 3 4-7';
