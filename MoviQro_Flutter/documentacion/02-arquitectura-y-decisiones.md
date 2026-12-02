# 02 · Arquitectura y decisiones técnicas

## Componentes

1. **App Android (Flutter/Dart; capa nativa Kotlin)** en `app-flutter/`: consulta rutas, paradas y ubicaciones en Supabase, y muestra las estimaciones ETA recibidas.
2. **Supabase**: PostgreSQL 16 + PostGIS, RLS, Realtime, Auth (`backend-sql/`).
3. **Worker ETA (Node/TypeScript)** en `backend/`: recibe las nuevas lecturas GPS de Supabase, procesa las posiciones válidas de las unidades y guarda las estimaciones en `estimaciones_eta`.
4. **Historial en Supabase**: se conservan lecturas GPS y estimaciones anteriores. Estos registros permiten revisar el comportamiento de las rutas y comparar los ETA calculados con los tiempos observados.
5. **Núcleo ETA en dos lenguajes**: `app-flutter/lib/core/` (Dart, utilizado por la aplicación y sus pruebas) y `backend/core/` (TypeScript, utilizado por el worker y las pruebas Vitest). Son **implementaciones paralelas** de la lógica; ver riesgo abajo.

## Flujo del ETA

lectura válida más reciente → descartar inválida/antigua (>60 s) → siguiente parada (proyección sobre el trazado, tolerancia 25 m) → distancia/duración del proveedor (OSRM/Google) → mezcla con velocidad suavizada (EMA α=0.4): `eta = w·vial + (1−w)·vehículo`, `w=0.6` por defecto; unidad detenida → solo duración vial; sin proveedor → `respaldo_ruta` (distancia por trazado ÷ velocidad suavizada o 15 km/h configurable). La fuente se registra en `fuente_calculo`.

## Decisiones

| Decisión | Motivo | Consecuencia |
|---|---|---|
| Flutter (Dart) + Kotlin | Pedido por el usuario para Android Studio; los documentos admitían RN o Flutter | Sin Flutter SDK no se pudo compilar aquí |
| Subcarpeta `android/` solo con overlay | El andamiaje de Gradle depende de la versión de Flutter; se genera con `flutter create` | Ejecutar `preparar_android` una vez |
| Configuración con `--dart-define-from-file` | Sin `.env` empaquetado como asset; sin secretos en el repo | `config/app.json` local e ignorado por git |
| OSRM por defecto (worker) | Sin cuota de pago | **Sin tráfico en vivo**; el servidor público no es adecuado para validar |
| ETA en worker de servidor | Protege claves, centraliza registro para validar | Requiere un proceso en ejecución |
| Núcleo duplicado (Dart + TS) | La app no puede ejecutar TS y el worker no puede ejecutar Dart sin SDK | **Riesgo de divergencia**: cualquier cambio de lógica debe hacerse en ambos y probarse en ambos |
| Segundo plano con servicio en primer plano de `geolocator` | Evita código nativo propio | No verificado en dispositivo |
| Tabla `conductores` | Vincular usuario Auth, unidad, identidad y rol GPS; solo el conductor principal transmite | La RPC valida el perfil activo y la ruta operativa; `autorizaciones_transmision` queda solo por compatibilidad |
| Columnas de trazabilidad (`origen_dato`, `fuente_datos`, `fuente_calculo`, `latencia_transmision_ms`) | Identificar la procedencia y el cálculo de las lecturas y estimaciones | Permite revisar los datos históricos y evaluar los ETA |
| GeoJSON como entrada cartográfica | Genera el SQL para actualizar rutas y paradas en Supabase | `npm run datos:generar` |
| `error_porcentual` (no `porcentaje_de_error`) | Coincide con el ER del Avance 2 | Nombre unificado |
