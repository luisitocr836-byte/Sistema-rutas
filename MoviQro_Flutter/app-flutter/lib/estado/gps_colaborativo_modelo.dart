import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/gps_colaborativo.dart';
import '../servicios/gps_colaborativo.dart';

typedef CrearGatewayGpsColaborativo = GatewayGpsColaborativo Function();
typedef CrearFuentePosicionGps = FuentePosicionGps Function();
typedef VerificarPermisosGpsColaborativo = Future<void> Function();

class _MuestraPendiente {
  const _MuestraPendiente({
    required this.posicion,
    required this.unidad,
    required this.payload,
  });

  final Position posicion;
  final UnidadGpsPrincipal unidad;
  final Map<String, Object?> payload;
}

class GpsColaborativoModelo extends ChangeNotifier with WidgetsBindingObserver {
  GpsColaborativoModelo({
    required CrearGatewayGpsColaborativo crearGateway,
    CrearFuentePosicionGps crearFuente = _crearFuenteGeolocator,
    VerificarPermisosGpsColaborativo verificarPermisos =
        _verificarPermisosGeolocator,
    VerificarPermisosGpsColaborativo verificarPermisosActuales =
        _verificarPermisosActualesGeolocator,
    Stream<String?>? cambiosUsuario,
    DateTime Function()? reloj,
  })  : _crearGateway = crearGateway,
        _crearFuente = crearFuente,
        _verificarPermisos = verificarPermisos,
        _verificarPermisosActuales = verificarPermisosActuales,
        _reloj = reloj ?? DateTime.now {
    WidgetsBinding.instance.addObserver(this);
    _cambiosSesion = cambiosUsuario?.listen(_alCambiarUsuario);
  }

  final CrearGatewayGpsColaborativo _crearGateway;
  final CrearFuentePosicionGps _crearFuente;
  final VerificarPermisosGpsColaborativo _verificarPermisos;
  final VerificarPermisosGpsColaborativo _verificarPermisosActuales;
  final DateTime Function() _reloj;
  StreamSubscription<String?>? _cambiosSesion;
  StreamSubscription<Position>? _suscripcion;
  Timer? _intervalo;
  GatewayGpsColaborativo? _gateway;
  String? _usuarioColaboracion;
  Position? _ultimaPosicion;
  _MuestraPendiente? _muestraPendiente;
  String? _error;
  bool _activo = false;
  bool _consentimiento = false;
  bool _ocupado = false;
  bool _destruido = false;
  int _revision = 0;
  DateTime _ultimoEnvio = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _ultimaMuestraEvaluada;
  DateTime? _proximoIntento;
  int _intentosError = 0;
  bool _enPrimerPlano = true;

  static const _claveRevocacionPendiente =
      'gps_colaborativo_revocacion_pendiente';

  static FuentePosicionGps _crearFuenteGeolocator() => FuenteGeolocatorGps();

