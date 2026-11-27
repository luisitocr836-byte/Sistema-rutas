import 'dart:async';

import 'package:flutter/widgets.dart';

import '../servicios/transmisor_gps.dart';

class TransmisionModelo extends ChangeNotifier with WidgetsBindingObserver {
  final String? Function() _usuarioActual;
  final Stream<String?> _cambiosUsuario;
  final CrearServicioTransmisionGps _crearServicio;
  final bool Function()? _visibilidadInyectada;

  late final StreamSubscription<String?> _suscripcionSesion;
  EstadisticasTransmision _estadisticas = const EstadisticasTransmision();
  ServicioTransmisionGps? _servicio;
  Future<void>? _inicioEnCurso;
  Future<void>? _detencionEnCurso;
  Future<void>? _inicioTrasDetencion;
  Future<void>? _cierre;
  String? _usuarioConocido;
  String? _usuarioPropietario;
  int? _idUnidadAutorizada;
  Duration _intervalo;
  int _generacion = 0;
  int? _generacionInicio;
  bool _estadoVisible = false;
  bool _destruido = false;
  bool _limpiarEstadisticasAlDetener = false;

  TransmisionModelo({
    required String? Function() usuarioActual,
    required Stream<String?> cambiosUsuario,
    required CrearServicioTransmisionGps crearServicio,
    Duration intervaloInicial = const Duration(seconds: 4),
    bool Function()? appVisible,
  })  : _usuarioActual = usuarioActual,
        _cambiosUsuario = cambiosUsuario,
        _crearServicio = crearServicio,
        _visibilidadInyectada = appVisible,
        _intervalo = intervaloInicial {
    if (intervaloInicial <= Duration.zero) {
      throw ArgumentError.value(
        intervaloInicial,
        'intervaloInicial',
        'Debe ser mayor que cero.',
      );
    }

    final ciclo = WidgetsBinding.instance.lifecycleState;
    _estadoVisible = ciclo == AppLifecycleState.resumed ||
        ciclo == AppLifecycleState.inactive;
    _usuarioConocido = _usuarioActual();
    WidgetsBinding.instance.addObserver(this);
    _suscripcionSesion = _cambiosUsuario.listen(
      _alCambiarUsuario,
      onError: (Object error, StackTrace stackTrace) {
        if (_destruido) return;
        _publicar(_estadisticas.copiarCon(
          ultimoError: 'Error al observar la sesión: $error',
        ));
        unawaited(_detener());
      },
    );
  }

  EstadisticasTransmision get estadisticas => _estadisticas;
  EstadoTransmision get estado => _estadisticas.estado;
  int? get idUnidadAutorizada => _idUnidadAutorizada;
  Duration get intervalo => _intervalo;
  String? get usuarioPropietario => _usuarioPropietario;
  String? get usuarioAutenticado => _usuarioActual();

  bool get ocupado =>
      _servicio != null ||
      estado == EstadoTransmision.iniciando ||
      estado == EstadoTransmision.activo ||
      estado == EstadoTransmision.deteniendo;

  bool get transmitiendo =>
      estado == EstadoTransmision.iniciando ||
      estado == EstadoTransmision.activo;

  void seleccionarIntervalo(Duration intervalo) {
    if (_destruido || ocupado || intervalo <= Duration.zero) return;
    _intervalo = intervalo;
    notifyListeners();
  }

