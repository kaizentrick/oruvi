# Oruvi: WidgetKit nativo y reproducción del sistema

## Añadir y recuperar el widget

Instala Oruvi en Aplicaciones y abre la app al menos una vez. Haz clic secundario en el escritorio, abre **Editar widgets** y busca **Oruvi**. El widget **Música y Standby** tiene tamaños pequeño, mediano y grande. macOS gestiona posición, tamaño, estilo y eliminación. La extensión está en `Oruvi.app/Contents/PlugIns/OruviWidgets.appex`.

Desde 0.10.0 no existe la tarjeta AppKit de 0.9.0/0.9.1. Se retiraron Mostrar, Mantener al frente y arrastre propio. Añadir o quitar widgets siempre es decisión del usuario desde macOS.

El widget se actualiza automáticamente. Si necesitas restablecer la conexión, abre **Oruvi → Ajustes → Widgets → Actualizar**.

A partir de la 0.16.1, Ajustes muestra la hora de la última publicación que la extensión confirmó haber leído. WidgetKit decide cuándo presenta esa lectura en el escritorio. Al estrenar una compilación o pulsar Actualizar, Oruvi comprueba si quedó en memoria un ejecutable anterior de su propia extensión. Solo solicita la salida de esa instancia si verifica el cambio de archivo y la ruta de Oruvi o de la sustitución de Sparkle. Si falta la confirmación, pide una recarga adicional una sola vez.

## Arquitectura

La extensión es un target WidgetKit real, sandboxed, con `NSExtensionPointIdentifier=com.apple.widgetkit-extension`. El pipeline genera un proyecto Xcode determinista en el directorio temporal de compilación. Xcode compila la app y la extensión, genera App Intents metadata en ambos targets y empotra la extensión. Las firmas se realizan desde los componentes internos hasta la app, antes del DMG.

`AudioPlaybackIntent` ejecuta los comandos en la aplicación contenedora. El cuerpo del widget abre el reproductor con `oruvi://player`. El botón de la esquina abre la pantalla completa con `oruvi://standby`. Los botones de transporte conservan su acción.

El widget refleja la superficie de reproducción activa de Oruvi. Se conservan las preferencias independientes Notch y Standby y sus selectores Automático/Apple Music/Spotify. Un botón verifica sesión, pista y selección antes de actuar. Si la representación quedó obsoleta, se recupera el estado real antes de pedir otro clic; no se controla una grabación diferente por accidente.

## Sincronización y consumo

La publicación no depende de que WidgetCenter enumere primero el widget: se escribe una única instantánea actual al iniciar y al cambiar reproducción, portada o estado. Una respuesta vacía o retrasada de WidgetCenter no borra esa instantánea.

La extensión no tiene una ventana permanente, bucle por segundo ni consultas musicales. Envía una señal sin metadatos al solicitar un timeline, deja una oportunidad asíncrona acotada de 600 ms para que la app publique y lee el estado. Los previews de la galería no solicitan conexión. Una señal solo mantiene temporalmente elegible el muestreador existente; nunca conecta un reproductor previamente desconectado ni envía un comando.

La app combina la presencia informada por WidgetCenter con una demanda temporal de hasta 20 minutos desde la última solicitud. Un temporizador de mantenimiento de 60 segundos, con tolerancia y suspendido durante reposo, revisa presencia y caducidad. No es otro temporizador de lectura de música. Cuando no hay presencia ni demanda vigente, el widget deja de mantener elegible el muestreador. El notch o Standby pueden seguir necesitándolo por separado.

Las publicaciones se agrupan durante 250 ms, sin cancelar indefinidamente las solicitudes forzadas. Los estados iguales no se reescriben salvo renovación de vigencia cada 10 minutos. Las recargas solicitadas se separan al menos 5 segundos; las señales de timeline no crean un ciclo de recarga. La extensión solicita un nuevo timeline a los 15 minutos y programa un estado seguro al caducar la instantánea. Todas son políticas de solicitud: WidgetKit conserva el presupuesto y puede demorar la actualización visual, especialmente con Oruvi en segundo plano. No se reproduce audio silencioso ni se simula una sesión de audio para eludir ese presupuesto.

