import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/entorno.dart';
import '../core/core.dart';

enum ModoTransmision { real }

enum EstadoTransmision {
  detenido,
  iniciando,
  activo,
  deteniendo,
  sinPermiso,
  noAutorizado,
  error,
}

class EstadisticasTransmision {
  final EstadoTransmision estado;
  final int enviadas;
  final int pendientes;
  final int descartadas;
  final String? ultimoError;
  final LecturaGps? ultimaLectura;

  /// Milisegundos que tardó el último envío (ida y vuelta al servidor).
  final int? ultimaDuracionEnvioMs;

  const EstadisticasTransmision({
    this.estado = EstadoTransmision.detenido,
    this.enviadas = 0,
    this.pendientes = 0,
    this.descartadas = 0,
    this.ultimoError,
    this.ultimaLectura,
    this.ultimaDuracionEnvioMs,
  });

  EstadisticasTransmision copiarCon({
    EstadoTransmision? estado,
    int? enviadas,
    int? pendientes,
    int? descartadas,
    Object? ultimoError = _sinCambio,
    LecturaGps? ultimaLectura,
    int? ultimaDuracionEnvioMs,
  }) =>
      EstadisticasTransmision(
        estado: estado ?? this.estado,
        enviadas: enviadas ?? this.enviadas,
        pendientes: pendientes ?? this.pendientes,
        descartadas: descartadas ?? this.descartadas,
        ultimoError: identical(ultimoError, _sinCambio)
            ? this.ultimoError
            : ultimoError as String?,
        ultimaLectura: ultimaLectura ?? this.ultimaLectura,
        ultimaDuracionEnvioMs:
            ultimaDuracionEnvioMs ?? this.ultimaDuracionEnvioMs,
      );
}

const Object _sinCambio = Object();

/// Escribe un lote de filas en coordenadas_log. Lanza si falla (sin red, RLS, etc.).
typedef EnviarLote = Future<void> Function(List<Map<String, Object?>> filas);

abstract interface class ServicioTransmisionGps {
  EstadisticasTransmision get estadisticas;

  Future<void> iniciar();

  Future<void> detener();
}

typedef CrearServicioTransmisionGps = ServicioTransmisionGps Function(
  int idUnidad,
  Duration intervalo,
  void Function(EstadisticasTransmision) alCambiar,
);

class ErrorAutorizacionTransmision implements Exception {
  final String message;

  const ErrorAutorizacionTransmision(this.message);

  @override
  String toString() => message;
}

bool _esRechazoDeAutorizacion(Object error) {
  if (error is AuthException) {
    return error.statusCode == '401' ||
        error.statusCode == '403' ||
        error.code == 'session_not_found' ||
        error.code == 'invalid_jwt';
  }
  if (error is! PostgrestException) return false;

  final mensaje = '${error.message} ${error.details}'.toLowerCase();
  return error.code == '42501' ||
      error.code == 'PGRST301' ||
      error.code == 'PGRST302' ||
      error.code == 'PGRST303' ||
      mensaje.contains('gps no autorizado') ||
      mensaje.contains('conductor no autorizado') ||
      mensaje.contains('unidad no operativa') ||
      mensaje.contains('ruta asignada no está activa');
}

/// Envío real a Supabase (requiere sesión de un usuario autorizado).
EnviarLote enviarASupabase(SupabaseClient db) => (filas) async {
      try {
        final resultado =
            await db.rpc('gps_recibir', params: {'p_filas': filas});
        // El servidor puede descartar muestras; el contador indica lecturas entregadas.
        if (resultado is! Map) throw StateError('Respuesta GPS inválida');
      } catch (error) {
        if (_esRechazoDeAutorizacion(error)) {
          throw ErrorAutorizacionTransmision(error.toString());
        }
        rethrow;
      }
    };

abstract interface class FuenteUbicacionGps {
  Future<bool> servicioHabilitado();

  Future<String?> solicitarPermisos();

  Stream<LecturaGps> posiciones(Duration intervalo);
}

class FuenteUbicacionGeolocator implements FuenteUbicacionGps {
  @override
  Future<bool> servicioHabilitado() => Geolocator.isLocationServiceEnabled();

  @override
  Future<String?> solicitarPermisos() async {
    var permiso = await Geolocator.checkPermission();
    if (permiso == LocationPermission.denied) {
      permiso = await Geolocator.requestPermission();
    }
    if (permiso == LocationPermission.denied ||
        permiso == LocationPermission.deniedForever ||
        permiso == LocationPermission.unableToDetermine) {
      return 'Se necesita permiso de ubicación precisa. Actívalo en los ajustes del dispositivo.';
    }

    final precision = await Geolocator.getLocationAccuracy();
    if (precision != LocationAccuracyStatus.precise) {
      return 'Activa la ubicación precisa para transmitir.';
    }

    if (defaultTargetPlatform == TargetPlatform.android) {
      var notificaciones = await Permission.notification.status;
      if (!notificaciones.isGranted) {
        notificaciones = await Permission.notification.request();
      }
      if (!notificaciones.isGranted) {
        return 'Activa las notificaciones para mostrar el estado de la transmisión GPS.';
      }
    }

    return null;
  }