  Future<void> iniciar({
    required int idUnidad,
    required String usuarioId,
  }) {
    if (_destruido) return Future<void>.value();

    final usuario = _usuarioActual();
    if (_usuarioConocido != usuario) {
      _alCambiarUsuario(usuario);
    }
    if (_detencionEnCurso case final Future<void> detencion) {
      return _iniciarDespuesDe(detencion, idUnidad, usuarioId);
    }
    if (_inicioEnCurso case final Future<void> inicio) return inicio;
    if (transmitiendo || _servicio != null) return Future<void>.value();

    if (usuario == null || usuario != usuarioId) {
      _publicar(_estadisticas.copiarCon(
        estado: EstadoTransmision.noAutorizado,
        ultimoError: 'La sesión cambió. Vuelve a verificar tu cuenta.',
      ));
      return Future<void>.value();
    }
    if (!_appVisible) {
      _publicar(_estadisticas.copiarCon(
        estado: EstadoTransmision.error,
        ultimoError:
            'Abre MoviQro y vuelve a iniciar la transmisión desde el modo conductor.',
      ));
      return Future<void>.value();
    }
    if (idUnidad <= 0) {
      _publicar(_estadisticas.copiarCon(
        estado: EstadoTransmision.noAutorizado,
        ultimoError: 'La unidad autorizada no es válida.',
      ));
      return Future<void>.value();
    }

    final generacion = ++_generacion;
    _generacionInicio = generacion;
    _idUnidadAutorizada = idUnidad;
    _usuarioPropietario = usuario;

    late final ServicioTransmisionGps servicio;
    try {
      servicio = _crearServicio(
        idUnidad,
        _intervalo,
        (estadisticas) =>
            _alCambiarEstadisticas(servicio, generacion, estadisticas),
      );
    } catch (error) {
      _usuarioPropietario = null;
      _publicar(_estadisticas.copiarCon(
        estado: EstadoTransmision.error,
        ultimoError: 'No se pudo preparar el servicio GPS: $error',
      ));
      return Future<void>.value();
    }

    _servicio = servicio;
    _publicar(servicio.estadisticas.copiarCon(
      estado: EstadoTransmision.iniciando,
      ultimoError: null,
    ));

    final inicio = _ejecutarInicio(servicio, generacion, usuario);
    _inicioEnCurso = inicio;
    return inicio;
  }

  Future<void> _iniciarDespuesDe(
    Future<void> detencion,
    int idUnidad,
    String usuarioId,
  ) {
    if (_inicioTrasDetencion case final Future<void> inicio) return inicio;

    late final Future<void> inicio;
    inicio = detencion.then((_) {
      if (identical(_inicioTrasDetencion, inicio)) {
        _inicioTrasDetencion = null;
      }
      return iniciar(idUnidad: idUnidad, usuarioId: usuarioId);
    });
    _inicioTrasDetencion = inicio;
    return inicio;
  }

  Future<void> _ejecutarInicio(
    ServicioTransmisionGps servicio,
    int generacion,
    String usuario,
  ) async {
    try {
      await servicio.iniciar();
    } catch (error) {
      if (generacion == _generacion && identical(_servicio, servicio)) {
        _servicio = null;
        _usuarioPropietario = null;
        _publicar(_estadisticas.copiarCon(
          estado: EstadoTransmision.error,
          ultimoError: 'No se pudo iniciar la transmisión GPS: $error',
        ));
      }
      await servicio.detener();
    } finally {
      if (generacion == _generacion && identical(_servicio, servicio)) {
        if (_usuarioActual() != usuario || !_appVisible) {
          await _detener();
        } else {
          _publicar(servicio.estadisticas);
          if (!_esEstadoActivo(servicio.estadisticas.estado)) {
            _servicio = null;
            _usuarioPropietario = null;
          }
        }
      }
      if (_generacionInicio == generacion) {
        _generacionInicio = null;
        _inicioEnCurso = null;
      }
    }
  }

  Future<void> detener() => _detener();