Los controles esperan una lectura real y una escritura atómica antes de terminar el App Intent. Una sesión reiniciada invalida los botones antiguos. Los errores de acceso se reintentan de forma espaciada o por acción explícita; una resolución fallida del contenedor no queda memorizada para siempre.

## Datos compartidos y privacidad

La edición comunitaria usa [memoria compartida POSIX del App Group](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.application-groups) con permisos de propietario `0600`. El nombre incluye el grupo y un sufijo de usuario. Cada publicación crea una región nueva y marca la longitud como disponible al terminar la copia. El lector comprueba propietario, permisos, tamaño y contenido. Las compilaciones firmadas con un equipo de Apple mantienen el archivo atómico en la caché de su [contenedor autorizado](https://developer.apple.com/documentation/xcode/accessing-app-group-containers).

Una única instantánea JSON contiene los metadatos actuales, una miniatura JPEG de hasta 384 píxeles y 256 KiB, y su paleta. Al detener la reproducción, puedes conservar la última portada de Apple Music o Spotify desde Ajustes → Widgets. La instantánea tiene un límite de 512 KiB y caduca en una hora. La desconexión descarta la portada retenida, el reposo oculta el contenido y el cierre normal de Oruvi elimina la instantánea.

WidgetKit conserva representaciones bajo control de macOS. Oruvi no promete borrado o sustitución instantáneos de todas las representaciones ya archivadas por el sistema.

La extensión no tiene red, Apple Events, cámara ni micrófono. No se envían títulos de vídeos o navegadores a LRCLIB ni a catálogos musicales. La reproducción genérica mantiene los límites de MediaRemote: el proveedor debe publicar Ahora suena y aceptar los comandos. No se garantiza control de cada sonido del Mac.

## Firma y autorización del grupo

La edición comunitaria usa firma ad hoc y el grupo `group.com.kaizentrick.Oruvi` para la app y el widget, igual que las descargas de 0.14.1 y 0.15.0 beta. La edición con Developer ID requiere notarización de Apple y utiliza el grupo del equipo de firma, `<Team ID>.com.kaizentrick.Oruvi`.

Sparkle usa Ed25519 para verificar el feed y el instalador. macOS controla por separado el acceso al App Group y puede pedir consentimiento para compartir datos según las políticas del equipo.

## Verificación en GitHub

Se conservan las pruebas de reproducción, preferencias, notch, letras y seguridad. La cobertura nueva comprueba el controlador asíncrono real: observación del modelo → miniatura → archivo atómico → solicitud de recarga. Se prueban bootstrap antes de enumeración, respuestas cero tardías, múltiples widgets, señales repetidas sin recargas infinitas, portada tardía, cambio de canción, pausa, reposo, desconexión y cierre.

Un ensayo separado usa dos paquetes con firma ad hoc y un grupo de prueba aislado. Un proceso publica datos sintéticos. El segundo se ejecuta en el sandbox, verifica el título, la portada de tamaño máximo y los controles, y comprueba que la publicación desaparece tras la limpieza.

Se verifican los bundles reales, versión común, arquitectura, entitlements, metadata del App Intent, firmas y copia dentro del DMG. LaunchServices/PlugInKit comprueban el registro temporal de la extensión en el runner; no se invocan en la Mac del usuario ni durante el inicio normal de la app.

Estos ensayos no equivalen a pulsar widgets con reproducción real en todos los Mac. Los runners pueden tener una configuración SIP distinta: leer el grupo en CI no demuestra autorización en una Mac personal. Se deben distinguir la entrega probada con datos sintéticos, el registro de la extensión y las pruebas interactivas de permisos y reproductores reales. No se afirman benchmarks de energía ni latencias medidas en el equipo del usuario.

Referencias primarias:
- https://developer.apple.com/documentation/widgetkit/creating-a-widget-extension
- https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities
- https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date
- https://developer.apple.com/documentation/appintents/audioplaybackintent
- https://developer.apple.com/forums/thread/721701