  @override
  Stream<LecturaGps> posiciones(Duration intervalo) {
    final settings = AndroidSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 0,
      intervalDuration: intervalo,
      foregroundNotificationConfig: const ForegroundNotificationConfig(
        notificationTitle: 'MoviQro · GPS activo',
        notificationText:
            'Transmitiendo la ubicación de la unidad. Abre MoviQro para detener la transmisión.',
        notificationChannelName: 'Transmisión GPS',
        enableWakeLock: true,
        setOngoing: true,
      ),
    );

    return Geolocator.getPositionStream(locationSettings: settings).map((pos) {
      return LecturaGps(
        latitud: pos.latitude,
        longitud: pos.longitude,
        velocidadKmh: velocidadDispositivoAKmh(pos.speed),
        precisionM: pos.accuracy,
        timestampMs: pos.timestamp.millisecondsSinceEpoch,
        origen: pos.isMocked ? OrigenDato.simulado : OrigenDato.real,
      );
    });
  }
}

String? validarLecturaTransmision(
  LecturaGps lectura, {
  required int ahoraMs,
}) {
  if (lectura.origen != OrigenDato.real) {
    return 'Ubicación simulada rechazada.';
  }

  final edad = ahoraMs - lectura.timestampMs;
  if (edad > 15000 || edad < -2000) {
    return 'Lectura GPS fuera de vigencia.';
  }

  final precision = lectura.precisionM;
  if (precision == null ||
      !precision.isFinite ||
      precision <= 0 ||
      precision > 20) {
    return 'Precisión GPS insuficiente.';
  }

  final velocidad = lectura.velocidadKmh;
  if (velocidad != null &&
      (!velocidad.isFinite || velocidad < 0 || velocidad > 110)) {
    return 'Velocidad GPS fuera de rango.';
  }

  final coordenadas = validarCoordenadas(lectura.latitud, lectura.longitud);
  if (!coordenadas.valido) {
    return 'Lectura descartada: ${coordenadas.motivo}';
  }
  return null;
}

/// Transmisor GPS (módulo emisor).
///  - Captura latitud, longitud, velocidad (km/h), marca de tiempo y precisión.
///  - Valida cada lectura; descarta las inválidas sin interrumpir la captura.
///  - Acumula hasta 20 posiciones en un buffer y reintenta ante fallos de conectividad.
///  - Android: servicio en primer plano de Geolocator con notificación persistente.
class TransmisorGps implements ServicioTransmisionGps {
  final int idUnidad;
  final Duration intervalo;
  final ModoTransmision modo;
  final EnviarLote? enviar;
  final void Function(EstadisticasTransmision) alCambiar;
  final FuenteUbicacionGps _fuenteGps;

  final BufferTelemetria _buffer =
      BufferTelemetria(Parametros.maxBufferTransmision);
  StreamSubscription<LecturaGps>? _suscripcion;
  Future<void> _envioEnCurso = Future<void>.value();
  bool _activo = false;
  int _generacion = 0;
  EstadisticasTransmision _est = const EstadisticasTransmision();

  TransmisorGps({
    required this.idUnidad,
    required this.intervalo,
    required this.modo,
    required this.enviar,
    required this.alCambiar,
    FuenteUbicacionGps? fuenteGps,
  }) : _fuenteGps = fuenteGps ?? FuenteUbicacionGeolocator();

  @override
  EstadisticasTransmision get estadisticas => _est;

  void _publicar({
    EstadoTransmision? estado,
    int? enviadas,
    Object? ultimoError = _sinCambio,
    LecturaGps? ultimaLectura,
    int? ultimaDuracionEnvioMs,
  }) {
    _est = _est.copiarCon(
      estado: estado,
      enviadas: enviadas,
      pendientes: _buffer.tamano,
      descartadas: _buffer.descartadas,
      ultimoError: ultimoError,
      ultimaLectura: ultimaLectura,
      ultimaDuracionEnvioMs: ultimaDuracionEnvioMs,
    );
    alCambiar(_est);
  }

