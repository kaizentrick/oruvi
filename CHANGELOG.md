# Changelog

## 0.16.1 — Recuperación del widget de escritorio

- La edición comunitaria comparte la canción y la portada con el widget en memoria. Así puede funcionar cuando macOS deniega el acceso a la carpeta compartida.
- Al actualizar, Oruvi detecta si quedó activa la extensión anterior y solicita una nueva lectura sin quitar el widget del escritorio.
- **Ajustes → Widgets** muestra la última lectura confirmada por la extensión. **Actualizar** revisa la conexión sin pausar la música.

## 0.16.0 — Portadas, letras y widgets al cambiar de canción

- La portada y el fondo se conservan hasta que llega la siguiente imagen. Ambos cambian juntos, sin la carátula de nota musical ni los colores inventados. Si falta la imagen, el reproductor se adapta al espacio disponible.
- Oruvi comprueba la canción, el artista, la edición y la duración antes de mostrar las letras. Al saltar de pista descarta las respuestas anteriores. Cuando no hay letra, el reproductor se centra en la vista Música.
- Apple Music recupera la posición después de una pausa breve de carga y los widgets esperan los datos de la nueva pista antes de pedir una recarga.
- En **Ajustes → Widgets** puedes comparar tres tamaños, elegir el fondo y decidir si conservas la última portada al detener la música.
- Standby libera su vista al cerrarse y Oruvi reduce el trabajo en segundo plano.

## 0.15.0 — Estabilidad del reproductor, Standby y widgets

- **Reproducción y letras.** El arrastre de la barra queda ligado a la pista en la que empezó. Las letras y portadas descartadas dejan de ocupar la cola de consultas al cambiar de pista o de vista.
- **Notch y Standby.** Reabrir Standby conserva la pantalla y la presentación. El notch libera el teclado al perder el foco y cancela acciones de menú pendientes al ocultarse.
- **Widgets de macOS.** El widget, el notch y Standby suspenden las consultas al bloquear la sesión. El widget retira los controles y los datos de reproducción de su estado compartido hasta que la sesión vuelve a estar activa.
- **Conexiones y Agenda.** Cursor conserva la espera entre consultas al reabrir el panel. Agenda vuelve a comprobar su permiso al regresar de Ajustes del Sistema y empieza a leer eventos solo después de conectarla en Oruvi.

## 0.14.1 — Estado de actualización y guía de la comunidad

- Ajustes muestra **Oruvi está al día** cuando Sparkle confirma que tienes la última versión. Los errores de conexión y firma conservan su aviso.
- El repositorio incluye capturas de demostración, instrucciones de instalación y una guía para contribuir con issues y pull requests.

## 0.14.0 — Ajustes visuales, letras y cuota de Cursor

- **Ajustes:** navegación por secciones y muestras de fuentes en vivo. Personaliza por separado las letras, el reloj y el texto general. Las letras admiten un tamaño del 75 % al 135 %.
- **Standby:** Reloj + música coloca el reloj a la izquierda y los controles debajo de la pista a la derecha. Música centra el reproductor cuando falta letra. El botón Letras aparece al encontrar una letra sincronizada.
- **Conexiones:** Cursor muestra la cuota semanal restante compartida con Grok y su fecha de reinicio. La consulta requiere Aside y una sesión de Grok iniciada.
- **Portadas y widgets:** sincronización de portadas entre reproductor, notch y widgets, y mejoras en los controles del widget de escritorio.

## 0.13.0 — Seguridad endurecida, calendario mensual, scrubber, letras y mejoras en el notch