  Future<void> _detener() {
    if (_destruido) return Future<void>.value();

    _generacion++;
    _generacionInicio = null;
    _inicioEnCurso = null;
    _usuarioPropietario = null;

    if (_detencionEnCurso case final Future<void> detencion) {
      return detencion;
    }

    final servicio = _servicio;
    if (servicio == null) {
      if (_limpiarEstadisticasAlDetener) {
        _estadisticas = const EstadisticasTransmision();
        _limpiarEstadisticasAlDetener = false;
      } else {
        _estadisticas = _estadisticas.copiarCon(
          estado: EstadoTransmision.detenido,
          ultimoError: null,
          pendientes: 0,
        );
      }
      notifyListeners();
      return Future<void>.value();
    }

    _publicar(_estadisticas.copiarCon(
      estado: EstadoTransmision.deteniendo,
      ultimoError: null,
    ));

    late final Future<void> detencion;
    detencion = _ejecutarDetencion(servicio).whenComplete(() {
      if (identical(_detencionEnCurso, detencion)) {
        _detencionEnCurso = null;
      }
    });
    _detencionEnCurso = detencion;
    return detencion;
  }

  Future<void> _ejecutarDetencion(ServicioTransmisionGps servicio) async {
    try {
      await servicio.detener();
      if (identical(_servicio, servicio)) _servicio = null;
      if (_limpiarEstadisticasAlDetener) {
        _estadisticas = const EstadisticasTransmision();
        _limpiarEstadisticasAlDetener = false;
        notifyListeners();
      } else {
        _publicar(servicio.estadisticas.copiarCon(
          estado: EstadoTransmision.detenido,
          pendientes: 0,
          ultimoError: null,
        ));
      }
    } catch (error) {
      _publicar(_estadisticas.copiarCon(
        estado: EstadoTransmision.error,
        ultimoError: 'No se pudo detener el servicio GPS: $error',
      ));
      rethrow;
    }
  }

  void _alCambiarEstadisticas(
    ServicioTransmisionGps servicio,
    int generacion,
    EstadisticasTransmision estadisticas,
  ) {
    if (_destruido ||
        generacion != _generacion ||
        !identical(_servicio, servicio)) {
      return;
    }
    _publicar(estadisticas);

    if (estadisticas.estado == EstadoTransmision.noAutorizado) {
      _idUnidadAutorizada = null;
      _usuarioPropietario = null;
      _servicio = null;
    } else if (estadisticas.estado == EstadoTransmision.error ||
        estadisticas.estado == EstadoTransmision.sinPermiso) {
      _usuarioPropietario = null;
      _servicio = null;
    }
  }

  void _alCambiarUsuario(String? usuario) {
    if (_destruido || usuario == _usuarioConocido) return;
    _usuarioConocido = usuario;
    _idUnidadAutorizada = null;
    _usuarioPropietario = null;
    _limpiarEstadisticasAlDetener = true;
    _estadisticas = const EstadisticasTransmision();
    notifyListeners();
    unawaited(_detener());
  }

  void _publicar(EstadisticasTransmision estadisticas) {
    if (_destruido) return;
    _estadisticas = estadisticas;
    notifyListeners();
  }

  bool get _appVisible => _visibilidadInyectada?.call() ?? _estadoVisible;

  bool _esEstadoActivo(EstadoTransmision estado) =>
      estado == EstadoTransmision.activo ||
      estado == EstadoTransmision.iniciando;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _estadoVisible = state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (!_appVisible && estado == EstadoTransmision.iniciando) {
      unawaited(_detener());
    }
  }

  Future<void> cerrar() {
    dispose();
    return _cierre ?? Future<void>.value();
  }

  Future<void> _liberar(
    ServicioTransmisionGps? servicio,
    Future<void>? detencion,
  ) async {
    try {
      await _suscripcionSesion.cancel();
    } finally {
      if (detencion != null) {
        await detencion;
      } else {
        await servicio?.detener();
      }
    }
  }

  @override
  void dispose() {
    if (_destruido) return;
    _destruido = true;
    WidgetsBinding.instance.removeObserver(this);
    _generacion++;
    final servicio = _servicio;
    _servicio = null;
    final detencion = _detencionEnCurso;
    super.dispose();
    final cierre = _liberar(servicio, detencion);
    _cierre = cierre;
    unawaited(cierre);
  }
}
