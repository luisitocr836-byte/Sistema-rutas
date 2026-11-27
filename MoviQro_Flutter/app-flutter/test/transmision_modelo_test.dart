import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moviqro/estado/transmision_modelo.dart';
import 'package:moviqro/servicios/transmisor_gps.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('inicia un único servicio para la sesión y unidad autorizadas',
      () async {
    final h = _Harness();

    await h.modelo.iniciar(idUnidad: 8, usuarioId: 'usuario-1');

    expect(h.servicios, hasLength(1));
    expect(h.servicios.single.inicios, 1);
    expect(h.modelo.estado, EstadoTransmision.activo);
    expect(h.modelo.idUnidadAutorizada, 8);
    expect(h.modelo.usuarioPropietario, 'usuario-1');
    await h.cerrar();
  });

  test('dos inicios simultáneos comparten el mismo servicio', () async {
    final h = _Harness();
    final gate = Completer<void>();
    h.siguienteGateInicio = gate;

    final primero = h.modelo.iniciar(idUnidad: 8, usuarioId: 'usuario-1');
    final segundo = h.modelo.iniciar(idUnidad: 8, usuarioId: 'usuario-1');

    expect(identical(primero, segundo), isTrue);
    expect(h.servicios, hasLength(1));
    gate.complete();
    await primero;
    expect(h.servicios.single.inicios, 1);
    await h.cerrar();
  });

  test('las estadísticas y el intervalo permanecen en el modelo global',
      () async {
    final h = _Harness();
    h.modelo.seleccionarIntervalo(const Duration(seconds: 10));
    await h.modelo.iniciar(idUnidad: 8, usuarioId: 'usuario-1');
    h.servicios.single.emitir(const EstadisticasTransmision(
      estado: EstadoTransmision.activo,
      enviadas: 12,
      pendientes: 2,
      descartadas: 3,
    ));

    var notificado = false;
    void listener() => notificado = true;
    h.modelo.addListener(listener);
    h.modelo.removeListener(listener);
    h.modelo.addListener(listener);

    expect(h.modelo.intervalo, const Duration(seconds: 10));
    expect(h.modelo.estadisticas.enviadas, 12);
    expect(h.modelo.estadisticas.pendientes, 2);
    expect(notificado, isFalse);
    await h.cerrar();
  });

  test('detener finaliza el servicio y conserva las estadísticas', () async {
    final h = _Harness();
    await h.modelo.iniciar(idUnidad: 8, usuarioId: 'usuario-1');
    h.servicios.single.emitir(const EstadisticasTransmision(
      estado: EstadoTransmision.activo,
      enviadas: 4,
    ));

    await h.modelo.detener();

    expect(h.servicios.single.detenciones, 1);
    expect(h.modelo.estado, EstadoTransmision.detenido);
    expect(h.modelo.estadisticas.enviadas, 4);
    expect(h.modelo.usuarioPropietario, isNull);
    await h.cerrar();
  });

  test('cerrar sesión detiene y limpia los datos del usuario anterior',
      () async {
    final h = _Harness();
    await h.modelo.iniciar(idUnidad: 8, usuarioId: 'usuario-1');

    h.usuario = null;
    h.sesiones.add(null);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(h.servicios.single.detenciones, 1);
    expect(h.modelo.idUnidadAutorizada, isNull);
    expect(h.modelo.usuarioPropietario, isNull);
    expect(h.modelo.estadisticas.enviadas, 0);
    expect(h.modelo.estado, EstadoTransmision.detenido);
    await h.cerrar();
  });

  test('cambiar de usuario detiene la transmisión anterior', () async {
    final h = _Harness();
    await h.modelo.iniciar(idUnidad: 8, usuarioId: 'usuario-1');

    h.usuario = 'usuario-2';
    h.sesiones.add('usuario-2');
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(h.servicios.single.detenciones, 1);
    expect(h.modelo.usuarioPropietario, isNull);
    expect(h.modelo.idUnidadAutorizada, isNull);
    await h.cerrar();
  });

  test('un error al iniciar no deja el controlador en estado activo', () async {
    final h = _Harness();
    h.siguienteErrorInicio = StateError('GPS no disponible');

    await h.modelo.iniciar(idUnidad: 8, usuarioId: 'usuario-1');

    expect(h.modelo.estado, EstadoTransmision.error);
    expect(h.modelo.transmitiendo, isFalse);
    expect(h.modelo.estadisticas.ultimoError, contains('GPS no disponible'));
    await h.cerrar();
  });

  test('detener durante el inicio invalida el inicio pendiente', () async {
    final h = _Harness();
    final gate = Completer<void>();
    h.siguienteGateInicio = gate;

    final inicio = h.modelo.iniciar(idUnidad: 8, usuarioId: 'usuario-1');
    await h.modelo.detener();
    gate.complete();
    await inicio;

    expect(h.servicios.single.detenciones, 1);
    expect(h.modelo.estado, EstadoTransmision.detenido);
    expect(h.modelo.transmitiendo, isFalse);
    await h.cerrar();
  });

  test('destruir el controlador cancela sesión y servicio GPS', () async {
    final h = _Harness();
    await h.modelo.iniciar(idUnidad: 8, usuarioId: 'usuario-1');

    await h.cerrar();

    expect(h.servicios.single.detenciones, 1);
    expect(h.cancelacionesSesion, 1);
  });
}