- Seguridad endurecida: verificación de propietario y permisos de binario/directorio en `CodexExecutable`, sanitización de `CODEX_HOME`, rechazo de symlinks en la bandeja del notch (`NotchFilePolicy.isSafeFile`), rate-limiting de notificaciones distribuidas y `ENABLE_HARDENED_RUNTIME = YES`.
- Música y Notch compacto: barra de progreso interactiva (`NotchTrackProgress`) con búsqueda por arrastre (`seek`), letra sincronizada en vivo (`♪ ...`), icono vectorial de OpenAI/Codex (`CodexVectorIcon`) y retención contextual de la sección activa en el notch compacto (`NotchCompactPolicy`).
- Temporizador: cuenta regresiva en vivo (`mm:ss`) en el notch compacto, controles `−1m` / `+1m`, presets de `5, 10, 15, 25 y 45 min` y persistencia de preferencia de sonido.
- Agenda y Archivos: calendario mensual interactivo siempre visible al conectar Agenda (`NotchMonthCalendar`) con indicadores y filtro por día, detección de enlaces de videollamada (`NotchMeetingDetector` para Meet, Zoom, Teams, Webex y FaceTime) con botón **Unirse** en 1 clic, apertura rápida de archivos y menú nativo de compartir (Portapapeles, AirDrop, Correo, Mensajes).
- Sistema y teclado: opción **Abrir al iniciar sesión** (`SMAppService.mainApp`), **Abrir panel del notch** desde la barra de estado y navegación por teclado en el notch (`1`–`5`, `←`/`→`, `Espacio` y `Esc`).

## 0.12.0 — Conexiones y una isla integrada a la Mac

- Superficie unida al borde superior también en monitores sin cámara, sin separación ni cápsula flotante; conserva apertura, arrastre y geometría de entrada.
- Nueva pestaña Conexiones: Codex, reproducción, Calendario y estado de los widgets. La música desconectada ofrece una acción Conectar.
- Codex consulta los límites de la cuenta mediante el app server local, con conexión voluntaria, periodos reales, reinicios y selección de límite. Permite fijar el porcentaje restante en el compacto.
- Consultas de Codex acotadas, cancelación al desconectar/bloquear/dormir/salir, reintentos espaciados y datos caducos identificados. Sin tareas de IA, historial de uso ni copia de credenciales.
- Recuperación de widgets desde Ajustes con recarga explícita; el heartbeat renueva la caducidad visible y las instantáneas próximas a vencer no prolongan contenido obsoleto.
- Pruebas de protocolo local, límites múltiples, timeout, cancelación, caducidad y regresiones geométricas. La firma ad-hoc conserva sus requisitos de autorización de macOS.

## 0.10.1 — Sincronización y recuperación de widgets

- Publica el estado al iniciar sin esperar a la enumeración de WidgetCenter; un resultado vacío no borra la música.
- Botón Conectar/Actualizar utilizable sin metadatos, con lectura real completada antes de recargar.
- Portada y pausa mediante un único snapshot atómico; errores de acceso, caducidad y datos corruptos distinguibles.
- Recuperación tras actualizar Oruvi, reposo o cambios de contenido; selectores independientes conservados.
- Pruebas del pipeline asíncrono real y lectura desde otro proceso sandboxed, además del registro de la extensión.


## 0.10.0 — WidgetKit nativo

- Extensión de la galería de macOS, tamaños pequeño y mediano, portada, transporte y enlace a Standby.
- Se retira la tarjeta AppKit y sus controles de posición/pin; macOS administra el widget.
- Dos targets Xcode con App Intents metadata, extensión sandboxed y App Group compartido.
- Actualizaciones por cambios, instantánea acotada/atómica y validación de comandos contra contenido atrasado.
- El pipeline verifica que la extensión real, las firmas, las versiones y los metadatos estén dentro del DMG.


## 0.9.1 — widget visible y recuperable

- El widget aparece inicialmente si no hay preferencia guardada; respeta ocultaciones explícitas.
- Mostrar es una acción idempotente disponible en menú, Ajustes y notch; recupera posición y se eleva temporalmente.
- Fijación opcional al frente y asa real de arrastre sin interceptar los controles.
- Posiciones y tamaños antiguos se normalizan; reposo, bloqueo y Standby conservan su prioridad.
- Número de versión diferenciado, compilación visible, pruebas de preferencias/geometría y ventana AppKit real en CI.
- Sigue siendo una tarjeta propia de Oruvi, no un widget de la galería WidgetKit.

Reproducción del sistema incorporada desde el PR #4:

- Automático sigue Ahora suena; Apple Music y Spotify manuales se conservan.
- Tarjeta propia de escritorio con portada, controles y acceso a StandBy.
- Procesos acotados, portada local sin historial, suspensión y pruebas de regresión.


