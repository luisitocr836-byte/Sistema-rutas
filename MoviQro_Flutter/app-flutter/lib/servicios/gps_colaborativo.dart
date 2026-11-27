import 'dart:async';
import 'dart:math';

import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/gps_colaborativo.dart';

class UnidadGpsPrincipal {
  const UnidadGpsPrincipal({
    required this.idUnidad,
    required this.idRuta,
    required this.latitud,
    required this.longitud,
    required this.timestamp,
    required this.velocidadKmh,
  });

  final int idUnidad;
  final int idRuta;
  final double latitud;
  final double longitud;
  final DateTime timestamp;
  final double? velocidadKmh;
}

abstract interface class GatewayGpsColaborativo {
  String? get usuarioId;
  bool get usuarioAnonimo;
  Future<void> iniciarSesionAnonima();
  Future<void> guardarConsentimiento(bool activo);
  Future<List<UnidadGpsPrincipal>> consultarUnidadesPrincipales();
  Future<bool> enviarObservacion(Map<String, Object?> observacion);
}

class GatewaySupabaseGpsColaborativo implements GatewayGpsColaborativo {
  GatewaySupabaseGpsColaborativo(
    this._db, {
    this.obtenerTokenCaptcha,
  });
  final SupabaseClient _db;
  final Future<String?> Function()? obtenerTokenCaptcha;

  @override
  String? get usuarioId => _db.auth.currentUser?.id;

  @override
  bool get usuarioAnonimo => _db.auth.currentUser?.isAnonymous ?? false;

  @override
  Future<void> iniciarSesionAnonima() async {
    final captchaToken = await obtenerTokenCaptcha?.call();
    await _db.auth.signInAnonymously(captchaToken: captchaToken);
  }

  @override
  Future<void> guardarConsentimiento(bool activo) async {
    final response = await _db.rpc(
      'gps_colaboracion_consentimiento',
      params: {'p_activo': activo},
    );
    if (response != true) {
      throw StateError('No se pudo confirmar el consentimiento GPS.');
    }
  }

  @override
  Future<List<UnidadGpsPrincipal>> consultarUnidadesPrincipales() async {
    final filas = await _db
        .from('unidades')
        .select(
            'id_unidad,id_ruta,ultima_latitud,ultima_longitud,ultima_actualizacion,ultima_velocidad_kmh,ultimo_origen_dato,estado_operativo')
        .inFilter('estado_operativo', ['en_ruta', 'desvio'])
        .eq('ultimo_origen_dato', 'real')
        .not('id_ruta', 'is', null)
        .not('ultima_latitud', 'is', null)
        .not('ultima_longitud', 'is', null);

    return filas.map((fila) {
      final ruta = fila['id_ruta'];
      final tiempo = DateTime.tryParse(
        fila['ultima_actualizacion']?.toString() ?? '',
      );
      if (ruta is! num || tiempo == null) {
        throw const FormatException('Posición principal con campos inválidos.');
      }
      return UnidadGpsPrincipal(
        idUnidad: (fila['id_unidad'] as num).toInt(),
        idRuta: ruta.toInt(),
        latitud: (fila['ultima_latitud'] as num).toDouble(),
        longitud: (fila['ultima_longitud'] as num).toDouble(),
        timestamp: tiempo.toUtc(),
        velocidadKmh: (fila['ultima_velocidad_kmh'] as num?)?.toDouble(),
      );
    }).toList();
  }

  @override
  Future<bool> enviarObservacion(Map<String, Object?> observacion) async {
    final respuesta = await _db.rpc(
      'gps_recibir_colaboracion',
      params: {'p_observacion': observacion},
    );
    if (respuesta is! Map || respuesta['aceptada'] != true) {
      throw StateError('El servidor no confirmó la observación GPS.');
    }
    return true;
  }
}

abstract interface class FuentePosicionGps {
  Stream<Position> posiciones();
}

class FuenteGeolocatorGps implements FuentePosicionGps {
  @override
  Stream<Position> posiciones() => Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 0,
          timeLimit: Duration(seconds: 15),
        ),
      );
}

double distanciaGpsM(
  double latitudA,
  double longitudA,
  double latitudB,
  double longitudB,
) {
  return Geolocator.distanceBetween(
    latitudA,
    longitudA,
    latitudB,
    longitudB,
  );
}

String crearIdMuestra() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex =
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

bool posicionValida(Position p, DateTime ahora) {
  final antiguedad = ahora.difference(p.timestamp.toUtc());
  return p.latitude.isFinite &&
      !p.isMocked &&
      p.longitude.isFinite &&
      p.latitude >= -90 &&
      p.latitude <= 90 &&
      p.longitude >= -180 &&
      p.longitude <= 180 &&
      !(p.latitude == 0 && p.longitude == 0) &&
      p.accuracy.isFinite &&
      p.accuracy > 0 &&
      p.accuracy <= ConfigGpsColaborativo.precisionMaximaM &&
      antiguedad <= ConfigGpsColaborativo.antiguedadMaxima &&
      antiguedad >= -ConfigGpsColaborativo.toleranciaTemporal &&
      (p.speed < 0 ||
          p.speed.isFinite &&
              p.speed * 3.6 <= ConfigGpsColaborativo.velocidadMaximaKmh);
}