  @override
  Future<void> iniciar() async {
    if (_activo) return;
    _activo = true;
    final generacion = ++_generacion;
    _envioEnCurso = Future<void>.value();
    _publicar(estado: EstadoTransmision.iniciando, ultimoError: null);

    try {
      if (!await _fuenteGps.servicioHabilitado()) {
        _fallarInicio(
          generacion,
          EstadoTransmision.error,
          'El GPS del dispositivo está desactivado. Actívalo en los ajustes.',
        );
        return;
      }
      if (!_vigente(generacion)) return;

      final errorPermisos = await _fuenteGps.solicitarPermisos();
      if (!_vigente(generacion)) return;
      if (errorPermisos != null) {
        _fallarInicio(
          generacion,
          EstadoTransmision.sinPermiso,
          errorPermisos,
        );
        return;
      }

      final suscripcion = _fuenteGps.posiciones(intervalo).listen(
        (lectura) => unawaited(_procesar(lectura, generacion)),
        onError: (Object error, StackTrace stackTrace) {
          unawaited(_fallarStream(generacion, error));
        },
        onDone: () {
          unawaited(_finalizarStream(generacion));
        },
      );
      if (!_vigente(generacion)) {
        await suscripcion.cancel();
        return;
      }
      _suscripcion = suscripcion;
      _publicar(estado: EstadoTransmision.activo);
    } catch (e) {
      _fallarInicio(
        generacion,
        EstadoTransmision.error,
        'No se pudo iniciar el GPS: $e',
      );
    }
  }

  bool _vigente(int generacion) => _activo && generacion == _generacion;

  void _fallarInicio(
    int generacion,
    EstadoTransmision estado,
    String mensaje,
  ) {
    if (!_vigente(generacion)) return;
    _activo = false;
    _generacion++;
    _buffer.limpiar();
    _publicar(estado: estado, ultimoError: mensaje);
  }

  Future<void> _fallarStream(int generacion, Object error) async {
    if (!_vigente(generacion)) return;
    _activo = false;
    final nuevaGeneracion = ++_generacion;
    _buffer.limpiar();
    final suscripcion = _suscripcion;
    _suscripcion = null;
    await suscripcion?.cancel();
    if (_generacion != nuevaGeneracion) return;
    _publicar(
      estado: EstadoTransmision.error,
      ultimoError: 'Error del GPS: $error',
    );
  }

  Future<void> _finalizarStream(int generacion) async {
    if (!_vigente(generacion)) return;
    _activo = false;
    _generacion++;
    _buffer.limpiar();
    _suscripcion = null;
    _publicar(
      estado: EstadoTransmision.error,
      ultimoError: 'El stream GPS terminó inesperadamente.',
    );
  }

  Future<void> _rechazarAutorizacion(
    int generacion,
    ErrorAutorizacionTransmision error,
  ) async {
    if (!_vigente(generacion)) return;
    _activo = false;
    final nuevaGeneracion = ++_generacion;
    _buffer.limpiar();
    final suscripcion = _suscripcion;
    _suscripcion = null;
    await suscripcion?.cancel();
    if (_generacion != nuevaGeneracion) return;
    _publicar(
      estado: EstadoTransmision.noAutorizado,
      ultimoError:
          'El servidor rechazó la autorización GPS. Inicia sesión y verifica tu perfil de conductor. ${error.message}',
    );
  }

  Future<void> _procesar(LecturaGps lectura, int generacion) async {
    if (!_vigente(generacion)) return;

    final error = validarLecturaTransmision(
      lectura,
      ahoraMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (error != null) {
      _publicar(ultimoError: error);
      return;
    }
    if (modo == ModoTransmision.real && lectura.origen == OrigenDato.simulado) {
      return;
    }
    if (!_vigente(generacion)) return;

    _buffer.agregar(lectura);
    _publicar(ultimaLectura: lectura);

    final envio = enviar;
    if (envio == null) return;
    await _programarEnvio(envio, generacion);
  }

  Future<void> _programarEnvio(EnviarLote envio, int generacion) {
    final t0 = DateTime.now().millisecondsSinceEpoch;
    final siguiente = _envioEnCurso.then((_) async {
      if (!_activo || generacion != _generacion) return;

      final r = await _buffer.vaciar(
        (lote) => envio([
          for (final l in lote) aFilaCoordenadasLog(idUnidad, l),
        ]),
      );
      if (!_activo || generacion != _generacion) return;

      if (r.error != null) {
        if (r.error case final ErrorAutorizacionTransmision error) {
          await _rechazarAutorizacion(generacion, error);
          return;
        }
        _publicar(
          ultimoError:
              'Sin conexión o rechazo del servidor: ${r.error}. Se reintentará (${_buffer.tamano} en buffer).',
        );
      } else if (r.enviadas > 0) {
        _publicar(
          enviadas: _est.enviadas + r.enviadas,
          ultimoError: null,
          ultimaDuracionEnvioMs: DateTime.now().millisecondsSinceEpoch - t0,
        );
      }
    });

    _envioEnCurso = siguiente;
    return siguiente;
  }

  @override
  Future<void> detener() async {
    _activo = false;
    _generacion++;

    _buffer.limpiar();
    await _suscripcion?.cancel();
    _suscripcion = null;

    _publicar(
      estado: EstadoTransmision.detenido,
      ultimoError: null,
    );
  }
}