## 0.9.0 — Notch ligero, reproductores separados y MIT

Panel de música reducido: ancho base de 360 puntos y 158 puntos de contenido bajo la cámara, portada de 48 puntos y una sola fila de selector/transporte. Los otros widgets conservan 240 puntos de contenido. Se mantienen pestañas con iconos; Standby, Ajustes y Cerrar pasan al menú de tres puntos. Se elimina el pie de controles dispersos.

Selectores independientes y persistentes de Notch y Standby, con migración de la preferencia anterior sin sobrescribir elecciones posteriores. Automático permanece visible y las opciones explícitas se filtran por aplicaciones instaladas. Automático consulta Apple Music y Spotify en ejecución, sigue la reproducción nueva observada y resuelve otra vez al pulsar controles. Una aplicación pausada no oculta a otra que reproduce. El relevo cancela metadatos/letras/portadas obsoletos, sin duplicar el muestreador de fondo. La portada abre el reproductor elegido antes de abandonar Standby.

Detección de apertura por coordenadas de pantalla además de tracking nativo: cámara, borde superior inclusivo, 12 puntos laterales y 10 inferiores. Espera de apertura configurada en 35 ms, transición de 160 ms y cierre tolerante de 220 ms. Sondeo temporal solo cerca del notch, sin capturar teclas, modificar eventos o guardar historial. No aumenta la altura visual compacta. Se conserva el arrastre automático de archivos y los límites de sesión/Standby.

Licencia MIT estándar confirmada por el titular, Copyright (c) 2026 KaizenTrick. Incluida en el repositorio, recursos de la aplicación y DMG; se verifica que las copias coincidan. No se añaden restricciones incompatibles con MIT y se conservan los avisos de terceros.

Nuevas pruebas de selección, detección instalada, migración, bordes de cámara y modelo real de cambio de superficie. Se ejecutan en GitHub sin usar la Mac personal ni simular transferencias/permiso como verificación real. No hay nuevas mediciones de batería ni notarización de Apple.

## 0.8.1 — Entrada nativa permanente

Seguimiento AppKit independiente de música/portada, zona de acercamiento de archivos, protección ante datos de arrastres anteriores, navegación con iconos y recuperación de entrada al cambiar Space/despertar. Entitlement de Calendario para Hardened Runtime y comprobaciones de privacidad. La licencia quedaba pendiente en esta versión; se incorpora en 0.9.0 tras confirmación.

## 0.8.0 — Notch ajustado y widgets nativos

### Notch

Se eliminan los cuatro puntos adicionales bajo la franja de la cámara. La geometría usa coordenadas de pantalla y escala de píxeles; AppKit determina el tamaño, sin restricciones intrínsecas ni una segunda zona segura automática de SwiftUI. Las pantallas sin recorte conservan una isla superior. El indicador derecho es una nota musical visible únicamente si hay canción en reproducción; no muestra el icono de Standby al pausar.

El panel ampliado organiza Música, Archivos, Agenda y Temporizador en pestañas de alto estable. Conserva negro, tipografía del sistema, controles de primer clic, etiquetas accesibles y Reducir movimiento. Standby y Ajustes permanecen en el pie. El foco del teclado es explícito, no por hover; Esc cierra el panel. Los diálogos nativos y el arrastre suspenden el cierre automático. Standby automático no cubre el notch en uso.

### Widgets

Bandeja de hasta 20 referencias locales, arrastre desde Finder y hacia otras apps, selección múltiple, selector de archivos y mostrar en Finder. Duplicados acotados, validación fuera del hilo principal y protección frente a respuestas tardías después de vaciar. No se copian, mueven, borran ni persisten los originales.

AirDrop usa NSSharingService y el selector real de macOS. El usuario decide destinatario; el resultado se informa desde el delegado del servicio. Sin APIs privadas, listas de dispositivos inventadas ni cambios de Bluetooth/Wi-Fi.

