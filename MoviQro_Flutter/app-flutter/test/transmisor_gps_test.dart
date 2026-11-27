import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moviqro/config/entorno.dart';
import 'package:moviqro/core/core.dart';
import 'package:moviqro/servicios/transmisor_gps.dart';

void main() {
  test('valida procedencia, vigencia, precisión, velocidad y coordenadas', () {
    const ahora = 1000000;
    LecturaGps lectura({
      int? timestamp,
      double? precision = 20,
      double? velocidad = 110,
      OrigenDato origen = OrigenDato.real,
      double latitud = 20.38,
      double longitud = -99.99,
    }) =>
        LecturaGps(
          latitud: latitud,
          longitud: longitud,
          velocidadKmh: velocidad,
          precisionM: precision,
          timestampMs: timestamp ?? ahora,
          origen: origen,
        );

    expect(validarLecturaTransmision(lectura(), ahoraMs: ahora), isNull);
    expect(
      validarLecturaTransmision(
        lectura(timestamp: ahora - 15000),
        ahoraMs: ahora,
      ),
      isNull,
    );
    expect(
      validarLecturaTransmision(
        lectura(timestamp: ahora + 2000),
        ahoraMs: ahora,
      ),
      isNull,
    );
    expect(
      validarLecturaTransmision(
        lectura(origen: OrigenDato.simulado),
        ahoraMs: ahora,
      ),
      contains('simulada'),
    );
    expect(
      validarLecturaTransmision(
        lectura(timestamp: ahora - 15001),
        ahoraMs: ahora,
      ),
      contains('vigencia'),
    );
    expect(
      validarLecturaTransmision(
        lectura(timestamp: ahora + 2001),
        ahoraMs: ahora,
      ),
      contains('vigencia'),
    );
    expect(
      validarLecturaTransmision(lectura(precision: 20.01), ahoraMs: ahora),
      contains('Precisión'),
    );
    expect(
      validarLecturaTransmision(lectura(precision: double.nan), ahoraMs: ahora),
      contains('Precisión'),
    );
    expect(
      validarLecturaTransmision(lectura(velocidad: 110.01), ahoraMs: ahora),
      contains('Velocidad'),
    );
    expect(
      validarLecturaTransmision(lectura(velocidad: double.infinity),
          ahoraMs: ahora),
      contains('Velocidad'),
    );
    expect(
      validarLecturaTransmision(
        lectura(latitud: 0, longitud: 0),
        ahoraMs: ahora,
      ),
      contains('0,0'),
    );
  });

  test('el transmisor procesa datos GPS reales sin requerir dispositivo',
      () async {
    final fuente = _FuenteFalsa();
    final envios = <Map<String, Object?>>[];
    final transmisor = _crearTransmisor(
      fuente,
      enviar: (filas) async => envios.addAll(filas),
    );
    await transmisor.iniciar();

    final ahora = DateTime.now().millisecondsSinceEpoch;
    fuente.emitir(_lectura(ahora, origen: OrigenDato.simulado));
    fuente.emitir(_lectura(ahora, precision: 20.1));
    fuente.emitir(_lectura(ahora, velocidad: 111));
    fuente.emitir(_lectura(ahora - 15001));
    fuente.emitir(_lectura(ahora + 5000));
    fuente.emitir(_lectura(ahora, latitud: 0, longitud: 0));
    fuente.emitir(_lectura(DateTime.now().millisecondsSinceEpoch));
    await _esperarEventos();

    expect(envios, hasLength(1));
    expect(envios.single['origen_dato'], 'real');
    expect(transmisor.estadisticas.estado, EstadoTransmision.activo);
    await transmisor.detener();
    await fuente.cerrar();
  });

  test('mantiene el límite de veinte lecturas del buffer', () async {
    final fuente = _FuenteFalsa();
    final transmisor = _crearTransmisor(fuente);
    await transmisor.iniciar();

    final ahora = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < 25; i++) {
      fuente.emitir(_lectura(ahora - i * 100));
    }

    expect(transmisor.estadisticas.pendientes, Parametros.maxBufferTransmision);
    expect(transmisor.estadisticas.descartadas, 5);
    await transmisor.detener();
    await fuente.cerrar();
  });

  test('un error del stream GPS finaliza el servicio', () async {
    final fuente = _FuenteFalsa();
    final transmisor = _crearTransmisor(fuente);
    await transmisor.iniciar();

    fuente.fallar(StateError('stream interrumpido'));
    await _esperarEventos();

    expect(transmisor.estadisticas.estado, EstadoTransmision.error);
    expect(
        transmisor.estadisticas.ultimoError, contains('stream interrumpido'));
    expect(fuente.cancelaciones, 1);
    await transmisor.detener();
    await fuente.cerrar();
  });

  test('un rechazo de autorización detiene y no reintenta el lote', () async {
    final fuente = _FuenteFalsa();
    var intentos = 0;
    final transmisor = _crearTransmisor(
      fuente,
      enviar: (_) async {
        intentos++;
        throw const ErrorAutorizacionTransmision('GPS no autorizado');
      },
    );
    await transmisor.iniciar();

    fuente.emitir(_lectura(DateTime.now().millisecondsSinceEpoch));
    await _esperarEventos();
    fuente.emitir(_lectura(DateTime.now().millisecondsSinceEpoch));
    await _esperarEventos();

    expect(intentos, 1);
    expect(transmisor.estadisticas.estado, EstadoTransmision.noAutorizado);
    expect(transmisor.estadisticas.pendientes, 0);
    expect(fuente.cancelaciones, 1);
    await transmisor.detener();
    await fuente.cerrar();
  });

  test('un error transitorio conserva el buffer mientras el GPS sigue activo',
      () async {
    final fuente = _FuenteFalsa();
    var intentos = 0;
    final transmisor = _crearTransmisor(
      fuente,
      enviar: (_) async {
        intentos++;
        throw StateError('sin red');
      },
    );
    await transmisor.iniciar();

    fuente.emitir(_lectura(DateTime.now().millisecondsSinceEpoch));
    await _esperarEventos();

    expect(intentos, 1);
    expect(transmisor.estadisticas.estado, EstadoTransmision.activo);
    expect(transmisor.estadisticas.pendientes, 1);
    await transmisor.detener();
    await fuente.cerrar();
  });

  test('detener cancela la suscripción GPS', () async {
    final fuente = _FuenteFalsa();
    final transmisor = _crearTransmisor(fuente);
    await transmisor.iniciar();

    await transmisor.detener();

    expect(fuente.cancelaciones, 1);
    expect(transmisor.estadisticas.estado, EstadoTransmision.detenido);
    await fuente.cerrar();
  });
}

