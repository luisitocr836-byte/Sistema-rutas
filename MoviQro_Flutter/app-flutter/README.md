# Aplicación móvil de MoviQro

Esta carpeta contiene la aplicación Android de MoviQro, desarrollada con
Flutter y Dart. Forma parte de un proyecto académico de estudiantes del
Instituto Tecnológico de San Juan del Río. Su propósito es apoyar a las
personas usuarias al consultar rutas y estimar sus tiempos de traslado; no
soluciona los problemas del transporte público ni ofrece tiempos garantizados.

Para conocer el propósito completo del proyecto, las tecnologías utilizadas y
la organización de las carpetas, consulta el [README principal](../README.md).

## Preparar y ejecutar

Requisitos: Flutter y Dart compatibles con `pubspec.yaml`, Android Studio y el
SDK de Android. En Windows, ejecuta una vez el script de preparación:

```powershell
.\preparar_android.bat
```

Luego inicia la aplicación en un emulador o teléfono Android:

```powershell
flutter run
```

La app consulta en Supabase los datos de rutas y ubicaciones disponibles. En
esa base también se conservan registros históricos para revisar las
estimaciones. Los tiempos de llegada son aproximados y dependen de la
disponibilidad y actualidad de los datos.

## Pruebas y análisis

```powershell
flutter test
flutter analyze
```

## Configuración

Para usar Supabase, configura los valores locales de la aplicación antes de
ejecutarla. Para mostrar el mapa también se necesita una clave de Google Maps.
No agregues secretos ni la clave `service_role` a la app o al repositorio.