Agenda opcional con EventKit y consentimiento explícito. macOS solicita acceso completo; Oruvi solo lee. Hasta seis eventos de los próximos siete días, con estados de permiso, carga, vacío y desconexión. Consultas en un actor, actualizaciones limitadas a la pestaña visible y sin persistencia ni envío de eventos a servidores.

Temporizador de 5/15/25 minutos con pausa, repetición y reinicio. ContinuousClock incluye reposo y no depende del reloj civil. Un único vencimiento de fondo; actualización visual cada segundo solo al mostrar el widget. Sonido opcional, apagado por defecto. No modifica Concentración ni la app Reloj.

### Validación y distribución

Nuevas pruebas para escalas y orígenes de pantalla, altura compacta, indicador, políticas de archivo y temporizador. Los PR compilan y verifican la aplicación/DMG en GitHub sin claves de publicación; únicamente main publica el feed firmado. Se conserva el instalador fijo Oruvi.dmg y Sparkle.

No se ha sustituido la validación interactiva de AirDrop, permisos reales de Calendario ni inspección visual en hardware físico por una compilación. No se operó una Mac personal para implementar esta versión. Continúa sin notarización de Apple y sin mediciones nuevas de batería/RAM.

## 0.7.0 — Notch, Spotify y descargas directas

### Interfaz

Panel notch original, persistente y no activante, con ampliación al pasar el puntero, controles de reproducción y acceso al Standby. Soporte de recorte físico y de isla compacta en pantallas sin cámara recortada. Al entrar en Standby se oculta de forma explícita; al salir vuelve sin abrir Ajustes ni quitar el foco al escritorio.

El reproductor sin canción muestra solo un botón musical. Cuando no hay letra disponible, el disco y los controles permanecen centrados. La petición manual muestra un aviso que se cierra solo; los estados de búsqueda, desconexión y letras desactivadas tienen mensajes diferentes.

Nueva malla predeterminada Aurora y selector Aurora / Atardecer / Medianoche. Interpolación explícita de color, aislada del árbol de vistas; la paleta provisional incluye el título de la canción.

### Reproducción

Puente local a Spotify desktop mediante Apple Events, además del de Apple Music. Selección automática o explícita del proveedor; comandos y cachés separados. Conversión de duración de Spotify de milisegundos a segundos. No se instalan reproductores, no se modifican bibliotecas y no se utilizan tokens de cuenta ni MediaRemote privado.

La portada de Spotify se obtiene de la URL proporcionada por su app, con dominios HTTPS acotados y límites de bytes. No se persiste ni se sustituye por otra portada de Apple. Las respuestas de canciones anteriores se descartan.

### Recursos

El notch compacto consulta metadatos a un ritmo menor que Standby y no mantiene animada la malla del escritorio. No busca letras para una superficie de letra oculta. Se evita consultar el segundo reproductor mientras el preferido esté reproduciendo. Se mantienen pausa por sueño/bloqueo, límite de imágenes, reloj monotónico y manejo de respuestas antiguas.

### Distribución

README orientado a instalación, archivo estable Oruvi.dmg por release, instalador numerado idéntico, SHA256SUMS y feed firmado. El feed usa la URL inmutable numerada. La release se publica solo después de subir todos los recursos; un fallo deja un borrador.

Script configure-downloads.sh para actualizar descripción, enlace y temas del repositorio, subir el commit local y verificar la publicación desde el Terminal del mantenedor. No modifica repositorios ajenos ni incorpora credenciales.

### Validación y límites

Verificación con reproducción sintética de cambio de proveedor, letras ausentes, aviso temporal, URL de imágenes, colores y relevo notch/Standby. No se validó reproducción real de Spotify en el Mac de desarrollo porque no está instalado. No se han medido batería ni memoria en una sesión prolongada. La distribución local continúa sin notarización de Apple; Ed25519 no equivale a Developer ID.

## 0.6.0

Actualizaciones con Sparkle y firmas Ed25519, publicación mediante GitHub Actions, geometría estable al alternar letras, estado apagado transparente y tipografías del sistema con pesos configurables.

## 0.5.0

Identidad propia de Oruvi, arranque AppKit explícito, recuperación de reproducción, controles homogéneos, protección multimedia e importación de preferencias de Luma.
