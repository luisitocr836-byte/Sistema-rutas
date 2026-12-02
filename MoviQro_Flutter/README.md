# MoviQro

MoviQro es un proyecto académico desarrollado por estudiantes del Instituto
Tecnológico de San Juan del Río. La idea es crear una herramienta que ayude a
las personas usuarias del transporte público a consultar rutas y estimar sus
tiempos de traslado, para que puedan comparar opciones y decidir cuál les
conviene.

El proyecto **no resuelve los problemas del transporte público de San Juan del
Río ni reemplaza la información de las autoridades o de los operadores**. Es
una propuesta tecnológica en desarrollo. Los tiempos son estimaciones, no
garantías, y dependen de la calidad y actualidad de los datos disponibles.

## Qué incluye

- Consulta y detalle de rutas y paradas.
- Mapa para explorar recorridos y ubicaciones disponibles.
- Seguimiento de unidades y cálculo de tiempo estimado de llegada (ETA), cuando
  hay datos para hacerlo.
- Favoritos e información de incidencias viales.
- Componentes para transmitir ubicación GPS desde una unidad autorizada.

La aplicación se conecta a Supabase, donde se guardan las lecturas GPS y los
registros históricos que usamos para consultar el servicio y revisar las
estimaciones. Los ETA son aproximados y dependen de que los datos estén
disponibles y actualizados.

## Tecnologías y para qué se usan

| Software o tecnología | Uso en MoviQro |
|---|---|
| **Flutter y Dart** | Flutter se usa para construir la aplicación móvil; Dart es el lenguaje de la interfaz y la lógica de la app. |
| **Android Studio y Android SDK** | Herramientas para abrir, compilar y probar la aplicación en Android, ya sea en un emulador o en un teléfono. |
| **Kotlin** | Lenguaje de la entrada nativa de Android. La mayor parte de la aplicación está escrita en Dart. |
| **Node.js y TypeScript** | Node.js ejecuta el backend. TypeScript se usa para el worker que procesa ubicaciones y calcula ETA. |
| **Supabase, PostgreSQL y PostGIS** | Supabase ofrece servicios de base de datos y comunicación en tiempo real; PostgreSQL guarda la información y PostGIS permite trabajar con rutas y ubicaciones geográficas. |
| **Google Maps** | Muestra mapas en la aplicación. Para habilitarlo en una instalación propia se necesita configurar una clave de Google Maps. |
| **OSRM (opcional)** | Proveedor de rutas viales que puede usar el backend para estimar trayectos. No proporciona información de tráfico en vivo. |
| **npm y Vitest** | npm instala las dependencias de Node.js y Vitest ejecuta las pruebas del backend. |

## Carpetas principales

| Carpeta | Contenido |
|---|---|
| `app-flutter/` | Aplicación móvil Flutter. |
| `backend/` | Worker ETA, servicios y pruebas de TypeScript. |
| `backend-sql/` | Migraciones, políticas, datos de ejemplo y propuestas SQL. Revisa cada archivo antes de ejecutarlo en una base de datos. |
| `datos-espaciales/` | Archivos geográficos de las rutas piloto; consulta su README para conocer su procedencia y estado. |
| `documentacion/` | Requisitos, arquitectura, modelo de datos, validación y limitaciones. |
| `docs/` | Notas técnicas de funciones en desarrollo. |

## Preparar el entorno

Para trabajar con la aplicación necesitas Flutter y Dart compatibles con
`app-flutter/pubspec.yaml`, además de Android Studio con el SDK de Android.
Para el backend se requiere Node.js 22.13 o superior dentro de la versión 22,
o Node.js 24.3 o superior dentro de la versión 24.

### Aplicación Android

La carpeta `app-flutter/` contiene el proyecto Flutter. En Windows, abre una
terminal en esa carpeta y ejecuta una vez el script para completar los archivos
de Android y descargar las dependencias:

```powershell
.\preparar_android.bat
```

Después puedes ejecutar la app en un emulador o dispositivo conectado:

```powershell
flutter run
```

Para consultar las rutas, ubicaciones y estimaciones guardadas en Supabase,
configura los valores locales de la app y sigue la documentación técnica antes
de conectar una base de datos. No publiques claves privadas ni incluyas la
clave `service_role` en la aplicación. La clave de Google Maps también debe
configurarse para que el mapa funcione.

### Backend

Desde la carpeta `MoviQro_Flutter/`, instala las dependencias del backend:

```powershell
npm run instalar
```

El backend necesita variables de entorno para conectarse a Supabase. Toma como
referencia `backend/.env.example` y guarda los valores reales en un archivo
local `backend/.env`; no subas ese archivo al repositorio. Con el entorno
configurado, puedes iniciar el worker y ejecutar las comprobaciones:

```powershell
npm run worker
npm test
npm run typecheck
```

El worker depende de la configuración y de una base de datos accesible. Las
pruebas y el chequeo de tipos no requieren que la app Flutter esté ejecutándose.

## Documentación adicional

- [Requisitos del proyecto](documentacion/01-requisitos.md)
- [Arquitectura y decisiones técnicas](documentacion/02-arquitectura-y-decisiones.md)
- [Modelo de datos](documentacion/03-modelo-de-datos.md)
- [Validación de los ETA](documentacion/04-validacion-eta.md)
- [Limitaciones y verificaciones](documentacion/05-limitaciones-y-verificacion.md)
- [Estado de los datos espaciales](datos-espaciales/LEEME.md)