  static Future<void> _verificarPermisosGeolocator() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw StateError('Activa el GPS del dispositivo.');
    }
    var permiso = await Geolocator.checkPermission();
    if (permiso == LocationPermission.denied) {
      permiso = await Geolocator.requestPermission();
    }
    if (permiso == LocationPermission.denied ||
        permiso == LocationPermission.deniedForever) {
      throw StateError('Se requiere permiso de ubicación precisa.');
    }
    if (permiso != LocationPermission.whileInUse &&
        permiso != LocationPermission.always) {
      throw StateError('El permiso de ubicación no es suficiente.');
    }
    if (await Geolocator.getLocationAccuracy() !=
        LocationAccuracyStatus.precise) {
      throw StateError('Se requiere permiso de ubicación precisa.');
    }
  }

  static Future<void> _verificarPermisosActualesGeolocator() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw StateError('El servicio de ubicación fue desactivado.');
    }
    final permiso = await Geolocator.checkPermission();
    if (permiso != LocationPermission.whileInUse &&
        permiso != LocationPermission.always) {
      throw StateError('El permiso de ubicación fue revocado.');
    }
    if (await Geolocator.getLocationAccuracy() !=
        LocationAccuracyStatus.precise) {
      throw StateError('El permiso de ubicación precisa fue revocado.');
    }
  }
  bool get activo => _activo;
  bool get consentimiento => _consentimiento;
  bool get ocupado => _ocupado;
  String? get error => _error;
  Position? get ultimaPosicion => _ultimaPosicion;

  Future<void> activar() async {
    if (_activo || _ocupado || _destruido || !_enPrimerPlano) return;
    final revision = ++_revision;
    _ocupado = true;
    _error = null;
    _avisar();

    try {
      final gateway = _crearGateway();
      _gateway = gateway;
      if (gateway.usuarioId != null && !gateway.usuarioAnonimo) {
        throw StateError(
          'GPS colaborativo no está disponible en una sesión de conductor.',
        );
      }
      if (gateway.usuarioId == null) {
        await gateway.iniciarSesionAnonima();
      }
      if (!_sigueVigente(revision)) return;
      if (!gateway.usuarioAnonimo || gateway.usuarioId == null) {
        throw StateError('Supabase no creó una sesión anónima válida.');
      }
      _usuarioColaboracion = gateway.usuarioId;
      await _aplicarRevocacionPendiente(gateway);
      if (!_sigueVigente(revision)) return;

      await _verificarPermisos();
      if (!_sigueVigente(revision)) return;

      _consentimiento = true;
      await gateway.guardarConsentimiento(true);
      if (!_sigueVigente(revision)) {
        await _revocarSesion(gateway, _usuarioColaboracion);
        return;
      }
      if (!gateway.usuarioAnonimo ||
          gateway.usuarioId != _usuarioColaboracion) {
        throw StateError(
            'La sesión cambió durante el inicio de la colaboración.');
      }
      _suscripcion = _crearFuente().posiciones().listen(
            (posicion) => unawaited(_procesar(posicion, revision)),
            onError: (Object error, StackTrace stack) {
              unawaited(_fallar(error, revision));
            },
            onDone: () => unawaited(_fallar(
              StateError('El flujo GPS terminó inesperadamente.'),
              revision,
            )),
            cancelOnError: true,
          );
      _intervalo = Timer.periodic(
        ConfigGpsColaborativo.intervalo,
        (_) => unawaited(_procesarPendiente(revision)),
      );
      _activo = true;
    } catch (error) {
      _error = _mensaje(error);
      await _revocarConsentimiento();
      _usuarioColaboracion = null;
      rethrow;
    } finally {
      _ocupado = false;
      _avisar();
    }
  }

  Future<void> desactivar() async {
    if (!_activo && !_ocupado && !_consentimiento) return;
    ++_revision;
    _activo = false;
    _intervalo?.cancel();
    _intervalo = null;
    await _suscripcion?.cancel();
    _suscripcion = null;
    _ultimaPosicion = null;
    _muestraPendiente = null;
    _ultimaMuestraEvaluada = null;
    _proximoIntento = null;
    _intentosError = 0;
    await _revocarConsentimiento();
    _usuarioColaboracion = null;
    _avisar();
  }

  Future<void> _procesar(Position posicion, int revision) async {
    if (!_sigueVigente(revision) ||
        !_activo ||
        !posicionValida(posicion, _reloj().toUtc())) {
      return;
    }
    try {
      await _verificarPermisosActuales();
    } catch (error) {
      if (_sigueVigente(revision)) {
        _error = _mensaje(error);
        await desactivar();
      }
      return;
    }
    if (!_sigueVigente(revision) || !_activo) return;
    _ultimaPosicion = posicion;
    if (_reloj().difference(_ultimoEnvio) < ConfigGpsColaborativo.intervalo) {
      _avisar();
      return;
    }
    await _procesarPendiente(revision);
  }

  Future<void> _procesarPendiente(int revision) async {
    final gateway = _gateway;
    if (!_sigueVigente(revision) || !_activo) return;
    if (gateway != null &&
        (!gateway.usuarioAnonimo ||
            gateway.usuarioId != _usuarioColaboracion)) {
      _error = 'La sesión cambió; GPS colaborativo detenido.';
      await desactivar();
      return;
    }
    if (gateway == null || _ocupado) {
      return;
    }
    if (_proximoIntento != null && _reloj().isBefore(_proximoIntento!)) {
      return;
    }
    var pendiente = _muestraPendiente;
    if (pendiente != null &&
        !posicionValida(pendiente.posicion, _reloj().toUtc())) {
      _muestraPendiente = null;
      pendiente = null;
    }
    final posicion = pendiente?.posicion ?? _ultimaPosicion;
    if (posicion == null || !posicionValida(posicion, _reloj().toUtc())) {
      return;
    }
    if (pendiente == null &&
        _ultimaMuestraEvaluada == posicion.timestamp.toUtc()) {
      return;
    }
    _ocupado = true;
    try {
      try {
        await _verificarPermisosActuales();
      } catch (error) {
        _error = _mensaje(error);
        await desactivar();
        return;
      }
      if (!_sigueVigente(revision) || !_activo) {
        return;
      }
      if (!gateway.usuarioAnonimo ||
          gateway.usuarioId != _usuarioColaboracion) {
        _error = 'La sesión cambió; GPS colaborativo detenido.';
        await desactivar();
        return;
      }
      if (pendiente == null) {
        final unidades = await gateway.consultarUnidadesPrincipales();
        if (!_sigueVigente(revision) || !_activo) return;
        if (!posicionValida(posicion, _reloj().toUtc())) return;
        final ahora = _reloj().toUtc();
        UnidadGpsPrincipal? candidata;
        var distanciaCandidataM = double.infinity;
        for (final unidad in unidades) {
          final edad = ahora.difference(unidad.timestamp);
          final diferenciaTemporal =
              posicion.timestamp.toUtc().difference(unidad.timestamp).abs();
          if (edad > ConfigGpsColaborativo.antiguedadMaxima ||
              edad < -ConfigGpsColaborativo.toleranciaTemporal ||
              diferenciaTemporal > ConfigGpsColaborativo.toleranciaTemporal ||
              !unidad.latitud.isFinite ||
              !unidad.longitud.isFinite ||
              unidad.latitud < -90 ||
              unidad.latitud > 90 ||
              unidad.longitud < -180 ||
              unidad.longitud > 180) {
            continue;
          }
          final distancia = distanciaGpsM(
            posicion.latitude,
            posicion.longitude,
            unidad.latitud,
            unidad.longitud,
          );
          if (distancia <= ConfigGpsColaborativo.radioMaximoM &&
              distancia < distanciaCandidataM) {
            candidata = unidad;
            distanciaCandidataM = distancia;
          }
        }
        if (candidata == null) {
          _ultimaMuestraEvaluada = posicion.timestamp.toUtc();
          return;
        }
        final velocidadKmh = posicion.speed.isFinite && posicion.speed >= 0
            ? posicion.speed * 3.6
            : null;
        if (velocidadKmh != null &&
            candidata.velocidadKmh != null &&
            (velocidadKmh - candidata.velocidadKmh!).abs() >
                ConfigGpsColaborativo.diferenciaMaximaVelocidadKmh) {
          _ultimaMuestraEvaluada = posicion.timestamp.toUtc();
          return;
        }
        final payload = <String, Object?>{
          'sample_id': crearIdMuestra(),
          'id_unidad': candidata.idUnidad,
          'id_ruta': candidata.idRuta,
          'latitud': posicion.latitude,
          'longitud': posicion.longitude,
          'precision_m': posicion.accuracy,
          'timestamp': posicion.timestamp.toUtc().toIso8601String(),
          'velocidad_kmh': velocidadKmh,
          'rumbo_grados': posicion.heading.isFinite &&
                  posicion.heading >= 0 &&
                  posicion.heading <= 360
              ? posicion.heading
              : null,
          'precision_rumbo_grados':
              posicion.headingAccuracy.isFinite && posicion.headingAccuracy > 0
                  ? posicion.headingAccuracy
                  : null,
        };
        pendiente = _MuestraPendiente(
          posicion: posicion,
          unidad: candidata,
          payload: payload,
        );
        _muestraPendiente = pendiente;
      }
      if (!gateway.usuarioAnonimo ||
          gateway.usuarioId != _usuarioColaboracion) {
        _error = 'La sesión cambió; GPS colaborativo detenido.';
        await desactivar();
        return;
      }
      if (!_sigueVigente(revision) ||
          !_activo ||
          !posicionValida(pendiente.posicion, _reloj().toUtc()) ||
          pendiente.posicion.timestamp.toUtc().difference(
                pendiente.unidad.timestamp,
              ).abs() >
              ConfigGpsColaborativo.toleranciaTemporal) {
        return;
      }
      final aceptada = await gateway.enviarObservacion(pendiente.payload);
      if (!aceptada) {
        throw StateError('El servidor no aceptó la observación GPS.');
      }
      if (_sigueVigente(revision)) {
        _ultimoEnvio = _reloj();
        _ultimaMuestraEvaluada = pendiente.posicion.timestamp.toUtc();
        _muestraPendiente = null;
        _proximoIntento = null;
        _intentosError = 0;
        _error = null;
      }
    } catch (error) {
      if (_sigueVigente(revision)) {
        _error = _mensaje(error);
        if (_esRechazoAutorizacion(error)) {
          await desactivar();
        } else if (_muestraPendiente != null) {
          _intentosError++;
          final segundos = min(60, 1 << min(_intentosError, 6));
          _proximoIntento = _reloj().add(Duration(seconds: segundos));
        }
      }
    } finally {
      _ocupado = false;
      _avisar();
    }
  }

  Future<void> _fallar(Object error, int revision) async {
    if (!_sigueVigente(revision)) return;
    _error = _mensaje(error);
    await desactivar();
  }

  void _alCambiarUsuario(String? usuarioId) {
    if ((_activo || _ocupado) &&
        _usuarioColaboracion != null &&
        usuarioId != _usuarioColaboracion) {
      _error = 'La sesión cambió; GPS colaborativo detenido.';
      unawaited(desactivar());
    }
  }

  Future<void> _revocarConsentimiento() async {
    if (!_consentimiento) return;
    _consentimiento = false;
    await _revocarSesion(_gateway, _usuarioColaboracion);
  }

  Future<void> _revocarSesion(
    GatewayGpsColaborativo? gateway,
    String? usuarioId,
  ) async {
    if (usuarioId == null) return;
    try {
      if (gateway == null ||
          gateway.usuarioId != usuarioId ||
          !gateway.usuarioAnonimo) {
        await _guardarRevocacionPendiente(usuarioId);
        return;
      }
      await gateway.guardarConsentimiento(false);
      final preferencias = await SharedPreferences.getInstance();
      if (preferencias.getString(_claveRevocacionPendiente) == usuarioId) {
        await preferencias.remove(_claveRevocacionPendiente);
      }
    } catch (error) {
      await _guardarRevocacionPendiente(usuarioId);
      _error = 'No se pudo revocar el consentimiento: ${_mensaje(error)}';
    }
  }

  Future<void> _aplicarRevocacionPendiente(
    GatewayGpsColaborativo gateway,
  ) async {
    final preferencias = await SharedPreferences.getInstance();
    final usuarioPendiente =
        preferencias.getString(_claveRevocacionPendiente);
    if (usuarioPendiente == null ||
        gateway.usuarioId != usuarioPendiente ||
        !gateway.usuarioAnonimo) {
      return;
    }
    await gateway.guardarConsentimiento(false);
    await preferencias.remove(_claveRevocacionPendiente);
  }

  Future<void> _guardarRevocacionPendiente(String usuarioId) async {
    final preferencias = await SharedPreferences.getInstance();
    await preferencias.setString(_claveRevocacionPendiente, usuarioId);
  }

  bool _sigueVigente(int revision) => !_destruido && revision == _revision;

  String _mensaje(Object error) {
    if (error is AuthException || _esRechazoAutorizacion(error)) {
      return 'Supabase rechazó la autorización GPS colaborativa.';
    }
    if (error is PostgrestException) {
      return 'Supabase rechazó una observación GPS (${error.code}).';
    }
    return error.toString().replaceFirst('Bad state: ', '');
  }

  bool _esRechazoAutorizacion(Object error) {
    if (error is AuthException) {
      return error.statusCode == '401' ||
          error.statusCode == '403' ||
          error.code == 'session_not_found' ||
          error.code == 'invalid_jwt';
    }
    if (error is! PostgrestException) return false;
    return error.code == '42501' ||
        error.code == 'PGRST301' ||
        error.code == 'PGRST302' ||
        error.code == 'PGRST303';
  }

  void _avisar() {
    if (!_destruido) notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _enPrimerPlano = state == AppLifecycleState.resumed;
    if (!_enPrimerPlano && (_activo || _ocupado || _consentimiento)) {
      unawaited(desactivar());
    }
  }

  @override
  void dispose() {
    _destruido = true;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_cambiosSesion?.cancel());
    _intervalo?.cancel();
    unawaited(_suscripcion?.cancel());
    unawaited(_revocarConsentimiento());
    super.dispose();
  }
}