TransmisorGps _crearTransmisor(
  _FuenteFalsa fuente, {
  EnviarLote? enviar,
}) =>
    TransmisorGps(
      idUnidad: 8,
      intervalo: const Duration(seconds: 4),
      modo: ModoTransmision.real,
      enviar: enviar,
      alCambiar: (_) {},
      fuenteGps: fuente,
    );

LecturaGps _lectura(
  int timestamp, {
  double latitud = 20.38,
  double longitud = -99.99,
  double precision = 5,
  double velocidad = 20,
  OrigenDato origen = OrigenDato.real,
}) =>
    LecturaGps(
      latitud: latitud,
      longitud: longitud,
      velocidadKmh: velocidad,
      precisionM: precision,
      timestampMs: timestamp,
      origen: origen,
    );

Future<void> _esperarEventos() =>
    Future<void>.delayed(const Duration(milliseconds: 10));

class _FuenteFalsa implements FuenteUbicacionGps {
  late final StreamController<LecturaGps> _posiciones;
  int cancelaciones = 0;

  _FuenteFalsa() {
    _posiciones = StreamController<LecturaGps>.broadcast(
      sync: true,
      onCancel: () => cancelaciones++,
    );
  }

  @override
  Future<bool> servicioHabilitado() async => true;

  @override
  Future<String?> solicitarPermisos() async => null;

  @override
  Stream<LecturaGps> posiciones(Duration intervalo) => _posiciones.stream;

  void emitir(LecturaGps lectura) => _posiciones.add(lectura);

  void fallar(Object error) => _posiciones.addError(error);

  Future<void> cerrar() => _posiciones.close();
}