class _Harness {
  final StreamController<String?> sesiones = StreamController.broadcast();
  final List<_FakeServicio> servicios = [];
  String? usuario = 'usuario-1';
  Completer<void>? siguienteGateInicio;
  Object? siguienteErrorInicio;
  int cancelacionesSesion = 0;

  late final TransmisionModelo modelo = TransmisionModelo(
    usuarioActual: () => usuario,
    cambiosUsuario: _sesiones(),
    appVisible: () => true,
    crearServicio: (idUnidad, intervalo, alCambiar) {
      final servicio = _FakeServicio(
        alCambiar,
        gateInicio: siguienteGateInicio,
        errorInicio: siguienteErrorInicio,
      );
      siguienteGateInicio = null;
      siguienteErrorInicio = null;
      servicios.add(servicio);
      return servicio;
    },
  );

  Stream<String?> _sesiones() async* {
    try {
      yield* sesiones.stream;
    } finally {
      cancelacionesSesion++;
    }
  }

  Future<void> cerrar() async {
    await modelo.cerrar();
    await sesiones.close();
  }
}

class _FakeServicio implements ServicioTransmisionGps {
  final void Function(EstadisticasTransmision) _alCambiar;
  final Completer<void>? _gateInicio;
  final Object? _errorInicio;

  EstadisticasTransmision _estadisticas = const EstadisticasTransmision();
  int inicios = 0;
  int detenciones = 0;

  _FakeServicio(
    this._alCambiar, {
    Completer<void>? gateInicio,
    Object? errorInicio,
  })  : _gateInicio = gateInicio,
        _errorInicio = errorInicio;

  @override
  EstadisticasTransmision get estadisticas => _estadisticas;

  @override
  Future<void> iniciar() async {
    inicios++;
    emitir(const EstadisticasTransmision(
      estado: EstadoTransmision.iniciando,
    ));
    if (_gateInicio != null) await _gateInicio.future;
    if (_errorInicio case final Object error) throw error;
    emitir(const EstadisticasTransmision(
      estado: EstadoTransmision.activo,
    ));
  }

  @override
  Future<void> detener() async {
    detenciones++;
    emitir(_estadisticas.copiarCon(
      estado: EstadoTransmision.detenido,
      pendientes: 0,
      ultimoError: null,
    ));
  }

  void emitir(EstadisticasTransmision estadisticas) {
    _estadisticas = estadisticas;
    _alCambiar(estadisticas);
  }
}
